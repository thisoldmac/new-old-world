import Foundation
import XCTest
@testable import Host

@MainActor
final class CodexRelayTests: XCTestCase {
    func testPairedEnvironmentWithoutSigning() async throws {
        guard ProcessInfo.processInfo.environment["NOW_TEST_PAIRING_STATUS"] == "1" else {
            throw XCTSkip("Requires an enrolled controller")
        }
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        let api = try await ControllerAPI.authorized(reader)
        defer { api.network.invalidateAndCancel() }
        let paired = try await api.hasPairing()
        XCTAssertTrue(paired, "No paired computers")
    }

    func testPairedDesktopReadOnly() async throws {
        guard ProcessInfo.processInfo.environment["NOW_TEST_PAIRED_READ"] == "1" else {
            throw XCTSkip("Requires a paired Desktop")
        }
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        do {
            let connection = try await CodexRelayConnection.connect(reader: reader, expected: nil)
            let session = CodexRelaySession(connection)
            defer { session.close() }
            let client = CodexAppServerClient(transport: session.transport(), projectsEnabled: true)
            defer { Task { await client.stopServer() } }
            let reply = try await client.request(method: "thread/loaded/list", params: ["limit": 1])
            XCTAssertNotNil(try CodexJSON.object(reply)["data"] as? [String])
        } catch let fault as CodexController.Fault {
            XCTFail(fault.rawValue)
        } catch { XCTFail("Paired read failed: \(type(of: error))") }
    }
}

