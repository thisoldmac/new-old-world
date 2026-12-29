import XCTest
@testable import Host

final class ChatTimelineTests: XCTestCase {
    @MainActor func testProviderErrorSurvivesRefreshAndNewSession() async throws {
        let reason = String(repeating: "Provider rejected this request. ", count: 10) + "End."
        let item: [String: Any] = ["type": "userMessage", "clientId": "mine",
                                   "content": [["type": "text", "text": "Build"]]]
        let failed: [String: Any] = ["status": "failed", "items": [item],
            "error": ["message": reason, "additionalDetails": "private details"]]
        let page: [String: Any] = ["data": [failed]]
        let active: [String: Any] = ["data": [["status": "inProgress", "items": [item]]]]
        let transport = ScriptedCodexTransport(responses: ["thread/turns/list": [active, page, page, page]])
        let reader = CodexAppServerClient(transport: transport)
        defer { Task { await reader.stopServer() } }
        func session() throws -> CodexLibrary {
            let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
            let library = CodexLibrary(key: key)
            XCTAssertTrue(library.select(library.register(CodexTarget(id: "thread", cwd: "/tmp"))))
            return library
        }
        let library = try session()
        let initial = try await library.page(ChatHistory(id: 1, since: ""), reader: reader)
        let next = try await library.page(ChatHistory(id: 2, since: initial.revision), reader: reader)
        let unchanged = try await library.page(ChatHistory(id: 3, since: next.revision), reader: reader)
        let reopened = try await session().page(ChatHistory(id: 4, since: ""), reader: reader)
        XCTAssertTrue(unchanged.unchanged == true)
        XCTAssertEqual(next.rows, reopened.rows)
        XCTAssertEqual(next.state, "failed")
        XCTAssertEqual(next.rows.first?.text, "Build")
        XCTAssertTrue(next.rows.dropFirst().allSatisfy { $0.kind == "note" && $0.failed == true })
        XCTAssertEqual(next.rows.dropFirst().map(\.text).joined(), "Codex: " + reason)
        let data = try CodexJSON.data(page)
        XCTAssertEqual(try CodexTarget.recent(data), next.rows)
        XCTAssertEqual(try CodexAppServerClient.ownerTurn(data, clientID: "mine")?.failure, "Codex: " + reason)
        XCTAssertEqual(try WorkbenchHistory.codex(data, view: .work, query: nil), Array(next.rows.dropFirst()))
        let live = ChatResult(id: 33, ok: false, code: "provider-error", message: reason)
        XCTAssertEqual(ChatWireService.fittingResult(live).message, reason)
        var huge = live
        huge.message = String(repeating: "\n\\", count: 5000)
        let fit = ChatWireService.fittingResult(huge)
        XCTAssertTrue(fit.message?.hasSuffix("...") == true)
        XCTAssertLessThan(try ControlMessageCodec.encode(.chatResult(fit)).count, ChatDeltaChunking.controlCap)
        XCTAssertTrue(CodexTurnFailure.rows(["status": "completed", "error": ["message": "stale"]]).isEmpty)
        XCTAssertEqual(CodexTurnFailure.rows(["status": "failed"]).first?.failed, true)
    }

    func testLiveFailurePreservesPublicMessage() async throws {
        let transport = ScriptedCodexTransport(responses: ["turn/start": [["turn": ["id": "turn"]]]])
        let client = CodexAppServerClient(transport: transport)
        let stream = try await client.runWorkspaceTurn(CodexTarget(id: "one", cwd: "/fixture"),
            prompt: "Test", effort: nil, tools: nil)
        transport.emit(["method": "turn/completed", "params": ["turn": ["id": "turn", "status": "failed",
            "error": ["message": "Rate limit reached.", "additionalDetails": "private"]]]])
        do {
            for try await _ in stream {}
            XCTFail("Failed turn completed")
        } catch ChatFault.refuse(_, let reason) {
            XCTAssertEqual(reason, "Codex: Rate limit reached.")
        }
        await client.stopServer()
    }

    private var command: [String: Any] {
        ["id": "item-one", "type": "commandExecution", "exitCode": 0,
         "command": "/bin/zsh -lc 'export TOKEN=private; swift test --filter Example'",
         "commandActions": [["type": "unknown"]], "aggregatedOutput": "selected output"]
    }

