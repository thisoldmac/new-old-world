import XCTest
@testable import Host

final class WorkbenchFlowTests: XCTestCase {
    @MainActor
    func testQuestionNeverGrantsPermissionAndDoesNotReplay() async throws {
        var event: ChatStatus?
        let review = CodexReview(request: 9) { event = $0 }
        let question = try XCTUnwrap(CodexQuestion(["id": "a", "question": "Which build?",
            "options": [["label": "Debug"], ["label": "Release"]]]))
        let pending = Task { await review.ask(question) }
        for _ in 0..<100 where event == nil { await Task.yield() }
        let ref = try XCTUnwrap(event?.allowRef)
        XCTAssertFalse(review.answer(ref))
        XCTAssertFalse(review.answer(ref, text: "3"))
        XCTAssertTrue(review.answer(ref, text: "2"))
        let result = await pending.value
        XCTAssertEqual(result, "Release")
        XCTAssertFalse(review.answer(ref, text: "1"))
        event = nil
        let permission = Task { await review.ask("Launch the staged build?") }
        for _ in 0..<100 where event == nil { await Task.yield() }
        XCTAssertFalse(review.answer(try XCTUnwrap(event?.allowRef), text: "yes"))
        review.stop()
        let allowed = await permission.value
        XCTAssertFalse(allowed)
        XCTAssertNil(CodexQuestion(["id": "a", "question": "secret", "isSecret": true]))
    }

    func testReviewIncludesEvidenceOnlyInRequestedView() throws {
        let data = try JSONSerialization.data(withJSONObject: ["data": [["items": [
            ["type":"commandExecution", "command":"make", "exitCode":1, "aggregatedOutput":"Palette.c:42 failed"],
            ["type":"reasoning", "text":"never display"],
            ["type":"fileChange", "changes":[["path":"Palette.c","diff":"@@\n-red\n+blue"]]],
            ["type":"agentMessage","phase":"final_answer","text":"Ready"]
        ]]]])
        let work = try WorkbenchHistory.codex(data, view: .work, query: nil).map(\.text).joined()
        XCTAssertTrue(work.contains("exit 1"))
        XCTAssertFalse(work.contains("Palette.c:42"))
        XCTAssertFalse(work.contains("never display"))
        XCTAssertTrue(try WorkbenchHistory.codex(data, view: .output, query: nil).contains { $0.text.contains("Palette.c:42") })
        XCTAssertTrue(try WorkbenchHistory.codex(data, view: .changes, query: nil).contains { $0.text.contains("+blue") })
        XCTAssertEqual(try WorkbenchHistory.codex(data, view: .search, query: "ready").last?.text, "Ready")
        XCTAssertEqual(try CodexTarget.recent(data).map(\.text), ["Ready"])
    }
}
