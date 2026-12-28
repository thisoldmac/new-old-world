import Foundation

actor CodexAppServerClient {
    private struct PendingRequest {
        let method: String
        let continuation: CheckedContinuation<Data, Error>
        let timeout: Task<Void, Never>
    }

    private struct ActiveTurn {
        let token: UUID
        let threadID: String
        let continuation:
            AsyncThrowingStream<ChatStreamEvent, Error>.Continuation
        let temporaryDirectory: URL?
        var hasMessage = false
        var currentMessageID: String?
        var deliveredMessages = Set<String>()
        var questionMessages = Set<String>()
        var answeredQuestions = Set<String>()
        var asking: (key: String, source: CodexRequestID)?
        var session: ChatToolSession?
        var calls = Set<String>()
        var worker: Task<Void, Never>?
    }

    private let transport: CodexAppServerTransport
    private var nextID = 1
    private var initialized = false
    private var startup: Task<Void, Error>?
    private var incomingTask: Task<Void, Never>?
    private var pending: [Int: PendingRequest] = [:]
    private var loginWaiters: [String: CheckedContinuation<Void, Error>] = [:]
    private var turns: [String: ActiveTurn] = [:]
    private var turnByToken: [UUID: String] = [:]
    private var earlyTurnEvents: [String: [(String, [String: Any])]] = [:]

    private var startingThread: String?
    private var earlyRequests: [String] = []
    private var reviews: [CodexRequestID: (thread: String, turn: String, task: Task<Void, Never>)] = [:]

    private func enqueueReview(_ id: CodexRequestID, turnID: String, active: ActiveTurn,
                               operation: @escaping @Sendable (isolated CodexAppServerClient) async -> Void) {
        guard reviews[id] == nil else { return }
        let previous = active.worker
        let task = Task {
            defer { reviews[id] = nil }
            await previous?.value
            guard !Task.isCancelled, turns[turnID]?.token == active.token else { return }
            await operation(self)
        }
        reviews[id] = (active.threadID, turnID, task)
        turns[turnID]?.worker = task
    }

    private let desktop: Bool
    private var interruption: Task<Void, Error>?
    private let projectsEnabled: Bool
    let mode: CodexMode
    private let review: CodexReview?

    init(transport: CodexAppServerTransport = SystemCodexAppServerTransport(),
         projectsEnabled: Bool = false, mode: CodexMode = .ask, review: CodexReview? = nil, desktop: Bool = false) {
        self.desktop = desktop
        self.mode = mode
        self.review = review
        self.projectsEnabled = projectsEnabled
        self.transport = transport
    }

    func account() async throws -> CodexAccount? {
        try await ensureStarted()
        return try CodexJSON.account(await request(
            method: "account/read", params: ["refreshToken": false]))
    }

    func models() async throws -> [ChatModel] {
        try await ensureStarted()
        return try CodexJSON.models(await request(
            method: "model/list", params: ["limit": 100]))
    }

    func usage() async throws -> CodexUsageSnapshot {
        try await ensureStarted()
        async let limits = request(
            method: "account/rateLimits/read", params: [:])
        async let tokens = request(method: "account/usage/read", params: [:])
        return await CodexJSON.usage(
            rateLimits: try? limits, tokenUsage: try? tokens)
    }

    func beginLogin() async throws -> CodexLoginStart {
        try await ensureStarted()
        return try CodexJSON.login(await request(
            method: "account/login/start", params: ["type": "chatgpt"]))
    }

    func waitForLogin(_ loginID: String) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                loginWaiters[loginID] = continuation
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 300_000_000_000)
                    await self?.expireLogin(loginID)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.cancelLogin(loginID) }
        }
    }

    func logout() async throws {
        try await ensureStarted()
        _ = try await request(method: "account/logout", params: [:])
    }

    nonisolated func stream(_ completion: ChatCompletionRequest)
        -> AsyncThrowingStream<ChatStreamEvent, Error> {
        let token = UUID()
        return AsyncThrowingStream { continuation in
            Task {
                await self.beginTurn(
                    token: token, completion: completion,
                    continuation: continuation)
            }
            continuation.onTermination = { _ in
                Task { await self.cancelTurn(token: token) }
            }
        }
    }

    private func ensureStarted() async throws {
        if initialized { return }
        if let startup { return try await startup.value }
        let task = Task { [weak self] in
            guard let self else { return }
            let (lines, continuation) = AsyncStream<String>.makeStream()
            try self.transport.start(
                receive: { line in
                    continuation.yield(line)
                },
                terminated: {
                    continuation.finish()
                })
            let incomingTask = Task { [weak self] in
                for await line in lines {
                    await self?.receive(line)
                }
                await self?.terminated()
            }
            await self.setIncomingTask(incomingTask)
            _ = try await self.rawRequest(
                method: "initialize",
                params: [
                    "clientInfo": [
                        "name": "new-old-world",
                        "title": "New Old World",
                        "version": "1",
                    ],
                    "capabilities": self.projectsEnabled ? ["experimentalApi": true] : [:],
                ], timeout: 15)
            try await self.sendNotification(method: "initialized", params: [:])
            await self.markInitialized()
        }
        startup = task
        do { try await task.value }
        catch {
            startup = nil
            transport.stop()
            throw error
        }
    }

    private func markInitialized() { initialized = true }

    private func setIncomingTask(_ task: Task<Void, Never>) {
        incomingTask = task
    }

    func request(method: String, params: [String: Any]) async throws
        -> Data {
        try await ensureStarted()
        return try await rawRequest(method: method, params: params, timeout: 20)
    }

    // A slow activity probe should time out independently of other requests.
    func latestOwnerHistory(_ id: String) async throws -> Data {
        try await ensureStarted()
        return try await rawRequest(method: "thread/turns/list", params: [
            "threadId": id, "limit": 1, "sortDirection": "desc",
            "itemsView": "full", "deferImages": true
        ], timeout: 3, optionalRead: true)
    }

    // The independent reader may know only the persisted history. A
    // missing live status must never end a turn or fabricate a decision.
    func desktopWait(_ id: String) async -> String? {
        guard (try? await ensureStarted()) != nil,
              let data = try? await rawRequest(method: "thread/read",
            params: ["threadId": id, "includeTurns": false], timeout: 1, optionalRead: true),
              let thread = try? CodexJSON.object(data)["thread"] as? [String: Any],
              thread["id"] as? String == id,
              let status = thread["status"] as? [String: Any],
              status["type"] as? String == "active",
              let flags = status["activeFlags"] as? [String] else { return nil }
        if flags.contains("waitingOnApproval") { return "approval" }
        if flags.contains("waitingOnUserInput") { return "question" }
        return nil
    }

    private func rawRequest(
        method: String, params: [String: Any], timeout: TimeInterval,
        optionalRead: Bool = false
    ) async throws -> Data {
        let id = nextID
        nextID += 1
        let message = try CodexJSON.data([
            "id": id, "method": method, "params": params,
        ])
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds:
                        UInt64(timeout * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    if optionalRead { await self?.cancelRequest(id) }
                    else { await self?.requestTimedOut(id) }
                }
                pending[id] = PendingRequest(method: method,
                    continuation: continuation, timeout: timeoutTask)
                do { try transport.send(message) }
                catch {
                    pending.removeValue(forKey: id)?.timeout.cancel()
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { [weak self] in await self?.cancelRequest(id) }
        }
    }

    private func sendNotification(method: String, params: [String: Any]) throws {
        try transport.send(CodexJSON.data([
            "method": method, "params": params,
        ]))
    }

    private func receive(_ line: String) {
        guard line.utf8.count <= CodexRPC.maxRecordBytes,
            let data = line.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else { return }
        if let id = object["id"] as? Int,
            object["method"] == nil,
            let waiter = pending.removeValue(forKey: id) {
            waiter.timeout.cancel()
            if let error = object["error"] as? [String: Any] {
                let code = error["code"] as? Int ?? -1
                if waiter.method == "thread/resume", code == -32600,
                   let message = error["message"] as? String,
                   message.hasSuffix("already has an active writer") {
                    waiter.continuation.resume(throwing: CodexWriterBusy())
                    return
                }
                waiter.continuation.resume(throwing: CodexDiagnostics.rpc(waiter.method, code: code))
            } else {
                let result = object["result"] ?? [String: Any]()
                do { waiter.continuation.resume(returning:
                    try CodexJSON.data(result)) }
                catch { waiter.continuation.resume(throwing: error) }
            }
            return
        }
        guard let method = object["method"] as? String else { return }
        let params = object["params"] as? [String: Any] ?? [:]
        if let id = CodexRequestID(object["id"]) {
            if let thread = params["threadId"] as? String, startingThread == thread,
               let turn = params["turnId"] as? String, turns[turn] == nil, earlyRequests.count < 32 {
                earlyRequests.append(line)
                return
            }
            if method == "item/tool/call", let turnID = params["turnId"] as? String,
               let thread = params["threadId"] as? String, let active = turns[turnID],
               active.threadID == thread, let session = active.session,
               let call = CodexDynamicTools.call(params) {
                guard turns[turnID]?.calls.insert(call.id).inserted == true else {
                    refuseServerRequest(id: id, method: method, params: params)
                    return
                }
                // A classic guest has a single foreground action slot. Keep
                // parallel model calls ordered without blocking the RPC reader.
                let previous = active.worker
                turns[turnID]?.worker = Task {
                    await previous?.value
                    guard turns[turnID]?.token == active.token, !Task.isCancelled else { return }
                    let result = await session.respond(to: call)
                    guard turns[turnID]?.token == active.token, !Task.isCancelled else { return }
                    do {
                        try transport.send(CodexJSON.data([
                            "id": id.value, "result": CodexDynamicTools.response(result)]))
                    } catch { failTurn(turnID, reason: "Could not send tool result") }
                }
                return
            }
            if method == "item/tool/requestUserInput", let review,
               let turnID = params["turnId"] as? String, let active = turns[turnID],
               params["threadId"] as? String == active.threadID,
               let fields = params["questions"] as? [[String: Any]], !fields.isEmpty {
                let questions = fields.compactMap(CodexQuestion.init)
                guard questions.count == fields.count,
                      Set(questions.map(\.id)).count == fields.count else {
                    refuseServerRequest(id: id, method: method, params: params)
                    return
                }
                enqueueReview(id, turnID: turnID, active: active) { client in
                    var answers = [String: [String: [String]]]()
                    for (index, question) in questions.enumerated() {
                        guard !Task.isCancelled else { return }
                        let response = await review.ask(question, source: id, index: index + 1, count: questions.count)
                        answers[question.id] = ["answers": response.map { [$0] } ?? []]
                    }
                    guard !Task.isCancelled else { return }
                    do { try client.transport.send(CodexJSON.data(["id": id.value, "result": ["answers": answers]])) }
                    catch { client.failTurn(turnID, reason: "Could not send user input") }
                }
                return
            }
            if mode == .ask, let review,
               let turnID = params["turnId"] as? String,
               let threadID = params["threadId"] as? String,
               let active = turns[turnID], active.threadID == threadID,
               let decision = CodexDecision(method: method, params: params) {
                enqueueReview(id, turnID: turnID, active: active) { client in
                    let allowed = await review.ask(decision.detail, source: id)
                    guard !Task.isCancelled else { return }
                    do {
                        try client.transport.send(CodexJSON.data(["id": id.value, "result": decision.result(allowed)]))
                    } catch { client.failTurn(turnID, reason: "Could not send approval") }
                }
                return
            }
            // Other Desktop subscribers own requests outside this turn.
            if desktop {
                guard let id = params["turnId"] as? String, let active = turns[id],
                      params["threadId"] as? String == active.threadID else { return }
            }
            refuseServerRequest(id: id, method: method, params: params)
        } else {
            handleNotification(method: method, params: params)
        }
    }

    private func refuseServerRequest(
        id: CodexRequestID, method: String, params: [String: Any]
    ) {
        try? transport.send(CodexJSON.data([
            "id": id.value,
            "error": [
                "code": -32601,
                "message": "Interactive and tool requests are disabled",
            ],
        ]))
        if let turnID = params["turnId"] as? String {
            failTurn(turnID, reason: "Codex requested disabled authority")
        }
    }

    private func handleNotification(method: String, params: [String: Any]) {
        if method == "serverRequest/resolved", let id = CodexRequestID(params["requestId"]),
           let current = reviews[id], params["threadId"] as? String == current.thread {
            current.task.cancel()
            Task { await review?.resolved(id) }
            return
        }
        if method == "account/login/completed" {
            let loginID = params["loginId"] as? String
            let success = params["success"] as? Bool == true
            guard let loginID,
                let waiter = loginWaiters.removeValue(forKey: loginID)
            else { return }
            if success { waiter.resume() }
            else { waiter.resume(throwing: ChatFault.refuse(
                code: "no-credentials", reason: "ChatGPT sign-in failed")) }
            return
        }
        let turn = params["turn"] as? [String: Any]
        guard let turnID = (params["turnId"] as? String)
            ?? (turn?["id"] as? String) else { return }
        if desktop {
            guard let thread = params["threadId"] as? String,
                  thread == (turns[turnID]?.threadID ?? startingThread) else { return }
        }
        guard turns[turnID] != nil else {
            if earlyTurnEvents[turnID, default: []].count < 100 {
                earlyTurnEvents[turnID, default: []].append((method, params))
            }
            return
        }
        deliver(method: method, params: params, turnID: turnID)
    }

    // Desktop sometimes sends a whole message without deltas. Defer a
    // structured prompt until the panel closes so it only appears once.
    private func deliverWholeMessage(_ text: String, id: String, turnID: String) {
        guard let active = turns[turnID],
              turns[turnID]?.deliveredMessages.insert(id).inserted == true else { return }
        if active.currentMessageID != id && active.hasMessage {
            active.continuation.yield(.textDelta("\n"))
        }
        turns[turnID]?.hasMessage = true
        active.continuation.yield(.textDelta(text))
    }

    private func desktopQuestions(_ item: [String: Any], turnID: String, active: ActiveTurn) {
        guard let review else { return }
        if item["type"] as? String == "userMessage" {
            // Desktop can answer while the guest is still editing.
            for part in item["content"] as? [[String: Any]] ?? [] {
                guard let text = part["text"] as? String,
                      let replies = CodexAsyncQuestion.Reply.parse(text) else { continue }
                for reply in replies {
                    turns[turnID]?.answeredQuestions.insert(reply.questionItemId)
                    if let asking = active.asking, asking.key == reply.questionItemId {
                        Task { await review.resolved(asking.source, questionID: asking.key) }
                    }
                }
            }
            return
        }
        let questions = CodexAsyncQuestion.questions(in: item)
        guard !questions.isEmpty, let id = item["id"] as? String,
              turns[turnID]?.questionMessages.insert(id).inserted == true else { return }
        let transcript = item["text"] as? String
        // Only the local review queue uses this ID. There is no RPC to resolve.
        let source = CodexRequestID.string(UUID().uuidString)
        enqueueReview(source, turnID: turnID, active: active) { client in
            var replies = [CodexAsyncQuestion.Reply]()
            for (index, question) in questions.enumerated() {
                let key = question.prompt.id
                guard !Task.isCancelled, client.turns[turnID]?.token == active.token else { return }
                if client.turns[turnID]?.answeredQuestions.contains(key) == true { continue }
                client.turns[turnID]?.asking = (key, source)
                let answer = await review.ask(question.prompt, source: source, index: index + 1, count: questions.count)
                client.turns[turnID]?.asking = nil
                if let answer {
                    replies.append(.init(questionItemId: key, question: question.title, answer: answer))
                }
            }
            guard !Task.isCancelled, let current = client.turns[turnID], current.token == active.token else { return }
            if let transcript, !transcript.isEmpty {
                client.deliverWholeMessage(transcript, id: id, turnID: turnID)
            }
            replies.removeAll { current.answeredQuestions.contains($0.questionItemId) }
            guard !replies.isEmpty else { return }
            do {
                try await client.steer(threadID: active.threadID, text: CodexAsyncQuestion.Reply.message(replies))
            } catch {
                client.turns[turnID]?.continuation.yield(.activity("Answer not confirmed. Check Desktop."))
            }
        }
    }

    private func deliver(
        method: String, params: [String: Any], turnID: String
    ) {
        guard let active = turns[turnID] else { return }
        switch method {
        case "item/agentMessage/delta":
            if let delta = params["delta"] as? String, !delta.isEmpty {
                if desktop, let id = params["itemId"] as? String ?? active.currentMessageID {
                    turns[turnID]?.deliveredMessages.insert(id)
                }
                active.continuation.yield(.textDelta(delta))
            }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any]
            if turn?["status"] as? String == "completed" {
                if let turn, let elapsed = ChatStep.elapsed(turn) {
                    active.continuation.yield(.workSummary(elapsed))
                }
                active.continuation.yield(.finished(.endTurn))
                active.continuation.finish()
                removeTurn(turnID)
            } else {
                failTurn(turnID, reason: turn.flatMap(CodexTurnFailure.message) ?? "Codex turn failed")
            }
        case "item/started", "item/completed":
            let item = params["item"] as? [String: Any]
            let type = item?["type"] as? String ?? ""
            if desktop, method == "item/completed", let item {
                desktopQuestions(item, turnID: turnID, active: active)
            }
            if method == "item/started", type == "reasoning" {
                active.continuation.yield(.activity("Thinking..."))
            }
            if desktop, type == "agentMessage", method == "item/completed",
               let id = item?["id"] as? String, let text = item?["text"] as? String,
               !text.isEmpty, turns[turnID]?.questionMessages.contains(id) != true {
                deliverWholeMessage(text, id: id, turnID: turnID)
            }
            var allowed = ["agentMessage", "reasoning", "userMessage"]
            if active.session != nil { allowed.append("dynamicToolCall") }
            if active.temporaryDirectory == nil {
                allowed += ["commandExecution", "fileChange", "contextCompaction",
                            "plan", "compacted", "imageView"]
                if method == "item/completed", let item,
                   let summary = Self.workSummary(item) {
                    active.continuation.yield(.workSummary(summary))
                }
                if method == "item/started" {
                    switch type {
                    case "agentMessage":
                        // Commentary and the final response arrive as separate
                        // messages, with no separator in the streamed deltas.
                        if active.hasMessage { active.continuation.yield(.textDelta("\n")) }
                        turns[turnID]?.currentMessageID = item?["id"] as? String
                        turns[turnID]?.hasMessage = true
                        active.continuation.yield(.activity("Writing a response"))
                    case "commandExecution":
                        active.continuation.yield(.activity(item.flatMap(Self.workSummary)?.activeLabel ?? "Running command"))
                    case "fileChange":
                        active.continuation.yield(.activity("Editing the workspace"))
                    case "contextCompaction":
                        active.continuation.yield(.activity("Summarizing the conversation"))
                    default: break
                    }
                }
            }
            if !desktop && !type.isEmpty && !allowed.contains(type) {
                failTurn(turnID, reason: "Codex attempted a disabled tool")
                Task { try? await interrupt(
                    threadID: active.threadID, turnID: turnID) }
            }
        default:
            break
        }
    }

    // Keep shell arguments, command output and absolute paths off the placard.
    static func workSummary(_ item: [String: Any]) -> ChatStep? {
        CodexStep.project(item)
    }

    func stopServer() async {
        if desktop { try? await interruptDesktop() }
        transport.stop()
    }

    func continueThread(_ target: CodexTarget, prompt: String, model: String? = nil, effort: String? = nil) async throws
        -> AsyncThrowingStream<ChatStreamEvent, Error> {
        let ready = try await prepareWorkspace(target, selectedModel: model, effort: effort)
        return try await runWorkspaceTurn(ready, prompt: prompt, effort: effort, tools: nil)
    }

    func runWorkspaceTurn(_ target: CodexTarget, prompt: String, effort: String?,
                          tools: ChatToolSession?) async throws -> AsyncThrowingStream<ChatStreamEvent, Error> {
        try Task.checkCancellation()
        var params: [String: Any] = [
            "threadId": target.id, "input": [["type": "text", "text": prompt]]
        ]
        // Desktop owns the settings of a live thread.
        if !desktop {
            params["cwd"] = target.cwd
            params["approvalPolicy"] = mode.policy
            params["approvalsReviewer"] = mode.reviewer
            params["sandboxPolicy"] = mode.turnSandbox
            params["effort"] = effort
        }
        startingThread = target.id
        defer {
            startingThread = nil
            let buffered = earlyRequests
            earlyRequests.removeAll()
            for line in buffered { receive(line) }
        }
        // Even if Stop races submission, collect the assigned ID before
        // interrupting. Cancelling the RPC waiter would orphan the turn.
        let data: Data
        if desktop {
            let submission = Task { try await self.request(method: "turn/start", params: params) }
            data = try await submission.value
        } else {
            data = try await request(method: "turn/start", params: params)
        }
        guard let turn = try CodexJSON.object(data)["turn"] as? [String: Any],
              let id = turn["id"] as? String, !id.isEmpty else {
            throw CodexDiagnostics.failure("Missing turn ID. Check Codex before retrying.")
        }
        let token = UUID()
        let (stream, sink) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        turns[id] = ActiveTurn(token: token, threadID: target.id,
                               continuation: sink, temporaryDirectory: nil, session: tools)
        turnByToken[token] = id
        sink.onTermination = { _ in Task { await self.cancelTurn(token: token) } }
        for (method, params) in earlyTurnEvents.removeValue(forKey: id) ?? [] {
            deliver(method: method, params: params, turnID: id)
        }
        if Task.isCancelled { cancelTurn(token: token) }
        return stream
    }

    private func beginTurn(
        token: UUID, completion: ChatCompletionRequest,
        continuation: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation
    ) async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-codex-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            guard try await account()?.isChatGPT == true else {
                throw ChatFault.refuse(
                    code: "no-credentials",
                    reason: "Sign in with ChatGPT in Providers")
            }
            var start: [String: Any] = [
                "model": completion.model,
                "cwd": directory.path,
                "ephemeral": true,
                "approvalPolicy": "never",
                "sandbox": "read-only",
                "baseInstructions": "You are a text-only chat assistant. "
                    + "Never use tools or inspect the local system.",
                "developerInstructions": completion.system,
                "config": [
                    "mcp_servers": [String: Any](),
                    "features": [
                        "shell_tool": false, "apps": false,
                        "browser_use": false, "hooks": false,
                        "multi_agent": false,
                    ],
                ],
            ]
            if let session = completion.toolSession {
                start["baseInstructions"] = "Use the supplied New Old World tools for the connected Macintosh."
                start["dynamicTools"] = try CodexDynamicTools.definitions(session)
                start["isolatedDynamicTools"] = true
                start["environments"] = [String]()
            }
            let threadData = try await request(method: "thread/start", params: start)
            let thread = try CodexJSON.object(threadData)["thread"]
                as? [String: Any]
            guard let threadID = thread?["id"] as? String else {
                throw ChatFault.refuse(
                    code: "provider-error", reason: "Codex returned no thread")
            }
            let turnData = try await request(method: "turn/start", params: [
                "threadId": threadID,
                "input": [["type": "text", "text": Self.prompt(completion)]],
                "approvalPolicy": "never",
                "sandboxPolicy": [
                    "type": "readOnly", "networkAccess": false,
                ],
            ])
            let turn = try CodexJSON.object(turnData)["turn"]
                as? [String: Any]
            guard let turnID = turn?["id"] as? String else {
                throw ChatFault.refuse(
                    code: "provider-error", reason: "Codex returned no turn")
            }
            turns[turnID] = ActiveTurn(
                token: token, threadID: threadID,
                continuation: continuation, temporaryDirectory: directory, session: completion.toolSession)
            turnByToken[token] = turnID
            let early = earlyTurnEvents.removeValue(forKey: turnID) ?? []
            early.forEach { deliver(method: $0.0, params: $0.1,
                                    turnID: turnID) }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            continuation.finish(throwing: error)
        }
    }

    private static func prompt(_ completion: ChatCompletionRequest) -> String {
        completion.turns.map { turn in
            let text = turn.content.compactMap { content -> String? in
                switch content {
                case .text(let text): return text
                case .toolResult(_, let text, _, _): return text
                case .toolCall: return nil
                }
            }.joined(separator: "\n")
            return "<\(turn.role.rawValue)>\n\(text)\n</\(turn.role.rawValue)>"
        }.joined(separator: "\n\n")
    }

    private func cancelTurn(token: UUID) {
        guard let turnID = turnByToken[token],
            let active = turns[turnID] else { return }
        active.continuation.finish(throwing: CancellationError())
        removeTurn(turnID)
        interruption = Task {
            try await interrupt(threadID: active.threadID, turnID: turnID)
        }
    }

    // Each workspace client owns one turn. Never fall back to turn/start
    // when a concurrent completion races the sender.
    func steer(threadID: String, text: String) async throws {
        guard turns.count == 1, let (id, active) = turns.first,
              active.threadID == threadID else { throw CodexTarget.unavailable }
        let data = try await request(method: "turn/steer", params: [
            "threadId": threadID, "expectedTurnId": id,
            "input": [["type": "text", "text": text]]
        ])
        guard try CodexJSON.object(data)["turnId"] as? String == id else { throw CodexTarget.unavailable }
    }

    func interruptDesktop() async throws {
        guard desktop else { throw CodexTarget.unavailable }
        if let token = turns.values.first?.token { cancelTurn(token: token) }
        // Stream termination and host cleanup can arrive in either order.
        // Both wait on the same interrupt before the socket is closed.
        try await interruption?.value
    }

    private func interrupt(threadID: String, turnID: String) async throws {
        _ = try await request(method: "turn/interrupt", params: [
            "threadId": threadID, "turnId": turnID,
        ])
    }

    private func failTurn(_ turnID: String, reason: String) {
        guard let active = turns[turnID] else { return }
        active.continuation.finish(throwing: ChatFault.refuse(
            code: "provider-error", reason: reason))
        removeTurn(turnID)
    }

    private func removeTurn(_ turnID: String) {
        guard let active = turns.removeValue(forKey: turnID) else { return }
        for (id, item) in reviews where item.turn == turnID {
            item.task.cancel()
            Task { await review?.resolved(id) }
        }
        active.worker?.cancel()
        turnByToken.removeValue(forKey: active.token)
        if let directory = active.temporaryDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func cancelLogin(_ loginID: String) {
        loginWaiters.removeValue(forKey: loginID)?.resume(
            throwing: CancellationError())
        Task { try? await request(
            method: "account/login/cancel", params: ["loginId": loginID]) }
    }

    private func expireLogin(_ loginID: String) {
        loginWaiters.removeValue(forKey: loginID)?.resume(
            throwing: ChatFault.refuse(
                code: "unreachable", reason: "ChatGPT sign-in timed out"))
    }

    private func cancelRequest(_ id: Int) {
        guard let waiter = pending.removeValue(forKey: id) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func requestTimedOut(_ id: Int) {
        guard let waiter = pending.removeValue(forKey: id) else { return }
        waiter.continuation.resume(throwing: CodexDiagnostics.rpc(waiter.method))
        transport.stop()
    }

    private func terminated() {
        initialized = false
        startup = nil
        incomingTask = nil
        let error = ChatFault.refuse(
            code: "unreachable", reason: "Codex app-server stopped")
        let waiters = pending.values
        pending.removeAll()
        waiters.forEach {
            $0.timeout.cancel()
            $0.continuation.resume(throwing: error)
        }
        loginWaiters.values.forEach { $0.resume(throwing: error) }
        loginWaiters.removeAll()
        Array(turns.keys).forEach { failTurn($0, reason: "Codex stopped") }
    }
}
