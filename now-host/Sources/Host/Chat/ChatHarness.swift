import Foundation
import NOWAgentIntegration

/* The agentic loop: stream a completion, run the tools the model asked
   for through the projection dispatch, feed the results back, repeat
   until the model is done talking or the turn ceiling stops it. One
   conversation runs at a time per key - the answer sink is one
   transcript, the exec-busy rule - and every tool call goes through
   HostProjectionDispatch with the chat face, so the person's log and
   the Agent page show the model's hands exactly as they show the
   MCP's. */

enum ChatHarnessEvent: Sendable {
    case delta(String)
    /// A workspace provider's own tool use, already converted to one
    /// readable line. It travels the same road `toolStarted` does and
    /// carries no ok/failed half, because this harness did not run it
    /// and will not pretend to know how it went.
    case activity(String)
    case toolStarted(callID: String, name: String, argumentsJSON: String)
    case toolFinished(callID: String, text: String, imagePNG: Data?,
                      isError: Bool)
    /// The model loaded a skill itself (`chat_load_skill`). The caller
    /// records it so later turns of the same conversation carry the
    /// body in their system prompt; THIS turn already read it as the
    /// tool's own result.
    case skillLoaded(name: String)
    case finished(ChatChatOutcome)
}

/// How a turn ended, plus the turns to append to the conversation the
/// caller keeps. `code` uses the contract's chat.result vocabulary.
struct ChatChatOutcome: Sendable {
    let ok: Bool
    let code: String?
    let message: String?
    let appended: [ChatTurn]
}

