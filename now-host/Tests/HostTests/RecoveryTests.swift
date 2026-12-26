import XCTest
@testable import Host

final class RecoveryTests: XCTestCase {
    func testObservationExpiresAndResumesOnlyForFreshEvidence() {
        func read(_ items: [[String: Any]], _ now: TimeInterval,
                  _ previous: CodexTurnObservation? = nil) -> CodexTurnObservation {
            CodexTurnObservation(turn: ["id": "turn", "status": "interrupted", "items": items],
                                 previous: previous, now: now)
        }
        let prompt = ["type": "userMessage", "startedAtMs": 100_000] as [String: Any]
        let command = ["type": "commandExecution", "startedAtMs": 100_000] as [String: Any]
        XCTAssertEqual(read([prompt], 100).state, "unconfirmed")
        XCTAssertEqual(read([command], 99).state, "unconfirmed")
        let active = read([command], 100)
        XCTAssertEqual(active.state, "running")
        let quiet = read([command], 191, active)
        XCTAssertEqual(quiet.state, "unconfirmed")
        let updated = read([command, ["type": "commandExecution"]], 192, quiet)
        XCTAssertEqual(updated.state, "running")
        XCTAssertEqual(read([command, ["type": "commandExecution"]], 283, updated).state, "unconfirmed")
        XCTAssertEqual(read([command, ["phase": "final_answer"]], 101, active).state, "unconfirmed")
    }

