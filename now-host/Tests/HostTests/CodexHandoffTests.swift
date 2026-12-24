import XCTest
@testable import Host

final class CodexHandoffTests: XCTestCase {
    func testLiveFixture() async throws {
        guard let id = ProcessInfo.processInfo.environment["NOW_CODEX_FIXTURE"],
              let root = ProcessInfo.processInfo.environment["NOW_CODEX_FIXTURE_DIR"]
        else { throw XCTSkip("Set the disposable Codex fixture and directory") }
        let reader = CodexAppServerClient()
        defer { Task { await reader.stopServer() } }
        let target = try await reader.lookup(id)
        guard target.cwd == root else { return XCTFail("Wrong fixture") }
        let history = try await reader.recentHistory(target)
        XCTAssertTrue(history.contains { $0.text.contains("BLUEBIRD") })
        let client = try await reader.workspaceClient(target)
        defer { Task { await client.stopServer() } }
        let stream = try await client.continueThread(target, prompt:
            "Use the shell to write the remembered code to proof.txt here. Test the contents locally, then reply with the code. No network.")
        var reply = ""
        for try await event in stream {
            if case .textDelta(let text) = event { reply += text }
        }
        XCTAssertTrue(reply.contains("BLUEBIRD"))
        XCTAssertEqual(try String(contentsOfFile: root + "/proof.txt", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), "BLUEBIRD")
    }

    @MainActor func testLimitedHistory() throws {
        let data = try CodexJSON.data(["data": [["items": [
            ["type": "userMessage", "content": [["type": "text", "text": "hello"]]],
            ["type": "commandExecution", "text": "hidden"],
            ["type": "agentMessage", "phase": "commentary", "text": "hidden"],
            ["type": "agentMessage", "phase": "final_answer", "text": "world"],
        ]]]])
        let rows = try CodexTarget.recent(data)
        XCTAssertEqual(rows.map(\.text), ["hello", "world"])
        let big = Array(repeating: ChatTranscriptRow(kind: "person",
            text: String(repeating: "\u{01}", count: 78)), count: 30)
        let page = CodexTarget.page(big, request: ChatHistory(id: 2))
        XCTAssertTrue(page.more)
        XCTAssertFalse(page.rows.isEmpty)
        XCTAssertLessThanOrEqual(try ControlMessageCodec.encode(.chatTranscript(page)).count, 4096)
    }
}
