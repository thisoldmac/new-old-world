import AppKit
import Foundation
import NOWAgentIntegration

/* The Chat page's model: provider configuration (the harness's whole
   settings surface — there is no preferences window, per this app's
   rule) and a working transcript that exercises the same harness the
   wire serves. What the guest sees comes through the same registry and
   the same loop; this page is where a person proves the harness works
   before a classic Mac ever asks. */

/// One transcript row as the page draws it.
struct ChatDisplayRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case person
        case model
        case tool(name: String, state: ChatActivityState,
                  providerReported: Bool)
        case note
    }
    let id: String
    var kind: Kind
    var text: String
}

/* The one place a drawn row and a saved row meet. Kept together so
   the two directions cannot disagree: a tool row that saved as a note
   would come back as a note, silently. */
extension StoredChatRow {
    init(displaying row: ChatDisplayRow) {
        switch row.kind {
        case .person:
            self.init(kind: .person, text: row.text)
        case .model:
            self.init(kind: .model, text: row.text)
        case .note:
            self.init(kind: .note, text: row.text)
        case .tool(let name, let state, _):
            let ok: Bool?
            switch state {
            case .completed: ok = true
            case .failed, .denied, .interrupted: ok = false
            case .pending, .running: ok = nil
            }
            self.init(kind: .tool, text: row.text,
                      toolName: name, toolOK: ok)
        }
    }
}

private func makeChatProviderRegistry(
    store: ChatCredentialStore, transport: ChatHTTPTransport,
    runtimeProviders: [ChatProvider]
) -> ChatProviderRegistry {
    let registry = ChatProviderRegistry()
    registry.register(
        AnthropicChatProvider(store: store, transport: transport))
    registry.register(
        OpenAICompatibleChatProvider.openAI(
            store: store, transport: transport))
    registry.register(
        OpenAICompatibleChatProvider.ollama(
            store: store, transport: transport))
    registry.register(
        OpenAICompatibleChatProvider.lmStudio(
            store: store, transport: transport))
    registry.register(
        OpenAICompatibleChatProvider.oMLX(
            store: store, transport: transport))
    runtimeProviders.forEach(registry.register)
    return registry
}

private func makePassiveChatProviderRegistry(
    store: ChatCredentialStore, transport: ChatHTTPTransport,
    runtimeProviders: [ChatProvider]
) -> (credentials: OperationChatCredentialStore,
      registry: ChatProviderRegistry) {
    let credentials = OperationChatCredentialStore(
        source: store, interaction: .forbid)
    return (credentials, makeChatProviderRegistry(
        store: credentials, transport: transport,
        runtimeProviders: runtimeProviders))
}

@MainActor
final class ChatModuleModel: ObservableObject {
    enum SidebarStatus: Equatable {
        case working
        case needsYou
        case done
        case error
    }

    enum CodexSignInState: Equatable {
        case idle
        case signingIn
        case failed(String)
    }

    private struct CredentialAccess: Equatable {
        var notice: String?
        var authorizationKeys: [ChatCredentialKey] = []
    }

    @Published private(set) var entries: [ChatProviderEntry] = []
    @Published private(set) var models: [ChatModel] = []
    @Published var selectedWireModelID: String {
        didSet {
            defaults.set(selectedWireModelID, forKey: Self.modelKey)
        }
    }
    /// The provider half of the two pickers. Changing it snaps the
    /// model picker to that provider's first model.
    @Published var selectedProviderID: String = "" {
        didSet {
            guard oldValue != selectedProviderID else { return }
            let scoped = models(of: selectedProviderID)
            if !scoped.contains(where: { $0.wireID == selectedWireModelID }),
                let first = scoped.first {
                selectedWireModelID = first.wireID
            }
        }
    }

    /// Providers that listed at least one model, in registry order.
    var providersWithModels: [ChatProviderEntry] {
        entries.filter { entry in
            models.contains { $0.providerID == entry.id }
        }
    }

    func models(of provider: String) -> [ChatModel] {
        models.filter { $0.providerID == provider }
    }
    @Published private(set) var transcript: [ChatDisplayRow] = []
    @Published private(set) var sessionState: ChatSessionState = .idle
    @Published private(set) var queuedPrompts: [ChatQueuedPrompt] = []
    var isStreaming: Bool {
        switch sessionState {
        case .starting, .streaming, .runningTool, .stopping: return true
        case .idle, .queued, .failed, .interrupted: return false
        }
    }
    @Published private(set) var hasAnthropicKey = false
    @Published private(set) var hasOpenAIKey = false
    @Published private(set) var codexAccount: CodexAccount?
    @Published private(set) var codexUsage: CodexUsageSnapshot?
    @Published private(set) var codexSignIn: CodexSignInState = .idle
    @Published private var credentialAccess = CredentialAccess()
    @Published private(set) var isAuthorizingCredentials = false

    var credentialNotice: String? { credentialAccess.notice }
    var canAuthorizeSavedCredentials: Bool {
        !credentialAccess.authorizationKeys.isEmpty
    }