extension CodexRelayTests {
    func testDisposableDesktop() async throws {
        guard ProcessInfo.processInfo.environment["NOW_TEST_PAIRED_TURN"] == "1" else {
            throw XCTSkip("Requires permission to submit a disposable Desktop turn")
        }
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        let connection = try await CodexRelayConnection.connect(reader: reader, expected: nil)
        let review = CodexReview(request: 1, hasLibraryGrant: { true }) { _ in }
        let session = CodexRelaySession(connection)
        defer { session.close() }
        let client = CodexAppServerClient(transport: session.transport(),
                                          projectsEnabled: true, review: review, desktop: true)
        defer { Task { await client.stopServer() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try await client.request(method: "thread/start", params: [
            "ephemeral": true, "cwd": root.path, "approvalPolicy": "never", "sandbox": "read-only"])
        let thread = try XCTUnwrap(try CodexJSON.object(data)["thread"] as? [String: Any])
        let target = CodexTarget(id: try XCTUnwrap(thread["id"] as? String), cwd: root.path)
        guard target.matchesDirectory(thread["cwd"] as? String) else { return XCTFail("Unexpected workspace") }
        print("Created disposable thread")
        let stream = try await CodexWorkspace.openDesktop(client, target: target,
            prompt: "No tools. Write 50 numbered one-line descriptions of classic Macs.", review: review)
        for try await event in stream.events {
            if case .textDelta(let text) = event, !text.isEmpty {
                print("Received live delta")
                try await XCTUnwrap(stream.followUp).submit("Focus on PowerBooks. No tools.")
                print("Steer acknowledged")
                try await client.interruptDesktop()
                print("Interrupt acknowledged")
                return
            }
        }
        XCTFail("No live delta")
    }
}

extension CodexRelayTests {
    func testChunkingDuplicateAndGap() async throws {
        var codec = CodexRelayFrames(client: "controller", host: "desktop", stream: "stream")
        let text = String(repeating: "Large response ", count: 20_000)
        let parts = try codec.send(CodexJSON.data(["text": text]))
        XCTAssertGreaterThan(parts.count, 1)
        var result: String?
        for part in parts.reversed() {
            XCTAssertLessThanOrEqual(part.utf8.count, CodexRelayFrames.frameLimit)
            let frame = Data(part.replacingOccurrences(of: "client_message_chunk", with: "server_message_chunk").utf8)
            result = try codec.receive(frame)
            XCTAssertNil(try codec.receive(frame))
        }
        let bytes = Data(try XCTUnwrap(result).utf8)
        XCTAssertEqual(try CodexJSON.object(bytes)["text"] as? String, text)
        func incoming(_ seq: Int, host: String = "desktop", stream: String = "stream") throws -> Data {
            try CodexJSON.data(["type": "server_message", "env_id": host, "client_id": "controller",
                                "seq_id": seq, "stream_id": stream, "message": ["id": 2]])
        }
        XCTAssertNil(try codec.receive(incoming(2, stream: "old")))
        XCTAssertThrowsError(try codec.receive(incoming(2, host: "other")))
        XCTAssertThrowsError(try codec.receive(incoming(3)))
        XCTAssertNotNil(try codec.receive(incoming(2)))
    }

    func testDesktopMessageWithoutDeltasAppearsBeforeTurnEnds() async throws {
        let thread: [String: Any] = ["id": "t", "cwd": "/fixture", "status": ["type": "idle"]]
        let wire = ScriptedCodexTransport(responses: [
            "thread/read": [["thread": thread]], "thread/resume": [["thread": thread]],
            "turn/start": [["turn": ["id": "current"]]]])
        let review = CodexReview(request: 1, hasLibraryGrant: { true }) { _ in }
        let client = CodexAppServerClient(transport: wire, projectsEnabled: true, review: review, desktop: true)
        let turn = try await CodexWorkspace.openDesktop(client, target: .init(id: "t", cwd: "/fixture"),
                                                        prompt: "start", review: review)
        func emit(_ method: String, _ fields: [String: Any]) {
            var params = fields
            params["threadId"] = "t"
            params["turnId"] = "current"
            wire.emit(["method": method, "params": params])
        }
        for (id, body) in [("first", "One"), ("second", "Choose"), ("last", "Done")] {
            emit("item/started", ["item": ["type": "agentMessage", "id": id, "text": ""]])
            if id != "second" {
                emit("item/agentMessage/delta", ["itemId": id, "delta": body])
            }
            emit("item/completed", ["item": ["type": "agentMessage", "id": id, "text": body]])
        }
        emit("turn/completed", ["turn": ["id": "current", "status": "completed"]])
        var text = ""
        for try await event in turn.events {
            if case .textDelta(let part) = event { text += part }
        }
        XCTAssertEqual(text, "One\nChoose\nDone")
    }

    func testDesktopTurnScopeAndControls() async throws {
        let thread: [String: Any] = ["id": "t", "cwd": "/fixture", "status": ["type": "idle"]]
        let wire = ScriptedCodexTransport(responses: [
            "thread/read": [["thread": thread]], "thread/resume": [["thread": thread]],
            "turn/start": [["turn": ["id": "current"]]], "turn/steer": [["turnId": "current"]]])
        var status: ChatStatus?
        let review = CodexReview(request: 1, hasLibraryGrant: { true }) { status = $0 }
        let client = CodexAppServerClient(transport: wire, projectsEnabled: true, review: review, desktop: true)
        let turn = try await CodexWorkspace.openDesktop(client, target: .init(id: "t", cwd: "/fixture"),
                                                        prompt: "start", review: review)
        let start = try XCTUnwrap(wire.snapshot().first { $0["method"] as? String == "turn/start" })
        let params = try XCTUnwrap(start["params"] as? [String: Any])
        XCTAssertEqual(Set(params.keys), ["threadId", "input"])
        for threadID in ["other", "t"] {
            wire.emit(["method": "item/agentMessage/delta",
                       "params": ["threadId": threadID, "turnId": "current", "delta": threadID]])
        }
        var iterator = turn.events.makeAsyncIterator()
        guard case .textDelta(let delta) = try await iterator.next() else { return XCTFail("Missing delta") }
        XCTAssertEqual(delta, "t")
        try await XCTUnwrap(turn.followUp).submit("follow up")
        wire.emit(["method": "item/commandExecution/requestApproval", "id": "a",
                   "params": ["threadId": "t", "turnId": "current", "command": "build"]])
        wire.emit(["method": "item/tool/requestUserInput", "id": "q",
                   "params": ["threadId": "t", "turnId": "current",
                              "questions": [["id": "size", "question": "Which size?",
                                             "options": [["label": "Small"], ["label": "Large"]]]]]])
        for _ in 0..<100 where status?.approval == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(review.answer(try XCTUnwrap(status?.allowRef)))
        for _ in 0..<100 where status?.question == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(review.answer(try XCTUnwrap(status?.allowRef), text: "2"))
        for _ in 0..<100 where !wire.snapshot().contains(where: { $0["id"] as? String == "q" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        await turn.stop()
        let messages = wire.snapshot()
        let approval = messages.first { $0["id"] as? String == "a" }?["result"] as? [String: String]
        XCTAssertEqual(approval?["decision"], "accept")
        let answer = messages.first { $0["id"] as? String == "q" }?["result"] as? [String: [String: [String: [String]]]]
        XCTAssertEqual(answer?["answers"]?["size"]?["answers"], ["Large"])
        let methods = messages.compactMap { $0["method"] as? String }.filter { $0.hasPrefix("turn/") }
        XCTAssertEqual(methods, ["turn/start", "turn/steer", "turn/interrupt"])
        XCTAssertEqual((messages.last?["params"] as? [String: String])?["turnId"], "current")
    }
}

private final class LocalRelay: CodexRelayChannel, @unchecked Sendable {
    let client = "client"
    let host = "host"
    let name = "Fixture"
    let inbound = AsyncStream<Data>.makeStream()
    let outbound = AsyncStream<String>.makeStream()

    func sendFrame(_ text: String) async throws { outbound.continuation.yield(text) }
    func readFrame() async throws -> Data {
        for await frame in inbound.stream { return frame }
        throw CancellationError()
    }
    func ping() async throws {}
    func close() {
        inbound.continuation.finish()
        outbound.continuation.finish()
    }
}

extension CodexRelayTests {
    func testProbeAndTwoTurnsReuseOneConnectionWithoutCrossTalk() async throws {
        let channel = LocalRelay()
        let session = CodexRelaySession(channel)
        defer { session.close() }
        var sent = channel.outbound.stream.makeAsyncIterator()
        let probe = session.transport()
        try probe.start(receive: { _ in }, terminated: {})
        try probe.send(CodexJSON.data(["id": 1]))
        probe.stop()
        let first = session.transport()
        let second = session.transport()
        let received = AsyncStream<String>.makeStream()
        let ended = AsyncStream<String>.makeStream()
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            channel.close()
            received.continuation.finish()
            ended.continuation.finish()
        }
        defer { timeout.cancel() }
        try first.start(receive: { _ in received.continuation.yield("first") },
                        terminated: { ended.continuation.yield("first") })
        try second.start(receive: { _ in received.continuation.yield("second") },
                         terminated: { ended.continuation.yield("second") })
        try first.send(CodexJSON.data(["id": 1]))
        try second.send(CodexJSON.data(["id": 1]))
        var streams: [String] = []
        for expected in ["client_message", "client_closed", "client_message", "client_message"] {
            let frame = await sent.next()
            let message = try CodexJSON.object(Data(try XCTUnwrap(frame).utf8))
            XCTAssertEqual(message["type"] as? String, expected)
            XCTAssertEqual(message["seq_id"] as? Int, expected == "client_closed" ? 2 : 1)
            streams.append(try XCTUnwrap(message["stream_id"] as? String))
        }
        XCTAssertEqual(Set(streams).count, 3)
        for id in [streams[0], streams[3], streams[2]] {
            channel.inbound.continuation.yield(try CodexJSON.data([
                "type": "server_message", "client_id": channel.client, "env_id": channel.host,
                "stream_id": id, "seq_id": 1, "message": ["id": 1]]))
        }
        var messages = received.stream.makeAsyncIterator()
        let one = await messages.next()
        let two = await messages.next()
        XCTAssertEqual([one, two], ["second", "first"])
        first.stop()
        XCTAssertTrue(session.connected)
        session.close()
        var terminations = ended.stream.makeAsyncIterator()
        let a = await terminations.next()
        let b = await terminations.next()
        XCTAssertEqual([a, b], ["first", "second"])
        XCTAssertFalse(session.connected)
        XCTAssertThrowsError(try second.send(Data()))
        XCTAssertThrowsError(try session.transport().start(receive: { _ in }, terminated: {}))
    }
}

extension CodexRelayTests {
    func testBusyDesktopKeepsItsTurn() async throws {
        let thread: [String: Any] = ["id": "t", "cwd": "/fixture", "status": ["type": "active"]]
        let wire = ScriptedCodexTransport(responses: [
            "thread/read": [["thread": thread]], "thread/resume": [["thread": thread]]])
        let review = CodexReview(request: 1, hasLibraryGrant: { true }) { _ in }
        let client = CodexAppServerClient(transport: wire, projectsEnabled: true, review: review, desktop: true)
        do {
            _ = try await CodexWorkspace.openDesktop(client, target: .init(id: "t", cwd: "/fixture"),
                                                       prompt: "unsent", review: review)
            XCTFail("A busy thread accepted a second turn")
        } catch is CodexNotSubmitted {}
        XCTAssertFalse(wire.snapshot().contains { ($0["method"] as? String)?.hasPrefix("turn/") == true })
        XCTAssertTrue(wire.stopped)
    }
}

extension CodexRelayTests {
    func testDesktopAnswerCannotCloseNextQuestionInSameBatch() async throws {
        var status: ChatStatus?
        let review = CodexReview(request: 1) { status = $0 }
        let source = CodexRequestID.string("batch")
        let next = try XCTUnwrap(CodexQuestion(["id": "second", "question": "Next?"]))
        let task = Task { await review.ask(next, source: source) }
        defer { review.stop() }
        for _ in 0..<100 where status?.question == nil { try await Task.sleep(for: .milliseconds(10)) }
        let ref = try XCTUnwrap(status?.allowRef)
        review.resolved(source, questionID: "first")
        XCTAssertTrue(review.awaitingDecision)
        review.resolved(source, questionID: "second")
        XCTAssertEqual(status?.expiredRef, ref)
        XCTAssertFalse(review.answer(ref, text: "late"))
        let result = await task.value
        XCTAssertNil(result)
    }

    func testDesktopAsyncQuestionsAreScopedAndAnsweredOnce() async throws {
        let thread: [String: Any] = ["id": "t", "cwd": "/fixture", "status": ["type": "idle"]]
        let wire = ScriptedCodexTransport(responses: [
            "thread/read": [["thread": thread]], "thread/resume": [["thread": thread]],
            "turn/start": [["turn": ["id": "current"]]], "turn/steer": [["turnId": "current"]]])
        var prompts = [ChatStatus]()
        let review = CodexReview(request: 1, hasLibraryGrant: { true }) {
            if $0.question != nil { prompts.append($0) }
        }
        let client = CodexAppServerClient(transport: wire, projectsEnabled: true, review: review, desktop: true)
        let turn = try await CodexWorkspace.openDesktop(client, target: .init(id: "t", cwd: "/fixture"),
                                                        prompt: "start", review: review)
        func emit(_ id: String, thread: String = "t", structured: Bool = true) {
            var item: [String: Any] = ["type": "agentMessage", "id": id, "text": "Theme?\n- A\n- B"]
            if structured {
                item["delivery"] = "async"
                item["questions"] = [["title": "Notes?"], ["title": "Theme?", "options": ["A", "B"]]] as [[String: Any]]
            }
            wire.emit(["method": "item/completed", "params": [
                "threadId": thread, "turnId": "current", "item": item]])
        }
        emit("foreign", thread: "other")
        emit("plain", structured: false)
        emit("call_x")
        emit("call_x")
        for _ in 0..<100 where prompts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let first = try XCTUnwrap(prompts.first)
        XCTAssertEqual(first.question, "Notes?")
        XCTAssertEqual(first.questionIndex, 1)
        XCTAssertEqual(first.questionCount, 2)
        XCTAssertTrue(review.answer(try XCTUnwrap(first.denyRef)))
        for _ in 0..<100 where prompts.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let second = try XCTUnwrap(prompts.last)
        XCTAssertEqual(second.choiceLabels, ["A", "B"])
        XCTAssertEqual(second.questionIndex, 2)
        let ref = try XCTUnwrap(second.allowRef)
        XCTAssertTrue(review.answer(ref, text: "2"))
        XCTAssertFalse(review.answer(ref, text: "1"))
        func sent() -> [[String: Any]] { wire.snapshot().filter { $0["method"] as? String == "turn/steer" } }
        for _ in 0..<100 where sent().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let params = try XCTUnwrap(sent().first?["params"] as? [String: Any])
        XCTAssertEqual(params["expectedTurnId"] as? String, "current")
        XCTAssertEqual(params["threadId"] as? String, "t")
        let text = try XCTUnwrap((params["input"] as? [[String: String]])?.first?["text"])
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "<send_user_message_question_reply>")
        XCTAssertEqual(lines.last, "</send_user_message_question_reply>")
        let payload = try JSONDecoder().decode([[String: String]].self, from: Data(lines[1].utf8))
        XCTAssertEqual(payload, [["questionItemId": #"["request_user_input_async","call_x",1]"#,
                                  "question": "Theme?", "answer": "B"]])
        let history = try CodexJSON.data(["data": [["items": [["type": "userMessage", "content": params["input"]!]]]]])
        XCTAssertEqual(try CodexTarget.recent(history).map(\.text), ["B"])
        emit("call_y")
        for _ in 0..<100 where prompts.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        let stale = try XCTUnwrap(prompts.last?.allowRef)
        await turn.stop()
        for _ in 0..<100 where review.awaitingDecision { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(review.answer(stale, text: "late"))
        XCTAssertEqual(prompts.count, 3)
        XCTAssertEqual(sent().count, 1)
    }
}