actor ChatHarness {
    private let registry: ChatProviderRegistry
    private let projections: HostProjectionRegistry
    private let makeClient: @Sendable (String?) -> AgentIntegrationClient
    private let audit: any HostProjectionAuditSink
    /// What the guest's screen is, asked fresh at each turn — because it
    /// can become known mid-session (the first scene) and a prompt built
    /// from a stale "unknown" would keep saying so. Answers nil until
    /// something has actually measured it; see `ChatSystemPrompt.Screen`.
    private let guestScreen: @Sendable () async -> ChatSystemPrompt.Screen?
    private let maxToolTurns: Int
    private let maxTokens: Int
    /// The skills on disk. Read once at construction: a tree that
    /// changed under a running app is a support question nobody wants,
    /// and the shipped one cannot change at all.
    let skills: ChatSkillLibrary
    private let instructions: @Sendable () -> String
    private var running: [String: Task<Void, Never>] = [:]

    init(
        registry: ChatProviderRegistry,
        projections: HostProjectionRegistry = .hostFaces,
        makeClient: @escaping @Sendable (String?) -> AgentIntegrationClient,
        audit: any HostProjectionAuditSink,
        guestScreen: @escaping @Sendable () async -> ChatSystemPrompt.Screen?
            = { nil },
        /* Real work is many rounds: finding an application means paging
           the whole apps inventory, then launching by exact name — and
           12 rounds cut exactly that off on metal (2026-08-02). Each
           round is bounded by the tools themselves; the ceiling is a
           runaway stop, not a budget. */
        maxToolTurns: Int = 40,
        maxTokens: Int = 4096,
        skills: ChatSkillLibrary = ChatSkillLibrary(),
        /* Read fresh each turn, like the lane: the person can edit
           their instructions in Settings mid-conversation. */
        instructions: @escaping @Sendable () -> String
            = { ChatWorkspaceLaneStore().instructions() }
    ) {
        self.skills = skills
        self.instructions = instructions
        self.registry = registry
        self.projections = projections
        self.makeClient = makeClient
        self.audit = audit
        self.guestScreen = guestScreen
        self.maxToolTurns = maxToolTurns
        self.maxTokens = maxTokens
    }

    /// Starts one turn. False means a turn is already streaming for
    /// this conversation — the caller's busy refusal, decided here so
    /// the check and the table cannot drift apart.
    @discardableResult
    func run(
        conversation: String,
        wireModelID: String,
        transcript: [ChatTurn],
        addressing selector: String?,
        origin: ChatSystemPrompt.Origin,
        mode: ChatMode = .build,
        loadedSkills: [String] = [],
        project: ChatProjectContext? = nil,
        questions: CodexReview? = nil,
        events: @escaping @Sendable (ChatHarnessEvent) -> Void
    ) -> Bool {
        guard running[conversation] == nil else { return false }
        let task = Task {
            await self.turn(
                wireModelID: wireModelID, transcript: transcript,
                selector: selector, origin: origin, mode: mode,
                loadedSkills: loadedSkills, project: project, questions: questions,
                events: events)
            self.finished(conversation)
        }
        running[conversation] = task
        return true
    }

    /// True if a turn was actually cancelled; false is "not-running".
    func cancel(conversation: String) -> Bool {
        guard let task = running.removeValue(forKey: conversation) else {
            return false
        }
        task.cancel()
        return true
    }

    func isRunning(conversation: String) -> Bool {
        running[conversation] != nil
    }

    private func finished(_ conversation: String) {
        running[conversation] = nil
    }

    /// One line per fact, in the person's log — the Logs page is where
    /// a turn that "failed silently" stops being silent (metal,
    /// 2026-08-02: a turn died with nothing anywhere a person looks).
    private nonisolated func log(
        _ level: HostLog.LogLevel, _ message: String
    ) {
        Task { @MainActor in
            HostLog.shared.write(level, "chat", message)
        }
    }

    private func turn(
        wireModelID: String,
        transcript: [ChatTurn],
        selector: String?,
        origin: ChatSystemPrompt.Origin,
        mode: ChatMode,
        loadedSkills: [String],
        project: ChatProjectContext?,
        questions: CodexReview?,
        events: @escaping @Sendable (ChatHarnessEvent) -> Void
    ) async {
        guard let (provider, modelID) = registry.resolve(wireID: wireModelID)
        else {
            log(.warn, "turn refused: no provider serves \(wireModelID)")
            events(.finished(ChatChatOutcome(
                ok: false, code: "unknown-model",
                message: "No provider serves \(wireModelID)", appended: [])))
            return
        }
        log(.info, "turn begins: \(wireModelID), "
            + "\(transcript.count) turn(s) of history")
        let client = makeClient(selector)
        /* Asked of the provider, not assumed of the model. A text-only
           runtime told nothing about its own hands spends the turn
           offering to go and look at a machine it cannot see. */
        let reach = provider.toolReach
        let system = ChatSystemPrompt.compose(
            health: await client.sessionHealth(), origin: origin,
            screen: await guestScreen(), reach: reach, mode: mode,
            skills: skills,
            loaded: loadedSkills.compactMap { skills[$0] },
            instructions: instructions(),
            project: project)
        /* Every row, every turn. They used to be filtered by a sniffer
           over the person's own words, so asking for "a thing that
           beeps" got a model with no project tools and an honest
           apology. The catalog is the surface; a keyword is not a
           capability check. */
        let session = reach.suppliesDescriptors ? toolSession(
            selector: selector, mode: mode, loadedSkills: loadedSkills,
            client: client, questions: questions, events: events) : nil

        var working = transcript
        var appended: [ChatTurn] = []

        for _ in 0..<maxToolTurns {
            var text = ""
            var finish: ChatFinish?
            do {
                let stream = provider.stream(ChatCompletionRequest(
                    model: modelID, system: system, turns: working,
                    tools: session?.descriptors ?? [], maxTokens: maxTokens,
                    workspaceSubdirectory: project.map {
                        Self.workspaceSubdirectory(for: $0.name)
                    }, toolSession: session))
                for try await event in stream {
                    switch event {
                    case .textDelta(let part):
                        text += part
                        events(.delta(part))
                    case .workSummary(let step): events(.activity(step.text))
                    case .activity(let line):
                        events(.activity(line))
                    case .finished(let f):
                        finish = f
                    }
                }
            } catch is CancellationError {
                log(.info, "turn cancelled")
                events(.finished(ChatChatOutcome(
                    ok: false, code: "cancelled", message: nil,
                    appended: appended)))
                return
            } catch {
                let (code, reason) = ChatFault.from(error)
                log(.warn, "turn failed: \(code) - \(reason)")
                events(.finished(ChatChatOutcome(
                    ok: false, code: code, message: reason,
                    appended: appended)))
                return
            }

            /* Cancelling the consumer ends an AsyncThrowingStream
               cleanly rather than by throwing — a cancelled turn must
               not dress up as a finished one. */
            if Task.isCancelled {
                events(.finished(ChatChatOutcome(
                    ok: false, code: "cancelled", message: nil,
                    appended: appended)))
                return
            }

            switch finish {
            case .toolUse(let calls) where !calls.isEmpty:
                var content: [ChatContent] = []
                if !text.isEmpty { content.append(.text(text)) }
                content.append(contentsOf: calls.map { .toolCall($0) })
                let assistant = ChatTurn(role: .assistant, content: content)
                working.append(assistant)
                appended.append(assistant)

                var results: [ChatContent] = []
                for call in calls {
                    if Task.isCancelled {
                        log(.info, "turn cancelled between tools")
                        events(.finished(ChatChatOutcome(
                            ok: false, code: "cancelled", message: nil,
                            appended: appended)))
                        return
                    }
                    guard let session else {
                        events(.finished(ChatChatOutcome(ok: false, code: "provider-error",
                            message: "Tools unavailable", appended: appended)))
                        return
                    }
                    let result = await session.respond(to: call)
                    results.append(result)
                }
                let toolTurn = ChatTurn(role: .tool, content: results)
                working.append(toolTurn)
                appended.append(toolTurn)
                continue

            case .truncated(let reason):
                events(.delta("\n[\(reason)]"))
                fallthrough
            default:
                // endTurn, toolUse with no calls, or a stream that
                // ended without a finish (treated as done).
                if !text.isEmpty {
                    let assistant = ChatTurn(
                        role: .assistant, content: [.text(text)])
                    appended.append(assistant)
                }
                log(.info, "turn done: \(text.count) chars of answer")
                events(.finished(ChatChatOutcome(
                    ok: true, code: nil, message: nil, appended: appended)))
                return
            }
        }

        log(.warn, "turn stopped at the tool ceiling (\(maxToolTurns))")
        events(.finished(ChatChatOutcome(
            ok: false, code: "turn-limit",
            message: "The model kept asking for tools past the ceiling",
            appended: appended)))
    }

    /// A project's workspace subfolder name: the project's own name,
    /// reduced to what every filesystem in this product tolerates.
    /// Deterministic, so the same project lands in the same folder
    /// every turn.
    static func workspaceSubdirectory(for projectName: String) -> String {
        let kept = projectName.unicodeScalars.map { scalar -> Character in
            let c = Character(scalar)
            return c.isLetter || c.isNumber || c == "-" || c == "_"
                || c == " " ? c : "-"
        }
        let trimmed = String(kept).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Project" : String(trimmed.prefix(64))
    }

    /* --- the one tool this harness serves itself ---------------------
       Skills used to reach a turn only when a person typed a slash
       command, and the first live Build turn answered a build request
       with "type /x and I will proceed" (2026-08-19). A skill is text;
       the model that wants it should fetch it. The body IS the tool
       result — loading is reading — and the caller records the load so
       later turns carry it in the system prompt too. */
    static let loadSkillToolName = "chat_load_skill"

    static func loadSkillDescriptor(
        names: [String]
    ) -> ChatToolDescriptor? {
        guard !names.isEmpty else { return nil }
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "name": [
                    "type": "string",
                    "enum": names,
                    "description": "The skill to load, by its listed name.",
                ],
            ],
            "required": ["name"],
            "additionalProperties": false,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: schema) else { return nil }
        return ChatToolDescriptor(
            name: loadSkillToolName,
            description: "Load one of the listed skills into this "
                + "conversation. The result is the skill's full text; it "
                + "applies immediately and stays loaded for later turns. "
                + "Load whatever skill fits the work yourself — never ask "
                + "the person to.",
            inputSchemaJSON: data)
    }

    private func loadSkill(_ call: ChatToolCall)
        -> (ChatContent, loaded: String?) {
        let object = (try? JSONSerialization.jsonObject(
            with: Data(call.argumentsJSON.utf8))) as? [String: Any]
        guard let name = object?["name"] as? String,
              let skill = skills[name] else {
            return (.toolResult(
                id: call.id,
                text: "No skill by that name. The listed names: "
                    + skills.names.joined(separator: ", "),
                imagePNG: nil, isError: true), nil)
        }
        return (.toolResult(
            id: call.id,
            text: """
                Skill "\(skill.name)" is now loaded, for this turn and \
                the rest of the conversation. Follow it for craft \
                decisions; where it disagrees with the machine and \
                consent rules in your instructions, those rules win.

                \(skill.body)
                """,
            imagePNG: nil, isError: false), skill.name)
    }

    func toolSession(
        selector: String?, mode: ChatMode, loadedSkills: [String] = [],
        client supplied: AgentIntegrationClient? = nil,
        transfer: ChatArtifactTransfer? = nil,
        questions: CodexReview? = nil,
        events: @escaping @Sendable (ChatHarnessEvent) -> Void
    ) -> ChatToolSession {
        let client = supplied ?? makeClient(selector)
        var tools = ChatToolRendering.descriptors(registry: projections, mode: mode)
        if let loader = Self.loadSkillDescriptor(
            names: skills.names.filter { !loadedSkills.contains($0) }) {
            tools.append(loader)
        }
        if questions != nil { tools.append(ChatQuestionTool.descriptor) }
        let dispatch = HostProjectionDispatch(face: .chat, registry: projections, audit: audit)
        return ChatToolSession(descriptors: tools, events: events) { [self] call in
            if let questions, call.name == ChatQuestionTool.descriptor.name {
                return await ChatQuestionTool.answer(call, with: questions)
            }
            if call.name == Self.loadSkillToolName {
                let (result, loaded) = await loadSkill(call)
                if let loaded { events(.skillLoaded(name: loaded)) }
                return result
            }
            var grant: HostWorkspaceGrant?
            if let transfer, call.name == GuestFilesUploadFileProjection.capability.rawValue {
                grant = await transfer.authorize(call)
                guard grant != nil else {
                    return .toolResult(id: call.id, text: "Transfer declined or outside the selected workspace.",
                                       imagePNG: nil, isError: true)
                }
            }
            return await invoke(call, dispatch: dispatch, selector: selector, through: client, grant: grant)
        }
    }

    private func invoke(
        _ call: ChatToolCall,
        dispatch: HostProjectionDispatch,
        selector: String?,
        through client: AgentIntegrationClient, grant: HostWorkspaceGrant?
    ) async -> ChatContent {
        // A model's JSON is a claim, not a fact: unparseable arguments
        // are a tool error the model reads, never a crash or a dispatch.
        let raw: Any?
        if call.argumentsJSON.isEmpty {
            raw = [String: Any]()
        } else if let object = try? JSONSerialization.jsonObject(
            with: Data(call.argumentsJSON.utf8)) {
            raw = object
        } else {
            return .toolResult(
                id: call.id,
                text: "The tool arguments were not valid JSON",
                imagePNG: nil, isError: true)
        }
        let outcome = await dispatch.invoke(
            call.name,
            arguments: .init(raw: raw, workspaceGrant: grant),
            guest: selector,
            through: client)
        return ChatToolRendering.toolResult(id: call.id, outcome: outcome)
    }
}

/// The chat face's audit destination: the person's log and the Agent
/// page, through the same one-call composition the local server uses —
/// so the model's tool use is readable exactly where the MCP's is.
struct ChatAuditSink: HostProjectionAuditSink {
    let adapter: AgentIntegrationHostAdapter
    let activity: AgentActivityModel?
    var records: MCPRecordsRecorder? = nil

    func record(_ event: HostProjectionAuditEvent) async {
        await MainActor.run {
            AgentIntegrationAuditLog.record(
                event,
                drivenGuest: adapter.activeReference()?.id,
                agent: MCPAgentIdentity(kind: .chat),
                records: records)
        }
    }
}