    let harness: ChatHarness
    private let store: ChatCredentialStore
    private let transport: ChatHTTPTransport
    private let runtimeProviders: [ChatProvider]
    private let codexClient: CodexAppServerClient
    private let defaults: UserDefaults
    private let transientSessionRuntime: ChatSessionRuntime
    private var sessionRuntimes: [ChatID: ChatSessionRuntime] = [:]
    private let chatSessionRegistry: ChatSessionRuntimeRegistry?
    private let hostTurnDriver: any ChatHostTurnDriving
    private var runningChatID: ChatID?
    private var deltaPublishTask: Task<Void, Never>?
    private static let modelKey = "chat.selectedModel"

    /* Saved chats. The store is optional because a machine whose
       Application Support cannot be written is a machine where chat
       should still WORK — it degrades to the old in-memory behaviour
       with the reason on screen, rather than refusing to talk. */
    private let chatStore: ChatStore?
    /// The adapter's project-minting authority, carried into the wire
    /// service so a chat-created project also becomes a real
    /// ProjectStore project (the associate seam, wired 2026-08-19).
    private let toolchainPin: (ProjectID) -> String?
    private let projectCatalog: () -> [ProjectStatus]
    private let mintLinkedProject:
        (String, ProjectHome, String?) async
            -> Result<ProjectID, ProjectGround.Refusal>
    /// The guest's development-environment read, for the New Project
    /// sheet's MPW option — the same rows ProjectGround resolves a
    /// guest-mpw pin from.
    private let readDevelopmentEnvironment:
        () async -> AgentIntegrationGuestRowReportResult
    @Published private(set) var chats: [ChatSummary] = []
    @Published private(set) var chatProjects: [ChatProjectRecord] = []
    @Published private(set) var selectedChatID: ChatID?
    /// Why saving is not happening, when it is not.
    @Published private(set) var storageNotice: String?
    private var didBootstrapChats = false

    init(
        agentIntegration: AgentIntegrationHostAdapter,
        guestFiles: GuestFilesCommandService,
        agentActivity: AgentActivityModel?,
        mcpRecords: MCPRecordsRecorder? = nil,
        /* The connected Mac's screen, or nil for "nobody has measured
           it". Injected rather than looked up, because the thing that
           knows is the live Mirror and this model must not construct
           one — and because nil has to survive all the way into the
           prompt as `unknown`. */
        guestScreen: @escaping @Sendable () async -> ChatSystemPrompt.Screen?
            = { nil },
        store: ChatCredentialStore = KeychainChatCredentialStore(),
        transport: ChatHTTPTransport = URLSessionChatTransport(),
        defaults: UserDefaults = UserDefaults(
            suiteName: ProductIdentity.preferencesSuite) ?? .standard,
        /* Injected — the module hands over `try? ChatStore()`, the way
           the Projects module hands over its ProjectStore. Nil means
           saving is unavailable, and every test that builds this model
           incidentally gets that rather than writing into the real
           Application Support. */
        chatStore: ChatStore? = nil,
        chatSessionRegistry suppliedChatSessionRegistry:
            ChatSessionRuntimeRegistry? = nil,
        hostTurnDriver suppliedHostTurnDriver:
            (any ChatHostTurnDriving)? = nil
    ) {
        self.store = store
        self.transport = transport
        self.defaults = defaults
        self.chatStore = chatStore
        self.chatSessionRegistry = suppliedChatSessionRegistry
            ?? chatStore.map {
                ChatSessionRuntimeRegistry(store: $0, defaults: defaults)
            }
        self.transientSessionRuntime = ChatSessionRuntime(
            store: chatStore, defaults: defaults)
        self.toolchainPin = { agentIntegration.chatToolchainPin($0) }
        self.projectCatalog = { agentIntegration.chatProjectCatalog() }
        self.mintLinkedProject = { name, home, toolchain in
            await agentIntegration.mintChatLinkedProject(
                name: name, home: home, toolchain: toolchain)
        }
        self.readDevelopmentEnvironment = {
            await agentIntegration.developmentEnvironment()
        }
        selectedWireModelID = defaults.string(forKey: Self.modelKey) ?? ""

        let codexClient = CodexAppServerClient(projectsEnabled: true)
        self.codexClient = codexClient
        /* The lane store reads THIS model's defaults, not the process
           default suite. Two reasons, and the second is why it is a
           bug rather than tidiness: a suffixed run (NOW_PREFS_SUFFIX)
           must not read the desk's real lane, and a unit test that
           injects its own suite must not — since absent-grant came to
           mean granted — provision a real workspace under the
           developer's Application Support and copy the skill tree into
           it, which is what `swift test` was doing. */
        let laneStore = ChatWorkspaceLaneStore(defaults: defaults)
        let runtimeProviders: [ChatProvider] = [
            ClaudeCodeChatProvider(
                client: ClaudeCodeClient(lanes: laneStore)),
            CodexChatProvider(client: codexClient),
        ]
        self.runtimeProviders = runtimeProviders
        let registry = makeChatProviderRegistry(
            store: store, transport: transport,
            runtimeProviders: runtimeProviders)
        harness = ChatHarness(
            registry: registry,
            makeClient: { selector in
                HostAgentIntegrationClient(
                    adapter: agentIntegration, guestFiles: guestFiles
                ).addressing(selector)
            },
            audit: ChatAuditSink(
                adapter: agentIntegration, activity: agentActivity,
                records: mcpRecords),
            guestScreen: guestScreen,
            /* Same suite, same reason: a test injecting its own
               defaults must not compose prompts from the desk's real
               standing instructions. */
            instructions: { laneStore.instructions() })
        hostTurnDriver = suppliedHostTurnDriver
            ?? ChatHarnessTurnDriver(harness: harness)
        if chatStore == nil {
            try? transientSessionRuntime.restore(.mint())
        }
        /* NO Keychain read here, deliberately. This init runs on the
           main actor inside HostAppState — including in every test that
           builds one — and a Keychain item created by a differently-
           signed build can stall the read behind an authorization
           prompt. A blocked main actor is a blocked GuestListener, and
           that took down half the socket-timing suite (2026-08-02).
           refresh() reads everything off-main. */
    }