    @MainActor func testConversationReplayAndDetailAgree() throws {
        let step = try XCTUnwrap(CodexStep.project(command))
        let replay = ChatTurnReplay(history: [], prompt: "Test")
        replay.record(.workSummary(step))
        let items: [[String: Any]] = [
            ["type": "agentMessage", "phase": "commentary", "text": "Checking **tests**"],
            command,
            ["id": "another", "type": "commandExecution", "exitCode": 7, "command": "make",
             "aggregatedOutput": "unrelated output"],
            ["type": "reasoning", "text": "hidden"]
        ]
        let data = try CodexJSON.data(["data": [["status": "completed", "durationMs": 91000, "items": items]]])
        let rows = try CodexTarget.recent(data, activity: true)
        XCTAssertEqual(rows.map(\.kind), ["model", "tool", "tool", "tool"])
        XCTAssertEqual(rows[1], replay.rows.last)
        XCTAssertEqual(rows[1].text, "Ran swift test")
        XCTAssertEqual(rows[2].failed, true)
        XCTAssertEqual(rows.last?.text, "Worked for 1m 31s")
        let detail = try WorkbenchHistory.codex(data, view: .output, query: XCTUnwrap(step.call))
        XCTAssertTrue(detail.first?.text.hasPrefix("$ /bin/zsh") == true)
        XCTAssertEqual(detail.last?.text, "selected output")
        XCTAssertFalse(detail.contains { $0.text.contains("unrelated") })
        XCTAssertTrue(try WorkbenchHistory.codex(data, view: .output, query: "stale").isEmpty)
        let message = ControlMessage.chatTranscript(ChatTranscript(id: 2, rows: rows, more: false))
        let encoded = try ControlMessageCodec.encode(message)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("private"))
    }

    @MainActor func testRunningAndFailedActivity() throws {
        var item = command
        item["status"] = "inProgress"
        let data = try CodexJSON.data(["data": [["items": [item]]]])
        let rows = try CodexTarget.recent(data, activity: true)
        XCTAssertEqual(rows.first?.text, "Running swift test")
        XCTAssertEqual(rows.first?.kind, "note")
        let replay = ChatTurnReplay(history: [], prompt: "Build")
        let failed = ChatStep.localTool("build", failed: true)
        replay.record(.workSummary(failed))
        XCTAssertEqual(replay.rows.last?.failed, true)
        XCTAssertEqual(replay.rows.last?.action, .tool)
    }

    @MainActor func testDeclinedCommandNeverClaimsExecution() throws {
        var item = command
        item["status"] = "declined"
        item.removeValue(forKey: "exitCode")
        let step = try XCTUnwrap(CodexStep.project(item))
        XCTAssertEqual(step.text, "Command denied")
        XCTAssertTrue(step.failed)
        let data = try CodexJSON.data(["data": [["items": [item]]]])
        let row = try XCTUnwrap(CodexTarget.recent(data, activity: true).first)
        XCTAssertEqual(row.text, "Command denied")
        XCTAssertEqual(row.call, step.call)
    }

    func testActionLabelsDoNotExposeArguments() {
        for (cmd, label) in [("git -C /private/path diff", "Ran git diff"),
                             ("rg secret", "Searched files with rg"),
                             ("scripts/test-native chat", "Ran test-native"),
                             ("unknown sensitive", "Shell command")] {
            var item = command
            item["command"] = cmd
            XCTAssertEqual(CodexStep.project(item)?.text, label)
        }
    }

    @MainActor func testOutputPagingIsForwardAndBounded() {
        let rows = CodexTarget.lines(String(repeating: "abc\n", count: 80), kind: "model")
        var fetched: [ChatTranscriptRow] = []
        while fetched.count < rows.count {
            let page = CodexTarget.outputPage(rows, request: ChatHistory(id: 1, cursor: fetched.count))
            guard !page.rows.isEmpty else { return XCTFail("no progress") }
            fetched += page.rows
            XCTAssertEqual(page.more, fetched.count < rows.count)
        }
        XCTAssertEqual(fetched, rows)
    }
}
