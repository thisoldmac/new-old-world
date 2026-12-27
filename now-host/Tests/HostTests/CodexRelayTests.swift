import Foundation
import XCTest
@testable import Host

@MainActor
final class CodexRelayTests: XCTestCase {
    func testPairedDesktopReadOnly() async throws {
        guard ProcessInfo.processInfo.environment["NOW_TEST_PAIRED_READ"] == "1" else {
            throw XCTSkip("Requires a paired Desktop")
        }
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        do {
            let connection = try await CodexRelayConnection.connect(reader: reader, expected: nil)
            let client = CodexAppServerClient(transport: CodexRelayTransport(connection), projectsEnabled: true)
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
        let client = CodexAppServerClient(transport: CodexRelayTransport(connection),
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
