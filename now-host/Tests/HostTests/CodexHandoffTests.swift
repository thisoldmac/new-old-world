import XCTest
@testable import Host

final class CodexHandoffTests: XCTestCase {
    func testDesktopWaitUsesOnlyMatchingLiveStatus() async throws {
        func status(_ id: String, _ flag: String) -> [String: Any] {
            ["thread": ["id": id, "status": ["type": "active", "activeFlags": [flag]]]]
        }
        let transport = ScriptedCodexTransport(responses: ["thread/read": [
            status("other", "waitingOnApproval"), status("one", "waitingOnApproval"),
            status("one", "waitingOnUserInput"), ["thread": ["id": "one", "status": ["type": "notLoaded"]]]
        ]])
        let client = CodexAppServerClient(transport: transport)
        for expected: String? in [nil, "approval", "question", nil] {
            let state = await client.desktopWait("one")
            XCTAssertEqual(state, expected)
        }
        await client.stopServer()
    }

    func testProjectlessStartOmitsBothProjectAndResumeIdentity() async throws {
        let transport = ScriptedCodexTransport(responses: [
            "config/read": [["config": [
                "web_search": "disabled", "mcp_servers": [String: Any](),
                "features": ["plugins": false, "hooks": false, "apps": false]
            ]]],
            "model/list": [["data": [["id": "test", "isDefault": true]]]],
            "thread/start": [["thread": ["id": "created"], "cwd": "/fixture",
                "approvalPolicy": "on-request", "approvalsReviewer": "user",
                "sandbox": ["type": "workspaceWrite", "networkAccess": false, "writableRoots": [String]()]]]
        ])
        let client = CodexAppServerClient(transport: transport)
        let draft = CodexTarget(id: "draft", cwd: "/fixture", projectlessDraft: true)
        let created = try await client.prepareWorkspace(draft)
        XCTAssertEqual(created.id, "created")
        let start = try XCTUnwrap(transport.snapshot().first { $0["method"] as? String == "thread/start" })
        let params = try XCTUnwrap(start["params"] as? [String: Any])
        XCTAssertNil(params["projectId"])
        XCTAssertNil(params["threadId"])
        await client.stopServer()
    }

    func testBundledRuntimeAndFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cli = root.appendingPathComponent("ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
        try FileManager.default.createDirectory(at: cli.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fallback = URL(fileURLWithPath: "/tmp/standalone")
        XCTAssertEqual(ChatRuntimeLocator.codex(applications: root) { fallback }, fallback)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: cli)
        XCTAssertEqual(ChatRuntimeLocator.codex(applications: root) { fallback }, cli)
    }