    // MARK: - Providers and models

    func refresh(preservingCredentialNotice preservedNotice: String? = nil) {
        let store = store
        let transport = transport
        let runtimeProviders = runtimeProviders
        let codexClient = codexClient
        /* Detached: Keychain reads and local-runtime probes must never
           run on the main actor (see init). */
        Task.detached { [weak self] in
            let passive = makePassiveChatProviderRegistry(
                store: store, transport: transport,
                runtimeProviders: runtimeProviders)
            let credentialReads = Dictionary(uniqueKeysWithValues:
                ChatCredentialKey.activeCases.map {
                    ($0, passive.credentials.read($0, interaction: .forbid))
                })
            var entries: [ChatProviderEntry] = []
            for provider in passive.registry.all() {
                entries.append(await provider.entry())
            }
            var models: [ChatModel] = []
            for provider in passive.registry.all() {
                if let served = try? await provider.listModels() {
                    models.append(contentsOf: served)
                }
            }
            let keychainNotice = ChatCredentialKey.activeCases.compactMap {
                credentialReads[$0]?.statusReason
            }.first
            let authorizationKeys = ChatCredentialKey.activeCases.filter {
                credentialReads[$0] == .authorizationRequired
            }
            let found = (
                entries: entries, models: models,
                hasAnthropicKey:
                    !(credentialReads[.anthropicAPIKey]?.string ?? "").isEmpty,
                hasOpenAIKey:
                    !(credentialReads[.openAIAPIKey]?.string ?? "").isEmpty,
                notice: preservedNotice ?? keychainNotice,
                authorizationKeys: authorizationKeys,
                codexAccount: try? await codexClient.account(),
                codexUsage: try? await codexClient.usage())
            await MainActor.run { [weak self] in
                guard let self else { return }
                let models = found.models
                self.hasAnthropicKey = found.hasAnthropicKey
                self.hasOpenAIKey = found.hasOpenAIKey
                self.codexAccount = found.codexAccount ?? nil
                self.codexUsage = found.codexUsage ?? nil
                self.credentialAccess = CredentialAccess(
                    notice: found.notice,
                    authorizationKeys: found.authorizationKeys)
                self.entries = found.entries
                self.models = models
                if self.selectedWireModelID.isEmpty
                    || !models.contains(where: {
                        $0.wireID == self.selectedWireModelID
                    }) {
                    self.selectedWireModelID = models.first?.wireID
                        ?? self.selectedWireModelID
                }
                // The provider picker follows the model's owner.
                if let owner = models.first(where: {
                    $0.wireID == self.selectedWireModelID
                })?.providerID {
                    self.selectedProviderID = owner
                } else if let first = models.first?.providerID {
                    self.selectedProviderID = first
                }
            }
        }
    }

    /// What the wire's chat.models catalog is built from — asked fresh
    /// so a guest never reads a stale page's cache.
    func servableModels() async -> [ChatModel] {
        let store = store
        let transport = transport
        let runtimeProviders = runtimeProviders
        return await Task.detached {
            let passive = makePassiveChatProviderRegistry(
                store: store, transport: transport,
                runtimeProviders: runtimeProviders)
            var models: [ChatModel] = []
            for provider in passive.registry.all() {
                if let served = try? await provider.listModels() {
                    models.append(contentsOf: served)
                }
            }
            return models
        }.value
    }

    /// The chat.* family's server, sharing this page's harness so what
    /// a guest reaches is exactly what the test pane proved. The
    /// service pages and mints refs; this page only answers what the
    /// registry knows, when asked.
    /// A slash command at this screen: answered as a note, never as a
    /// turn, and never added to the conversation the model is re-sent.
    func runSlash(_ command: ChatSlashCommand) {
        var noteText: String?
        switch command {
        case .list:
            let skills = skillLibrary.skills
            guard !skills.isEmpty else {
                appendSessionNote("No skills are installed.")
                return
            }
            var lines = ["Available skills:"]
            for skill in skills {
                lines.append("\(skill.command) — \(skill.description)")
            }
            let loadedSkills = selectedSessionRuntime.projection.loadedSkills
            if !loadedSkills.isEmpty {
                lines.append("Loaded now: "
                    + loadedSkills.map { "/" + $0 }.joined(separator: " "))
            }
            noteText = lines.joined(separator: "\n")
        case .unknown(let name):
            noteText = "No skill called /\(name). Type /skills for the list."
        case .load(let name, let rest):
            try? selectedSessionRuntime.loadSkill(name)
            noteText = "Loaded /\(name). Applies from the next message."
            if let noteText { appendSessionNote(noteText) }
            if !rest.isEmpty {
                send(rest)
            }
            return
        }
        if let noteText { appendSessionNote(noteText) }
    }

