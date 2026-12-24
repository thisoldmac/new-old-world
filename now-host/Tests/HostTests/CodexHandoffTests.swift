import XCTest
@testable import Host

final class CodexHandoffTests: XCTestCase {
    func testResumeRefusesNetworkOrAnotherWorkspaceBeforeStarting() async throws {
        for (cwd, network) in [("/other", false), ("/fixture", true)] {
            let transport = ScriptedCodexTransport(responses: [
                "config/read": [["config": [
                    "web_search": "disabled", "mcp_servers": [String: Any](),
                    "features": ["plugins": false, "hooks": false, "apps": false],
                ]]],
                "model/list": [["data": [["id": "test", "isDefault": true]]]],
                "thread/resume": [["thread": ["id": "one"], "cwd": cwd,
                    "approvalPolicy": "never", "sandbox": [
                        "type": "workspaceWrite", "networkAccess": network,
                        "writableRoots": [String](),
                    ]]],
            ])
            let client = CodexAppServerClient(transport: transport)
            do {
                _ = try await client.continueThread(
                    CodexTarget(id: "one", cwd: "/fixture"), prompt: "new input")
                XCTFail("Unexpected workspace or network permission")
            } catch {
                let methods = transport.messages.compactMap { $0["method"] as? String }
                XCTAssertTrue(methods.contains("thread/resume"))
                XCTAssertFalse(methods.contains("turn/start"))
            }
        }
    }

    func testLogicalLinesAndWorkspaceActivity() throws {
        let long = String(repeating: "multi word ", count: 28)
        let data = try CodexJSON.data(["data": [["items": [
            ["type": "agentMessage", "phase": "final_answer", "text": long + "\nnext"],
        ]]]])
        let rows = try CodexTarget.recent(data)
        XCTAssertNil(rows[0].continuation)
        XCTAssertEqual(rows[1].continuation, true)
        XCTAssertNil(rows.last?.continuation)
        XCTAssertEqual(rows.dropLast().map(\.text).joined(), long)
        let edit = CodexAppServerClient.workSummary(["type": "fileChange",
            "changes": [["path": "/fixture/main.c"]], "status": "completed"])
        XCTAssertEqual(edit?.text, "Edited main.c")
        let cmd = CodexAppServerClient.workSummary(["type": "commandExecution",
            "command": "ignored", "exitCode": 9])
        XCTAssertEqual(cmd?.failed, true)
        XCTAssertEqual(cmd?.text, "Local command - exit 9")
        XCTAssertNil(CodexAppServerClient.workSummary(["type": "reasoning"]))
    }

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

    func testHistoryWrapsEachSourceLineIndependently() throws {
        let first = String(repeating: "x", count: 68)
        let text = first + "\n- One short bullet.\n\nLast line."
        let data = try CodexJSON.data(["data": [["items": [
            ["type": "agentMessage", "phase": "final_answer", "text": text],
        ]]]])
        let rows = try CodexTarget.recent(data)
        XCTAssertEqual(rows.map(\.text), [first, "- One short bullet.", "", "Last line."])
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