    func testSettingsAcceptTheSameProjectViaItsFilesystemAlias() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("source")
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
        let response = ["thread": ["id": "one", "cwd": alias.path, "model": "test"]]
        let transport = ScriptedCodexTransport(responses: ["thread/read": [response, response]])
        let reader = CodexAppServerClient(transport: transport)
        let settings = try await reader.settings(CodexTarget(id: "one", cwd: folder.path))
        XCTAssertEqual(settings?.model, "test")
        let other = try await reader.settings(CodexTarget(id: "one", cwd: root.path))
        XCTAssertNil(other)
    }

    private func workspaceTransport(_ field: String, _ value: Any) -> ScriptedCodexTransport {
        var config: [String: Any] = [
            "web_search": "disabled", "mcp_servers": [String: Any](),
            "features": ["plugins": false, "hooks": false, "apps": false]
        ]
        var sandbox: [String: Any] = [
            "type": "workspaceWrite", "networkAccess": false, "writableRoots": [String]()
        ]
        var resume: [String: Any] = [
            "thread": ["id": "one"], "cwd": "/fixture",
            "approvalPolicy": "on-request", "approvalsReviewer": "user"
        ]
        if config[field] != nil { config[field] = value }
        else if sandbox[field] != nil { sandbox[field] = value }
        else { resume[field] = value }
        resume["sandbox"] = sandbox
        return ScriptedCodexTransport(responses: [
            "config/read": [["config": config]],
            "model/list": [["data": [["id": "test", "isDefault": true]]]],
            "thread/resume": [resume], "turn/start": [["turn": [:]]]
        ])
    }

    func testWorkspaceDiagnostics() async throws {
        let cases: [(String, Any, String)] = [
            ("cwd", "/private-value", "folder"),
            ("thread", ["id": "private-value"], "thread ID"),
            ("approvalPolicy", "never", "approval policy"),
            ("approvalsReviewer", "auto_review", "reviewer"),
            ("type", "dangerFullAccess", "sandbox type"),
            ("networkAccess", true, "network"),
            ("writableRoots", ["relative/private-value"], "writable roots"),
            ("web_search", "live", "web search"),
            ("mcp_servers", ["private-value": ["enabled": true]], "MCP"),
            ("model", "private-value", "model")
        ]
        for (field, value, expected) in cases {
            let transport = workspaceTransport(field, value)
            let client = CodexAppServerClient(transport: transport)
            do {
                _ = try await client.continueThread(CodexTarget(id: "one", cwd: "/fixture"),
                    prompt: "private-value", model: field == "model" ? "private-value" : nil)
                XCTFail("Accepted \(field)")
            } catch let refusal as CodexNotSubmitted {
                XCTAssertTrue(refusal.reason.contains(expected), refusal.reason)
                XCTAssertFalse(refusal.reason.contains("private-value"))
                XCTAssertLessThanOrEqual(refusal.reason.utf8.count, 90)
            } catch { XCTFail("Missing preflight diagnosis for \(field): \(error)") }
            let methods = transport.snapshot().compactMap { $0["method"] as? String }
            if !["web_search", "mcp_servers", "model"].contains(field) {
                XCTAssertTrue(methods.contains("thread/resume"))
            }
            XCTAssertFalse(methods.contains("turn/start"))
            await client.stopServer()
        }
    }

    func testDraftDoesNotInheritWritableRoots() throws {
        let draft = CodexTarget(id: "draft", cwd: "/fixture", projectlessDraft: true)
        let reply: [String: Any] = [
            "thread": ["id": "new"], "cwd": "/fixture",
            "approvalPolicy": "on-request", "approvalsReviewer": "user",
            "sandbox": ["type": "workspaceWrite", "networkAccess": false, "writableRoots": ["/other"]]
        ]
        XCTAssertThrowsError(try CodexDiagnostics.validateWorkspace(reply, target: draft, mode: .ask)) {
            XCTAssertTrue(($0 as? CodexNotSubmitted)?.reason.contains("new thread") == true)
        }
    }

    func testUnconfirmedTurnIsNeverPresentedAsUnsent() async throws {
        let transport = workspaceTransport("cwd", "/fixture")
        let client = CodexAppServerClient(transport: transport)
        do {
            _ = try await client.continueThread(CodexTarget(id: "one", cwd: "/fixture"), prompt: "test")
            XCTFail("Accepted an empty turn receipt")
        } catch ChatFault.refuse(_, let reason) {
            XCTAssertTrue(reason.contains("turn ID"), reason)
        }
        XCTAssertEqual(transport.snapshot().filter { $0["method"] as? String == "turn/start" }.count, 1)
        await client.stopServer()
    }

    @MainActor
    func testLiveLibraryMetadata() async throws {
        guard ProcessInfo.processInfo.environment["NOW_CODEX_DIRECTORY_QA"] == "1"
        else { throw XCTSkip("Requires local projects and threads") }
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        try await library.navigate("browse", reader: reader)
        XCTAssertTrue(library.listing?.contains { $0.origin == "codex" } == true)
        try await library.navigate("home", reader: reader)
        try await library.navigate("projects", reader: reader)
        var count = 0
        var found = false
        repeat {
            let rows = try XCTUnwrap(library.listing)
            let projects = rows.filter { !["home", "back", "next", "new"].contains($0.ref) }
            count += projects.count
            if !found, let project = projects.first {
                try await library.navigate(project.ref, reader: reader)
                found = library.listing?.contains { $0.origin == "codex" } == true
                try await library.navigate("parent", reader: reader)
            }
            if !library.canNavigate("next") { break }
            try await library.navigate("next", reader: reader)
        } while count < 100
        print("Directory QA project count", count)
        XCTAssertGreaterThan(count, 0)
        XCTAssertTrue(found)
    }

    @MainActor
    func testApprovalRoundTripAndSessionModes() async throws {
        XCTAssertEqual(CodexMode.auto.reviewer, "auto_review")
        XCTAssertEqual(CodexMode.bypass.sandbox, "dangerFullAccess")
        XCTAssertEqual(CodexMode.ask.policy, "on-request")

        var sent: ChatStatus?
        let review = CodexReview(request: 12) { sent = $0 }
        let ready = expectation(description: "Command decision")
        let transport = ScriptedCodexTransport(responses: [
            "config/read": [["config": [
                "web_search": "disabled", "mcp_servers": [String: Any](),
                "features": ["plugins": false, "hooks": false, "apps": false],
            ]]],
            "model/list": [["data": [["id": "test", "isDefault": true,
                "supportedReasoningEfforts": [["reasoningEffort": "high"]]]]]],
            "thread/resume": [["thread": ["id": "one"], "cwd": "/fixture",
                "approvalPolicy": "on-request", "approvalsReviewer": "user", "sandbox": [
                    "type": "workspaceWrite", "networkAccess": false, "writableRoots": ["/fixture", "/other"],
                ]]],
            "turn/start": [["turn": ["id": "turn"]]]
        ])
        let client = CodexAppServerClient(transport: transport, review: review)
        let stream = try await client.continueThread(CodexTarget(id: "one", cwd: "/fixture"), prompt: "test", effort: "high")
        let start = transport.snapshot().first { $0["method"] as? String == "turn/start" }
        XCTAssertEqual((start?["params"] as? [String: Any])?["effort"] as? String, "high")
        let params = try XCTUnwrap(start?["params"] as? [String: Any])
        let sandbox = try XCTUnwrap(params["sandboxPolicy"] as? [String: Any])
        XCTAssertEqual(sandbox["writableRoots"] as? [String], [])
        XCTAssertEqual(sandbox["networkAccess"] as? Bool, false)
        XCTAssertEqual(params["approvalsReviewer"] as? String, "user")
        defer { withExtendedLifetime(stream) {} }
        transport.emit(["id": 200, "method": "item/commandExecution/requestApproval",
            "params": ["turnId": "turn", "threadId": "one", "command": "build", "cwd": "/other"]])
        for _ in 0..<100 where sent == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        let message = try XCTUnwrap(sent)
        XCTAssertTrue(message.approval?.contains("build") == true)
        XCTAssertTrue(message.approval?.contains("/other") == true)
        transport.emit(["id": "input", "method": "item/tool/requestUserInput",
            "params": ["turnId": "turn", "threadId": "one", "questions": [
                ["id": "size", "question": "Which size?", "options": [["label": "Small"], ["label": "Large"]]]
            ]]])
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(sent?.allowRef, message.allowRef)
        XCTAssertFalse(review.answer("wrong"))
        let ref = try XCTUnwrap(message.allowRef)
        XCTAssertTrue(review.answer(ref))
        XCTAssertFalse(review.answer(ref))
        for _ in 0..<100 {
            if transport.snapshot().contains(where: { $0["id"] as? Int == 200 &&
                ($0["result"] as? [String: String])?["decision"] == "accept" }) {
                ready.fulfill()
                break
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await fulfillment(of: [ready], timeout: 1)
        for _ in 0..<100 where sent?.question == nil { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(sent?.choiceLabels, ["Small", "Large"])
        let old = try XCTUnwrap(sent?.allowRef)
        review.renewReferences()
        review.present()
        XCTAssertFalse(review.answer(old, text: "1"))
        XCTAssertTrue(review.answer(try XCTUnwrap(sent?.allowRef), text: "2"))
        for _ in 0..<100 where !transport.snapshot().contains(where: { $0["id"] as? String == "input" }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let reply = transport.snapshot().first { $0["id"] as? String == "input" }
        let answers = reply?["result"] as? [String: [String: [String: [String]]]]
        XCTAssertEqual(answers?["answers"]?["size"]?["answers"], ["Large"])
        await client.stopServer()
    }

    @MainActor
    func testLongNetworkApprovalIsCompleteOrRefused() async throws {
        let decision = try XCTUnwrap(CodexDecision(method: "item/commandExecution/requestApproval", params: [
            "networkApprovalContext": ["host": "example.test", "protocol": "https"],
            "command": String(repeating: "x", count: 3400), "reason": "Download source"
        ]))
        var frames = [ChatStatus]()
        let legacy = CodexReview(request: 5) { frames.append($0) }
        let allowed = await legacy.ask(decision.detail)
        XCTAssertFalse(allowed)
        XCTAssertNil(frames.last?.allowRef)
        frames.removeAll()
        let review = CodexReview(request: 6, parts: true) { frames.append($0) }
        let task = Task { await review.ask(decision.detail, source: .number(0)) }
        for _ in 0..<100 where frames.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(frames.compactMap(\.reviewPart).joined(), decision.detail)
        XCTAssertEqual(frames.compactMap(\.reviewIndex), Array(frames.indices))
        XCTAssertTrue(frames.allSatisfy { $0.reviewCount == frames.count && $0.reviewKind == "approval" })
        let ref = try XCTUnwrap(frames.last?.allowRef)
        review.resolved(.number(0))
        XCTAssertEqual(frames.last?.expiredRef, ref)
        XCTAssertFalse(review.answer(ref))
        let result = await task.value
        XCTAssertFalse(result)
    }

    func testResumedWorkspaceUsesSelectedReviewerWithoutInheritingExtraWrites() async throws {
        for mode in [CodexMode.auto, .bypass] {
            let transport = ScriptedCodexTransport(responses: [
                "config/read": [["config": [
                    "web_search": "disabled", "mcp_servers": [String: Any](),
                    "features": ["plugins": false, "hooks": false, "apps": false]
                ]]],
                "model/list": [["data": [["id": "test", "isDefault": true]]]],
                "thread/resume": [["thread": ["id": "one"], "cwd": "/fixture",
                    "approvalPolicy": mode.policy, "approvalsReviewer": mode.reviewer,
                    "sandbox": ["type": mode.sandbox, "networkAccess": false, "writableRoots": ["/other"]]]],
                "turn/start": [["turn": ["id": "turn"]]]
            ])
            let client = CodexAppServerClient(transport: transport, mode: mode)
            let stream = try await client.continueThread(CodexTarget(id: "one", cwd: "/fixture"), prompt: "test")
            defer { withExtendedLifetime(stream) {} }
            let starts = transport.snapshot().filter { $0["method"] as? String == "turn/start" }
            XCTAssertEqual(starts.count, 1)
            let params = try XCTUnwrap(starts.first?["params"] as? [String: Any])
            let sandbox = try XCTUnwrap(params["sandboxPolicy"] as? [String: Any])
            XCTAssertEqual(params["approvalsReviewer"] as? String, mode == .auto ? "auto_review" : "user")
            XCTAssertEqual(params["approvalPolicy"] as? String, mode == .auto ? "on-request" : "never")
            if mode == .auto {
                XCTAssertEqual(sandbox["type"] as? String, "workspaceWrite")
                XCTAssertEqual(sandbox["writableRoots"] as? [String], [])
                XCTAssertEqual(sandbox["networkAccess"] as? Bool, false)
            } else {
                XCTAssertEqual(sandbox["type"] as? String, "dangerFullAccess")
            }
            await client.stopServer()
        }
    }

    func testOwnerProgressPrecedesFinalAndDoesNotReplayPollingSnapshots() async throws {
        let items: [[String: Any]] = [
            ["type": "userMessage", "clientId": "mine"],
            ["id": "r", "type": "reasoning", "text": "private"],
            ["id": "c", "type": "agentMessage", "phase": "commentary", "text": "Checking files"],
            ["id": "a", "type": "commandExecution", "status": "completed", "exitCode": 0,
             "command": "private", "aggregatedOutput": "private"],
            ["id": "b", "type": "mcpToolCall", "status": "completed", "tool": "now_list_processes"]
        ]
        let final = ["id": "f", "type": "agentMessage", "phase": "final_answer", "text": "Done"]
        let transport = ScriptedCodexTransport(responses: [
            "thread/queue/add": [["queuedSubmission": ["id": "q", "clientUserMessageId": "mine"]]],
            "thread/queue/list": [["data": []]],
            "thread/turns/list": [
                ["data": [["status": "interrupted", "items": items]]],
                ["data": [["status": "completed", "items": items + [final]]]]
            ]
        ])
        let client = CodexAppServerClient(transport: transport)
        let stream = await client.ownerStream(CodexTarget(id: "one", cwd: "/fixture"),
                                              prompt: "check", clientID: "mine")
        var steps: [String] = []
        for try await event in stream {
            switch event {
            case .textDelta(let text): steps.append(text)
            case .workSummary(let step):
                XCTAssertFalse(step.failed)
                steps.append(step.text)
            case .activity(let line):
                XCTAssertFalse(line.contains("private"))
                if line == "Thinking..." { steps.append(line) }
            case .finished: break
            }
        }
        XCTAssertEqual(steps, ["Thinking...", "Checking files\n", "Shell command",
                               "List processes", "Done"])
        let polls = transport.snapshot().filter { $0["method"] as? String == "thread/turns/list" }
        XCTAssertEqual(polls.compactMap { ($0["params"] as? [String: Any])?["itemsView"] as? String },
                       ["full", "full"])
        await client.stopServer()
    }

    func testOwnerUsesSummaryWhenADifferentTurnIsNewest() async throws {
        func page(_ client: String) -> [String: Any] {
            ["data": [["status": "completed", "items": [
                ["type": "userMessage", "clientId": client],
                ["id": "a", "type": "agentMessage", "phase": "commentary", "text": "other activity"],
                ["type": "agentMessage", "phase": "final_answer", "text": client]
            ]]]]
        }
        let transport = ScriptedCodexTransport(responses: [
            "thread/queue/add": [["queuedSubmission": ["id": "q", "clientUserMessageId": "mine"]]],
            "thread/queue/list": [["data": []]],
            "thread/turns/list": [page("other"), ["data": [["status": "completed", "items": [
                ["type": "userMessage", "clientId": "mine"],
                ["type": "agentMessage", "phase": "final_answer", "text": "mine"]
            ]]]]]
        ])
        let client = CodexAppServerClient(transport: transport)
        let stream = await client.ownerStream(CodexTarget(id: "one", cwd: "/fixture"),
                                              prompt: "check", clientID: "mine")
        var text = ""
        for try await event in stream {
            if case .textDelta(let delta) = event { text += delta }
        }
        XCTAssertEqual(text, "mine")
        let polls = transport.snapshot().filter { $0["method"] as? String == "thread/turns/list" }
        XCTAssertEqual(polls.compactMap { ($0["params"] as? [String: Any])?["itemsView"] as? String },
                       ["full", "summary"])
        await client.stopServer()
    }

    func testSteerUsesTheLiveTurnAndNeverStartsAnother() async throws {
        let transport = ScriptedCodexTransport(responses: [
            "turn/start": [["turn": ["id": "active"]]],
            "turn/steer": [["turnId": "active"]]
        ])
        let client = CodexAppServerClient(transport: transport)
        let target = CodexTarget(id: "one", cwd: "/kit")
        let stream = try await client.runWorkspaceTurn(target, prompt: "first", effort: nil, tools: nil)
        try await client.steer(threadID: "one", text: "use blue")
        do {
            try await client.steer(threadID: "another", text: "wrong")
            XCTFail("Steered another thread")
        } catch {}
        let messages = transport.snapshot().filter { ($0["method"] as? String)?.hasPrefix("turn/") == true }
        XCTAssertEqual(messages.compactMap { $0["method"] as? String }, ["turn/start", "turn/steer"])
        let params = try XCTUnwrap(messages.last?["params"] as? [String: Any])
        XCTAssertEqual(params["expectedTurnId"] as? String, "active")
        XCTAssertEqual(params["threadId"] as? String, "one")
        XCTAssertEqual((params["input"] as? [[String: String]])?.first?["text"], "use blue")
        withExtendedLifetime(stream) {}
        await client.stopServer()
    }

    @MainActor
    func testReplayBoundsTheActualEncodedAnswer() throws {
        let replay = ChatTurnReplay(history: [], prompt: "first")
        replay.record(.textDelta(String(repeating: "é\\\"", count: 5000)))
        replay.add("latest", kind: "person")
        var result = ChatResult(runningID: 42, nextSeq: 1234, id: 9, ok: true)
        replay.attach(to: &result)
        XCTAssertEqual(result.rows?.last?.text, "latest")
        XCTAssertLessThanOrEqual(try XCTUnwrap(result.rows?.count), ChatWireService.historyRows)
        XCTAssertLessThan(try ControlMessageCodec.encode(.chatResult(result)).count, ChatDeltaChunking.controlCap)
    }

    func testOwnerReplyMatchesOnlyOurClientMessage() throws {
        func turn(_ client: String, _ text: String) -> [String: Any] {
            ["status": "completed", "items": [
                ["type": "userMessage", "clientId": client],
                ["type": "agentMessage", "phase": "commentary", "text": "progress"],
                ["type": "agentMessage", "phase": "final_answer", "text": text]
            ]]
        }
        let page = try CodexJSON.data(["data": [turn("another", "other"), turn("mine", "reply")]])
        XCTAssertNil(try CodexAppServerClient.ownerTurn(page, clientID: "missing"))
        XCTAssertEqual(try CodexAppServerClient.ownerTurn(page, clientID: "mine")?.text, "reply")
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
        XCTAssertEqual(cmd?.text, "Shell command (exit 9)")
        XCTAssertNil(CodexAppServerClient.workSummary(["type": "reasoning"]))
    }

    func testLiveModelSelection() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["NOW_SETTINGS_FIXTURE"], let root = env["NOW_SETTINGS_ROOT"]
        else { throw XCTSkip("Requires a disposable model selection fixture") }
        let reader = CodexAppServerClient()
        defer { Task { await reader.stopServer() } }
        let target = try await reader.lookup(id)
        guard target.cwd == root else { return XCTFail("Wrong fixture") }
        let available = try await reader.models()
        let model = try XCTUnwrap(available.first { $0.efforts.count > 1 })
        let effort = try XCTUnwrap(model.efforts.first { $0 != model.defaultEffort })
        let client = try await reader.workspaceClient(target)
        let stream = try await client.continueThread(target, prompt: "Reply only SETTINGS_OK. No tools.",
                                                      model: model.modelID, effort: effort)
        var reply = ""
        for try await event in stream {
            if case .textDelta(let text) = event { reply += text }
        }
        await client.stopServer()
        XCTAssertEqual(reply, "SETTINGS_OK")
        let actual = try await reader.settings(target)
        XCTAssertEqual(actual?.model, model.modelID)
        XCTAssertEqual(actual?.effort, effort)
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