    private func appendSessionNote(_ text: String) {
        let runtime = selectedSessionRuntime
        guard runtime.sessionID != nil else {
            transcript.append(ChatDisplayRow(
                id: "transient-note", kind: .note, text: text))
            return
        }
        do {
            try runtime.addNote(text)
            syncFromRuntime()
        } catch { note(error) }
    }

    private(set) lazy var wireService: ChatWireService = {
        let service = ChatWireService(
            harness: harness,
            providers: { [weak self] in
                await self?.wireProviders() ?? []
            },
            models: { [weak self] providerID in
                await self?.wireModels(provider: providerID)
            },
            /* THE SAME store this page reads. One store, both faces: a chat
               typed at the classic machine appears in this sidebar, and one
               typed here is listed over the wire — the widening decided
               2026-08-18, and the reason a roster row carries its origin. */
            store: chatStore,
            runtimeRegistry: chatSessionRegistry,
            permissions: ProductIdentity.defaults,
            reader: CodexAppServerClient(projectsEnabled: true),
            toolchainPin: toolchainPin, projectCatalog: projectCatalog, mintLinkedProject: mintLinkedProject)
        service.requestAccess = CodexHandoffView.request
        return service
    }()

    /// Every provider, whatever its state — the cloud.report rule: one
    /// that cannot serve is still a row saying WHY. Labels leave
    /// converted and bounded (<= 31 bytes, the cloud rule).
    func wireProviders() async -> [ChatCatalogProvider] {
        /* The reach travels beside the state, because the guest's mode
           popup is a promise: offering Build for a text-only relay says
           the turn may change the machine when nothing can (metal,
           2026-08-19). Asked of the provider itself rather than
           inferred from its detail sentence — prose is not an API. */
        return await providerReports().map { report in
            ChatCatalogProvider(
                provider: report.entry.id,
                label: ChatWireText.label(report.entry.label),
                state: report.entry.state,
                detail: CloudText.displayable(report.entry.detail),
                tools: ChatModuleModel.wireReach(report.reach))
        }
    }

    /// The contract's spelling of a reach.
    static func wireReach(_ reach: ChatToolReach) -> String {
        switch reach {
        case .harness: return "full"
        case .workspace: return "workspace"
        case .none: return "none"
        }
    }

    /// The named provider's FULL list, fetched when somebody selects
    /// it — never sooner. nil (unknown provider, or one that cannot
    /// list right now) reads as an empty page at the service, the
    /// contract's honest "nothing to list".
    private func wireModels(provider id: String) async -> [ChatModel]? {
        let store = store
        let transport = transport
        let runtimeProviders = runtimeProviders
        return await Task.detached {
            let passive = makePassiveChatProviderRegistry(
                store: store, transport: transport,
                runtimeProviders: runtimeProviders)
            guard let provider = passive.registry.provider(for: id)
            else { return nil }
            return try? await provider.listModels()
        }.value
    }

    func providerEntries() async -> [ChatProviderEntry] {
        await providerReports().map(\.entry)
    }

    /// Each provider's report AND its reach, from the same walk.
    ///
    /// One walk rather than two: the reach is asked of the provider
    /// object, so a second pass would build a second registry and could
    /// answer for a differently-configured one — the workspace lane can
    /// be pointed somewhere else between two calls.
    func providerReports() async
        -> [(entry: ChatProviderEntry, reach: ChatToolReach)] {
        let store = store
        let transport = transport
        let runtimeProviders = runtimeProviders
        return await Task.detached {
            let passive = makePassiveChatProviderRegistry(
                store: store, transport: transport,
                runtimeProviders: runtimeProviders)
            var reports: [(entry: ChatProviderEntry, reach: ChatToolReach)] = []
            for provider in passive.registry.all() {
                reports.append((await provider.entry(), provider.toolReach))
            }
            return reports
        }.value
    }

    // MARK: - Credentials

    func setAnthropicKey(_ key: String) {
        setKey(.anthropicAPIKey, key)
    }

    func setOpenAIKey(_ key: String) {
        setKey(.openAIAPIKey, key)
    }

    private func setKey(_ which: ChatCredentialKey, _ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        var notice: String?
        do {
            if trimmed.isEmpty {
                try store.delete(which)
            } else {
                try store.writeString(which, trimmed)
            }
        } catch {
            notice = ChatFault.from(error).reason
            credentialAccess.notice = notice
        }
        refresh(preservingCredentialNotice: notice)
    }