    @MainActor func testMonitorDesktopTurnAfterRestart() async throws {
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        XCTAssertTrue(library.select(library.register(CodexTarget(id: "thread", cwd: "/tmp"))))
        func turn(_ count: Int, id: String = "a", state: String = "interrupted",
                  ended: Bool = false, stamp: Int64? = nil) -> [String: Any] {
            var items: [[String: Any]] = [
                ["type": "userMessage", "content": [["type": "text", "text": "Build"]]]
            ]
            for n in 0..<count {
                var item: [String: Any] = ["type": "commandExecution", "id": String(n), "exitCode": 0]
                if let stamp { item["completedAtMs"] = stamp }
                items.append(item)
            }
            var row: [String: Any] = ["id": id, "status": state, "items": items]
            if ended { row["completedAt"] = 10 }
            return ["data": [row]]
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let fresh = turn(1, stamp: now)
        let transport = ScriptedCodexTransport(responses: ["thread/turns/list": [
            fresh, fresh, turn(2), turn(2), turn(3, id: "b", stamp: now - 600_000),
            turn(4, id: "b", ended: true, stamp: now), turn(1, id: "c", state: "inProgress"),
            turn(1, id: "c", state: "completed", ended: true)
        ]])
        let reader = CodexAppServerClient(transport: transport)
        var revision = ""
        for expected in ["running", "running", "running", "running", "unconfirmed",
                         "interrupted", "running", "completed"] {
            let page = try await library.page(ChatHistory(id: 1, since: revision), reader: reader)
            XCTAssertEqual(page.state, expected)
            if expected == "completed" {
                XCTAssertEqual(page.revision, revision)
                XCTAssertEqual(page.unchanged, true)
            }
            revision = try XCTUnwrap(page.revision)
        }
        let methods = transport.snapshot().compactMap { $0["method"] as? String }
        XCTAssertFalse(methods.contains { $0.hasPrefix("turn/") || $0.hasPrefix("thread/queue") })
    }

    @MainActor func testLiveDesktopActivityProjection() async throws {
        guard let ids = ProcessInfo.processInfo.environment["NOW_CODEX_ACTIVITY_QA"], !ids.isEmpty else {
            throw XCTSkip("Requires local Codex threads with recorded work in the newest turn")
        }
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        for id in ids.split(separator: ",") {
            let target = try await reader.lookup(String(id))
            let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
            let library = CodexLibrary(key: key)
            XCTAssertTrue(library.select(library.register(target)))
            let page = try await library.page(ChatHistory(id: 1, since: ""), reader: reader)
            let notes = page.rows.filter { $0.kind == "note" }.count
            print("Desktop activity rows", notes, "in", page.rows.count, "monitor state", page.state ?? "missing")
            XCTAssertGreaterThan(notes, 0)
        }
    }

    @MainActor func testOpenConversationReadsLatestActivityThenPagesOlderSummaries() async throws {
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        XCTAssertTrue(library.select(library.register(CodexTarget(id: "thread", cwd: "/tmp"))))
        let transport = ScriptedCodexTransport(responses: ["thread/turns/list": [
            ["nextCursor": "before-current", "data": [["status": "interrupted", "items": [
                ["type": "agentMessage", "phase": "commentary", "text": "Testing"],
                ["type": "commandExecution", "exitCode": 0, "aggregatedOutput": String(repeating: "x", count: 1_100_000)]
            ]]]],
            ["data": [["status": "completed", "items": [
                ["type": "agentMessage", "phase": "final_answer", "text": "Earlier"]
            ]]]],
            ["nextCursor": "before-current", "data": [["status": "interrupted", "items": [
                ["type": "agentMessage", "phase": "commentary", "text": "Finishing"]
            ]]]]
        ]])
        let reader = CodexAppServerClient(transport: transport)
        let head = try await library.page(ChatHistory(id: 1, since: ""), reader: reader)
        XCTAssertEqual(head.rows.map(\.text), ["Testing", "Local command - exit 0"])
        let older = try await library.page(ChatHistory(id: 2, since: head.revision, cursor: 2), reader: reader)
        XCTAssertEqual(older.rows.last?.text, "Earlier")
        let refreshed = try await library.page(ChatHistory(id: 3, since: head.revision), reader: reader)
        XCTAssertEqual(refreshed.rows.last?.text, "Finishing")
        let reads = transport.snapshot().filter { $0["method"] as? String == "thread/turns/list" }
            .compactMap { $0["params"] as? [String: Any] }
        XCTAssertEqual(reads.compactMap { $0["itemsView"] as? String }, ["full", "summary", "full"])
        XCTAssertEqual(reads.compactMap { $0["limit"] as? Int }, [1, 6, 1])
        XCTAssertEqual(reads.compactMap { $0["deferImages"] as? Bool }, [true, true])
        XCTAssertEqual(reads.compactMap { $0["cursor"] as? String }, ["before-current"])
    }

    @MainActor func testDesktopRefreshKeepsScrollbackAcrossWorkAndFailure() async throws {
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        XCTAssertTrue(library.select(library.register(CodexTarget(id: "thread", cwd: "/tmp"))))
        func snapshot(_ answer: String, _ state: String) -> [String: Any] {
            ["data": [["status": state, "items": [
                ["type": "userMessage", "content": [["type": "text", "text": "desktop"]]],
                ["type": "reasoning", "text": "private"],
                ["type": "agentMessage", "phase": "commentary", "text": "checking"],
                ["type": "agentMessage", "phase": "final_answer", "text": answer]
            ]]]]
        }
        let old = snapshot((1...60).map(String.init).joined(separator: "\n"), "interrupted")
        let transport = ScriptedCodexTransport(responses: ["thread/turns/list": [
            old, old, ["data": []], ["bad": true], snapshot("new", "completed")
        ]])
        let reader = CodexAppServerClient(transport: transport)
        func read(_ since: String, cursor: Int = 0) async throws -> ChatTranscript {
            try await library.page(ChatHistory(id: 1, since: since, cursor: cursor), reader: reader)
        }
        let first = try await read("")
        XCTAssertEqual(first.state, "unconfirmed")
        let rev = first.revision ?? ""
        let same = try await read(rev)
        XCTAssertEqual(same.unchanged, true)
        XCTAssertTrue(same.rows.isEmpty)
        _ = try await library.page(ChatHistory(view: .work, id: 2), reader: reader)
        do { _ = try await read(rev); XCTFail("malformed refresh accepted") } catch {}
        let older = try await read(rev, cursor: first.rows.count)
        XCTAssertEqual(older.rows.last?.text, "36")
        let latest = try await read(rev)
        XCTAssertNotEqual(latest.revision, first.revision)
        XCTAssertEqual(latest.rows.map(\.text), ["desktop", "checking", "new"])
        XCTAssertEqual(latest.state, "completed")
    }

    @MainActor func testReconnectDoesNotReuseRefsOrResubmit() async throws {
        let name = "Recovery-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = ChatRecovery(defaults: defaults, machine: "first")
        let other = ChatRecovery(defaults: defaults, machine: "other")
        let target = CodexTarget(id: "abc", cwd: "/tmp")
        first.select(target)
        let receipts = ChatReceipts(defaults: defaults)
        XCTAssertTrue(receipts.reserve("send-1", machine: "first"))
        receipts.mark("send-1", on: "first", conversation: "codex/abc", outcome: .unknown)
        let newSession = ChatRecovery(defaults: defaults, machine: "first")
        let reader = CodexAppServerClient(transport: ScriptedCodexTransport(responses: [
            "thread/read": [["thread": ["id": "abc", "cwd": "/tmp"]],
                            ["thread": ["id": "abc", "cwd": "/elsewhere"]]]
        ]))
        let unauthorized = await other.resume(using: reader)
        XCTAssertNil(unauthorized)
        let restored = await newSession.resume(using: reader)
        XCTAssertEqual(restored, target)
        XCTAssertEqual(first.anchor("codex/abc"), newSession.anchor("codex/abc"))
        XCTAssertNotEqual(first.anchor("codex/abc"), other.anchor("codex/abc"))
        let moved = await newSession.resume(using: reader)
        XCTAssertNil(moved)
        let after = ChatReceipts(defaults: defaults)
        XCTAssertFalse(after.reserve("send-1", machine: "first"))
        XCTAssertEqual(after.latest(on: "first", conversation: "codex/abc"), .unknown)
    }

    @MainActor func testLateRefreshDoesNotMoveEarlierPage() async throws {
        let library = CodexLibrary(key: GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID()))
        XCTAssertTrue(library.select(library.register(CodexTarget(id: "thread", cwd: "/tmp"))))
        func snapshot(_ text: String) -> [String: Any] {
            ["data": [["items": [["type": "agentMessage", "phase": "final_answer", "text": text]]]]]
        }
        let reader = CodexAppServerClient(transport: ScriptedCodexTransport(responses: [
            "thread/turns/list": [snapshot((1...50).map(String.init).joined(separator: "\n")), snapshot("replacement")]
        ]))
        let initial = try await library.page(ChatHistory(id: 1, since: ""), reader: reader)
        let revision = try XCTUnwrap(initial.revision)
        _ = try await library.page(ChatHistory(id: 2, since: revision), reader: reader)
        // The person scrolled up while the probe was in flight.
        let older = try await library.page(ChatHistory(id: 3, since: revision, cursor: initial.rows.count), reader: reader)
        XCTAssertEqual(older.rows.last?.text, "26")
    }

    @MainActor func testDisconnectPreservesQueueButExplicitStopWithdraws() async throws {
        for disconnect in [true, false] {
            let transport = ScriptedCodexTransport(responses: [
                "thread/queue/add": [["queuedSubmission": ["id": "q", "clientUserMessageId": "mine"]]],
                "thread/queue/list": [["data": [["id": "q"]]]],
                "thread/queue/delete": [[:]]
            ])
            let client = CodexAppServerClient(transport: transport)
            let review = CodexReview(request: 42) { _ in }
            let stream = await client.ownerStream(CodexTarget(id: "thread", cwd: "/tmp"),
                                                  prompt: "task", review: review, clientID: "mine")
            let monitor = Task { for try await _ in stream {} }
            func count(_ method: String) -> Int {
                transport.snapshot().filter { $0["method"] as? String == method }.count
            }
            for _ in 0..<100 where count("thread/queue/list") == 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(count("thread/queue/list"), 1)
            if disconnect { review.disconnect() } else { review.stop() }
            monitor.cancel()
            _ = await monitor.result
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(count("thread/queue/delete"), disconnect ? 0 : 1)
            XCTAssertEqual(count("thread/queue/add"), 1)
            await client.stopServer()
        }
    }
}
