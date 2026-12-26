import XCTest
@testable import Host

final class ChatTimelineTests: XCTestCase {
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