    func authorizeSavedCredentials() {
        let keys = credentialAccess.authorizationKeys
        guard !isAuthorizingCredentials, !keys.isEmpty else { return }
        isAuthorizingCredentials = true
        let store = store
        Task.detached { [weak self] in
            let results = keys.map {
                store.read($0, interaction: .allow)
            }
            let notice = results.compactMap(\.statusReason).first
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isAuthorizingCredentials = false
                self.credentialAccess.notice = notice
                self.refresh(preservingCredentialNotice: notice)
            }
        }
    }

    func removeLegacyAnthropicSignIn() {
        do {
            try store.delete(.anthropicOAuth)
            refresh()
        } catch {
            let reason = ChatFault.from(error).reason
            credentialAccess.notice = reason
            refresh(preservingCredentialNotice: reason)
        }
    }

    func beginCodexSignIn() {
        guard codexSignIn != .signingIn else { return }
        codexSignIn = .signingIn
        Task { [weak self] in
            guard let self else { return }
            do {
                let login = try await self.codexClient.beginLogin()
                guard NSWorkspace.shared.open(login.authorizationURL) else {
                    throw ChatFault.refuse(
                        code: "unreachable",
                        reason: "The ChatGPT sign-in page could not open")
                }
                try await self.codexClient.waitForLogin(login.loginID)
                self.codexSignIn = .idle
                self.refresh()
            } catch is CancellationError {
                self.codexSignIn = .idle
            } catch {
                self.codexSignIn = .failed(ChatFault.from(error).reason)
            }
        }
    }

    func signOutCodex() {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.codexClient.logout()
                self.codexSignIn = .idle
                self.refresh()
            } catch {
                self.codexSignIn = .failed(ChatFault.from(error).reason)
            }
        }
    }

    // MARK: - The test chat pane

    var skillLibrary: ChatSkillLibrary { harness.skills }

    private var selectedSessionRuntime: ChatSessionRuntime {
        guard let id = selectedChatID else { return transientSessionRuntime }
        return sessionRuntimes[id] ?? transientSessionRuntime
    }

    private func runtime(for id: ChatID) throws -> ChatSessionRuntime {
        if let runtime = sessionRuntimes[id] { return runtime }
        let runtime: ChatSessionRuntime
        if let chatSessionRegistry {
            runtime = try chatSessionRegistry.runtime(
                for: id, recoveringAfterRestart: true)
        } else {
            runtime = ChatSessionRuntime(store: chatStore, defaults: defaults)
            try runtime.restore(id, recoveringAfterRestart: true)
        }
        sessionRuntimes[id] = runtime
        return runtime
    }

    private func loadedRuntime(for id: ChatID) -> ChatSessionRuntime? {
        if transientSessionRuntime.sessionID == id {
            return transientSessionRuntime
        }
        return sessionRuntimes[id]
    }

    var draft: String {
        get { selectedSessionRuntime.draft }
        set {
            objectWillChange.send()
            selectedSessionRuntime.draft = newValue
        }
    }

    var sessionConversationID: String? {
        selectedSessionRuntime.sessionID?.rawValue
    }

    /// The harness presently permits one pane turn at a time, independent of
    /// which saved chat is selected. The composer uses this to say Queue (and
    /// keep Stop reachable) when that turn is continuing in the background.
    var hasRunningTurn: Bool { runningChatID != nil }

    func status(for id: ChatID) -> SidebarStatus? {
        if runningChatID == id { return .working }
        let projection: ChatSessionProjection
        if let runtime = sessionRuntimes[id] {
            projection = runtime.projection
        } else {
            return chats.first(where: { $0.id == id })?.turnCount ?? 0 > 0
                ? .done : nil
        }
        switch projection.state {
        case .starting, .streaming, .runningTool, .stopping, .queued:
            return .working
        case .interrupted:
            return .needsYou
        case .failed:
            return .error
        case .idle:
            return projection.settledRows.isEmpty ? nil : .done
        }
    }

    @discardableResult
    func queuePrompt(_ text: String) -> ChatPromptID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            var projectID: ChatProjectID?
            var projectLabel: String?
            if let chatStore, let selectedChatID,
               let summary = try? chatStore.summary(selectedChatID) {
                projectID = summary.projectID
                projectLabel = summary.projectID.flatMap {
                    try? chatStore.project($0).name
                }
            }
            let settings = selectedWireModelID.isEmpty ? nil
                : ChatQueuedSettings(
                    modelWireID: selectedWireModelID,
                    modelLabel: models.first(where: {
                        $0.wireID == selectedWireModelID
                    })?.displayName,
                    mode: .chat, projectID: projectID,
                    projectLabel: projectLabel,
                    skills: selectedSessionRuntime.projection.loadedSkills)
            let prompt = try selectedSessionRuntime.queue(
                trimmed, settings: settings)
            syncFromRuntime()
            return prompt.id
        } catch {
            note(error)
            return nil
        }
    }

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if runningChatID != nil {
            _ = queuePrompt(trimmed)
            return
        }
        /* The same slash vocabulary the wire serves, so a person who
           learned it at one screen has not learned a local dialect. */
        if let command = ChatSlashCommand.parse(
            trimmed, known: skillLibrary.names) {
            runSlash(command)
            return
        }
        guard !selectedWireModelID.isEmpty else {
            appendSessionNote("Pick a model first")
            return
        }
        startTurn(trimmed)
    }

    private func startTurn(_ prompt: String,
                           queuedTurnID: ChatTurnID? = nil,
                           queuedSettings: ChatQueuedSettings? = nil,
                           in explicitChatID: ChatID? = nil) {
        guard runningChatID == nil,
              let chatID = explicitChatID ?? selectedSessionRuntime.sessionID
        else {
            _ = queuePrompt(prompt)
            return
        }
        let runtime: ChatSessionRuntime
        if explicitChatID != nil {
            guard let found = loadedRuntime(for: chatID) else { return }
            runtime = found
        } else {
            runtime = selectedSessionRuntime
        }
        do {
            if queuedTurnID == nil {
                _ = try runtime.beginTurn(prompt: prompt)
            }
            publish(runtime: runtime, for: chatID)
        } catch {
            note(error)
            return
        }
        runningChatID = chatID
        let turns = runtime.projection.providerTurns
        let model = queuedSettings?.modelWireID ?? selectedWireModelID
        let mode = queuedSettings?.mode ?? .chat
        let skills = queuedSettings?.skills
            ?? runtime.projection.loadedSkills
        /* The chat's project rides into the prompt as ground, same as
           the wire's turns — see ChatSystemPrompt.projectFrame. */
        var project: ChatProjectContext?
        if let chatStore,
           let projectID = queuedSettings?.projectID
                ?? (try? chatStore.summary(chatID).projectID),
           let record = try? chatStore.project(projectID) {
            project = ChatProjectContext(
                name: record.name,
                home: record.intendedHome?.rawValue,
                toolchainPin: record.linkedProjectID.flatMap(toolchainPin))
        }
        let projectContext = project
        Task { [weak self] in
            guard let self else { return }
            let request = ChatHostTurnRequest(
                conversationID: chatID.rawValue,
                wireModelID: model, mode: mode, transcript: turns,
                loadedSkills: skills, project: projectContext)
            let started = await self.hostTurnDriver.run(request) {
                [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handle(event, for: chatID)
                }
            }
            if !started {
                try? runtime.finish(
                    ok: false, code: "busy",
                    message: "A turn is already running")
                if self.runningChatID == chatID { self.runningChatID = nil }
                self.publish(runtime: runtime, for: chatID)
            }
        }
    }

    func editQueuedPrompt(_ id: ChatPromptID, text: String) {
        do {
            try selectedSessionRuntime.editQueuedPrompt(id, text: text)
            syncFromRuntime()
        } catch { note(error) }
    }

    func cancelQueuedPrompt(_ id: ChatPromptID) {
        do {
            try selectedSessionRuntime.cancelQueuedPrompt(id)
            syncFromRuntime()
        } catch { note(error) }
    }

    func recallNewestQueuedPrompt() {
        guard draft.isEmpty, let prompt = queuedPrompts.last else { return }
        cancelQueuedPrompt(prompt.id)
        draft = prompt.text
    }

    /// "Answer that again." The last prompt is asked afresh with
    /// everything it produced removed from both halves — a retry that
    /// left the failed answer in context asked a different question
    /// than the one on screen.
    func retryLastPrompt() {
        guard !isStreaming,
              let prompt = try? selectedSessionRuntime.rewindToLastPrompt()
        else { return }
        syncFromRuntime()
        send(prompt)
    }

    /// "Let me put that differently." Everything after the edited
    /// prompt goes, including the answers a person is replacing.
    func resend(promptID: String, as text: String) {
        guard !isStreaming,
              (try? selectedSessionRuntime.rewind(
                toPromptID: promptID)) != nil
        else { return }
        syncFromRuntime()
        send(text)
    }

    func cancel() {
        Task { [weak self] in
            guard let self, let chatID = self.runningChatID,
                  let runtime = self.loadedRuntime(for: chatID)
            else { return }
            try? runtime.requestStop()
            self.publish(runtime: runtime, for: chatID)
            _ = await self.hostTurnDriver.cancel(
                conversation: chatID.rawValue)
        }
    }

    func newChat(in projectID: ChatProjectID? = nil) {
        persistCurrentChat()
        transcript = []
        guard let chatStore else { return }
        do {
            let created = try chatStore.createChat(in: projectID)
            let runtime = try runtime(for: created.id)
            selectedChatID = created.id
            syncFromRuntime(runtime)
            reloadChatCatalog()
        } catch {
            note(error)
        }
    }

    // MARK: - Saved chats

    /* The page's side of persistence. Two rules run through all of it:
       a transcript is read only when its chat is SELECTED, and the
       harness is untouched — the wire's conversation key stays what it
       was, because which chat a person is reading is a host-side idea
       the guest has never been told about. */

    /// Called when the page appears. Idempotent: the catalog is read
    /// every time (cheap, metadata only), the adoption happens once.
    func bootstrapChats() {
        guard let chatStore else { return }
        defer { reloadChatCatalog() }
        guard !didBootstrapChats else { return }
        didBootstrapChats = true
        do {
            /* Whatever is already on screen becomes chat #1 rather than
               being lost the first time this runs against an existing
               session. */
            let live = storedTranscript()
            let adopted = try chatStore.bootstrap(adopting: live)
            let runtime = try runtime(for: adopted.id)
            selectedChatID = adopted.id
            /* Nothing on screen: draw the chat we landed on. Something
               on screen: it IS that chat now, and re-reading would
               only replace it with what was just written. */
            syncFromRuntime(runtime)
        } catch {
            note(error)
        }
    }

    /// Switch chats: the outgoing one is written, the incoming one is
    /// read — the only place a transcript file is opened.
    func selectChat(_ id: ChatID) {
        guard chatStore != nil, id != selectedChatID else {
            return
        }
        persistCurrentChat()
        do {
            let runtime = try runtime(for: id)
            selectedChatID = id
            syncFromRuntime(runtime)
            storageNotice = nil
        } catch {
            note(error)
        }
        reloadChatCatalog()
    }

    func renameChat(_ id: ChatID, to title: String) {
        guard let chatStore else { return }
        do {
            try chatStore.rename(id, to: title)
            reloadChatCatalog()
        } catch {
            note(error)
        }
    }

    func deleteChat(_ id: ChatID) {
        guard let chatStore, id != runningChatID
        else { return }
        do {
            try chatStore.delete(id)
            sessionRuntimes[id] = nil
            chatSessionRegistry?.remove(id)
            reloadChatCatalog()
            guard id == selectedChatID else { return }
            selectedChatID = nil
            transcript = []
            sessionState = .idle
            queuedPrompts = []
            if let next = chats.first {
                selectChat(next.id)
            } else {
                newChat()
            }
        } catch {
            note(error)
        }
    }

    func fileChat(_ id: ChatID, under projectID: ChatProjectID?) {
        guard let chatStore else { return }
        do {
            try chatStore.move(id, to: projectID)
            reloadChatCatalog()
        } catch {
            note(error)
        }
    }

    @discardableResult
    func newChatProject(name: String) -> ChatProjectRecord? {
        guard let chatStore else { return nil }
        do {
            let created = try chatStore.createProject(name: name)
            reloadChatCatalog()
            return created
        } catch {
            note(error)
            return nil
        }
    }

    /// What the guest's development-environment read says about MPW —
    /// whether a guest-mpw pin could honestly be written right now.
    /// The New Project sheet's MPW option enables on this.
    func guestToolchainQualified() async -> Bool {
        ProjectGround.qualifiedToolchain(
            in: await readDevelopmentEnvironment()) != nil
    }

    /// The sidebar's New Project: the SAME create the wire serves
    /// (`ChatWireService.serveProject "create"`) — a chat folder plus a
    /// real ProjectStore starter through the mint/associate seam, with
    /// the person's explicit toolchain choice. A mint refusal still
    /// files the folder, with the refusal's own story on the notice —
    /// the folder is not worthless without a store project.
    func createChatProject(name: String, toolchain: String) async {
        guard let chatStore else { return }
        let record: ChatProjectRecord
        do {
            record = try chatStore.createProject(
                name: name, intendedHome: .host)
        } catch {
            note(error)
            return
        }
        reloadChatCatalog()
        switch await mintLinkedProject(name, .host, toolchain) {
        case .success(let projectID):
            _ = try? chatStore.associate(record.id, with: projectID)
            reloadChatCatalog()
        case .failure(let refusal):
            storageNotice = "Filed as a chat folder. " + refusal.message
        }
    }

    func renameChatProject(_ id: ChatProjectID, to name: String) {
        guard let chatStore else { return }
        do {
            try chatStore.renameProject(id, to: name)
            reloadChatCatalog()
        } catch {
            note(error)
        }
    }

    /// Removes the folder; its chats stay, unfiled.
    func deleteChatProject(_ id: ChatProjectID) {
        guard let chatStore else { return }
        do {
            try chatStore.deleteProject(id)
            reloadChatCatalog()
        } catch {
            note(error)
        }
    }

    /// Associates a chat project with a Projects-module project — the
    /// build target and code half of the same piece of work.
    func associateChatProject(_ id: ChatProjectID, with linked: ProjectID?) {
        guard let chatStore else { return }
        do {
            try chatStore.associate(id, with: linked)
            reloadChatCatalog()
        } catch {
            note(error)
        }
    }

    /// Writes the open chat, and names an untitled one after its first
    /// prompt. Called when a turn ends and when the selection moves;
    /// cheap enough to call more often than that.
    func persistCurrentChat() {
        guard let chatStore, let id = selectedChatID else { return }
        let runtime = selectedSessionRuntime
        let stored = storedTranscript()
        guard !stored.isEmpty else { return }
        do {
            if runningChatID == id
                || runtime.projection.storedTranscript == stored {
                try runtime.persistBoundary()
            } else {
                try runtime.replace(with: stored)
            }
            if let summary = try? chatStore.summary(id),
                summary.title == ChatStore.untitled {
                try chatStore.rename(id, to: ChatStore.title(for: stored))
            }
            reloadChatCatalog()
            storageNotice = nil
        } catch {
            note(error)
        }
    }

    private func persistChat(_ id: ChatID, runtime: ChatSessionRuntime) {
        guard let chatStore else { return }
        do {
            try runtime.persistBoundary()
            let stored = runtime.projection.storedTranscript
            if !stored.isEmpty,
               let summary = try? chatStore.summary(id),
               summary.title == ChatStore.untitled {
                try chatStore.rename(id, to: ChatStore.title(for: stored))
            }
            reloadChatCatalog()
            storageNotice = nil
        } catch {
            note(error)
        }
    }

    private func startNextQueuedPrompt(preferred id: ChatID) {
        var candidates = [id]
        if let selectedChatID, selectedChatID != id {
            candidates.append(selectedChatID)
        }
        candidates.append(contentsOf: sessionRuntimes.keys.filter {
            !candidates.contains($0)
        })
        for candidate in candidates {
            guard let runtime = loadedRuntime(for: candidate),
                  let next = try? runtime.takeNextQueuedPrompt()
            else { continue }
            publish(runtime: runtime, for: candidate)
            startTurn(next.text, queuedTurnID: next.turnID,
                      queuedSettings: next.settings, in: candidate)
            return
        }
    }

    private func reloadChatCatalog() {
        guard let chatStore else { return }
        chats = (try? chatStore.list()) ?? chats
        chatProjects = (try? chatStore.listProjects()) ?? chatProjects
    }

    private func note(_ error: Error) {
        storageNotice = (error as? LocalizedError)?.errorDescription
            ?? "\(error)"
    }

    /// The live pane in the store's vocabulary.
    private func storedTranscript() -> StoredChatTranscript {
        StoredChatTranscript(
            rows: transcript.map(StoredChatRow.init(displaying:)),
            turns: selectedSessionRuntime.projection.providerTurns)
    }

    private func syncFromRuntime(
        _ runtime: ChatSessionRuntime? = nil
    ) {
        let projection = (runtime ?? selectedSessionRuntime).projection
        var rows = projection.settledRows.map { row in
            let kind: ChatDisplayRow.Kind
            switch row.kind {
            case .person: kind = .person
            case .model: kind = .model
            case .note: kind = .note
            case .tool(let name):
                kind = .tool(
                    name: name, state: row.activityState ?? .pending,
                    providerReported: row.providerReported)
            }
            return ChatDisplayRow(id: row.id, kind: kind, text: row.text)
        }
        if let live = projection.liveTail, !live.isEmpty {
            rows.append(ChatDisplayRow(
                id: projection.liveTailID ?? "live-tail",
                kind: .model, text: live))
        }
        transcript = rows
        sessionState = projection.state
        queuedPrompts = projection.queuedPrompts
    }

    private func publish(runtime: ChatSessionRuntime, for id: ChatID) {
        guard selectedChatID == id else {
            objectWillChange.send()
            return
        }
        syncFromRuntime(runtime)
    }

    private func handle(_ event: ChatHarnessEvent, for chatID: ChatID) {
        guard let runtime = loadedRuntime(for: chatID) else { return }
        if case .delta = event {
            // Providers may deliver hundreds of fragments a second. The
            // reducer receives every one immediately; observation is coalesced
            // to one frame so markdown/layout work cannot throttle the stream.
        } else {
            deltaPublishTask?.cancel()
            deltaPublishTask = nil
            publish(runtime: runtime, for: chatID)
        }
        switch event {
        case .delta(let part):
            runtime.receiveDelta(part)
            scheduleDeltaPublish(for: chatID)
        case .activity(let line):
            /* A workspace provider's own tool, shown the same way a
               registry tool is — but with no ok/failed half, because
               this side did not run it and the provider does not report
               one. `ok: true` would be a claim; nil is the truth. */
            try? runtime.reportProviderActivity(line)
            publish(runtime: runtime, for: chatID)
        case .toolStarted(let callID, let name, let argumentsJSON):
            try? runtime.beginTool(
                callID: ChatCallID(callID), name: name,
                argumentsJSON: argumentsJSON)
            publish(runtime: runtime, for: chatID)
        case .toolFinished(let callID, let text, let imagePNG, let isError):
            try? runtime.finishTool(
                callID: ChatCallID(callID), text: text,
                imagePNG: imagePNG, isError: isError)
            publish(runtime: runtime, for: chatID)
        case .skillLoaded(let name):
            try? runtime.loadSkill(name)
            publish(runtime: runtime, for: chatID)
        case .finished(let outcome):
            try? runtime.finish(
                ok: outcome.ok, code: outcome.code, message: outcome.message)
            if runningChatID == chatID { runningChatID = nil }
            publish(runtime: runtime, for: chatID)
            persistChat(chatID, runtime: runtime)
            startNextQueuedPrompt(preferred: chatID)
        }
    }

    private func scheduleDeltaPublish(for chatID: ChatID) {
        guard deltaPublishTask == nil else { return }
        deltaPublishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            guard !Task.isCancelled, let self else { return }
            self.deltaPublishTask = nil
            guard let runtime = self.loadedRuntime(for: chatID) else { return }
            self.publish(runtime: runtime, for: chatID)
        }
    }
}
