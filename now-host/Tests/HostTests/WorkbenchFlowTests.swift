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
        XCTAssertEqual(event?.choiceLabels, ["Debug", "Release"])
        XCTAssertEqual(event?.freeText, false)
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
    @MainActor
    func testReceiptsSurviveServiceRestartAndStayMachineScoped() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let receipts = ChatReceipts(defaults: defaults)
        XCTAssertTrue(receipts.reserve("a-1", machine: "one"))
        XCTAssertFalse(ChatReceipts(defaults: defaults).reserve("a-1", machine: "one"))
        receipts.mark("a-1", on: "one", conversation: "now/a", outcome: .unknown)
        let restored = ChatReceipts(defaults: defaults)
        XCTAssertEqual(restored.latest(on: "one", conversation: "now/a"), .unknown)
        XCTAssertNil(restored.latest(on: "two", conversation: "now/a"))
        XCTAssertNil(restored.latest(on: "one", conversation: "codex/a"))
        restored.mark("a-1", on: "one", conversation: "now/a", outcome: .completed)
        XCTAssertEqual(ChatReceipts(defaults: defaults).latest(on: "one", conversation: "now/a"), .completed)
        XCTAssertTrue(receipts.reserve("a-1", machine: "two"))
        XCTAssertFalse(receipts.reserve("", machine: "one"))
        for id in 1...64 { XCTAssertTrue(receipts.reserve(String(id), machine: "one")) }
        XCTAssertTrue(receipts.reserve("a-1", machine: "one"))
    }

    @MainActor
    func testExplicitMultiRootDestinationsPreserveProject() throws {
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        let project = CodexProject(id: "work", name: "Workshop", roots: [
            .init(path: "/example/a"), .init(path: "/example/b"), .init(path: "/")])
        let row = library.sidebarRow(project)
        XCTAssertNil(row.draft)
        let choices = library.destinations(project, row: row)
        XCTAssertEqual(choices.count, 2)
        for (choice, root) in zip(choices, project.roots) {
            let target = try XCTUnwrap(library.resolve(try XCTUnwrap(choice.draft)))
            XCTAssertEqual(target.cwd, root.path)
            XCTAssertEqual(target.newProject, project.id)
        }
    }

    @MainActor
    func testTransferNeedsScopedApprovalForEachCall() async throws {
        var pending: ChatStatus?
        let review = CodexReview(request: 73) { pending = $0 }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let transfer = ChatArtifactTransfer(directory: root.path, machine: "guest-1", review: review)
        func call(_ path: String) -> ChatToolCall {
            ChatToolCall(id: "app", name: "now_guest_files_upload_file",
                         argumentsJSON: #"{"localPath":"\#(path)","destinationPath":"Lab:Ink","container":"macbinary"}"#)
        }
        let outside = await transfer.authorize(call("../Other.bin"))
        XCTAssertNil(outside)
        XCTAssertNil(pending)
        let request = call("Ink.bin")
        for allow in [false, true] {
            pending = nil
            let task = Task { await transfer.authorize(request) }
            for _ in 0..<500 where pending == nil { try await Task.sleep(for: .milliseconds(1)) }
            guard let row = pending else { review.stop(); return XCTFail("no approval") }
            XCTAssertTrue(row.approval?.contains("guest-1 at Lab:Ink") == true)
            XCTAssertTrue(review.answer(try XCTUnwrap(allow ? row.allowRef : row.denyRef)))
            let grant = await task.value
            XCTAssertEqual(grant?.canonicalRoot.path, allow ? root.resolvingSymlinksInPath().path : nil)
        }
    }
}
