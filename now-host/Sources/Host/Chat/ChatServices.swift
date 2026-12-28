import Foundation

/* The host's half of the chat.* family: what the harness is willing to
   say to a classic Mac. The conversation lives HERE, per connection —
   the guest sends one turn and never history — and every string that
   leaves is converted first (CloudText.displayable), because the
   modern machine is the only side that can spell both alphabets.

   The one bound worth stating twice: a chat.delta frame is sized by
   MEASURED encoded bytes against the 4 KB control cap, through the
   same codec that will put it on the wire. The cap has been stated in
   three places before in this project and cost a wire; this reading
   of it cannot drift from the sender because it IS the sender. */

extension GuestListener {
    enum ChatAsk {
        case models(ChatModels)
        case send(ChatSend)
        case cancel(ChatCancel)
        case reset(ChatReset)
        case chats(ChatChats)
        case open(ChatOpen)
        case history(ChatHistory)
        case projects(ChatProjects)
        case project(ChatProject)
        case skillList(ChatSkills)
        case queue(ChatQueue)
    }

    /// Like the cloud serves: answered for any connected guest, down
    /// the connection that asked. No service wired is the honest
    /// pre-family answer — silence, which the guest's own deadline
    /// turns into "that Mac offers no chat".
    func serveChat(_ ask: ChatAsk, on asker: Session) {
        guard let service = chatService else { return }
        let guest = guests.first { $0.key == asker.guestKey }
        service.serve(ask, on: asker, guestLabel: guest?.label ?? asker.guestName)
    }
}

/// Sizes chat.delta frames by measured encode. Pure, so the arithmetic
/// has a test that feeds it hostile text.
enum ChatDeltaChunking {
    static let controlCap = 4096

    /// Splits converted text into deltas whose ENCODED frames each fit
    /// the control cap, seq numbered from `firstSeq`.
    static func frames(id: Int, firstSeq: Int, text: String) -> [ChatDelta] {
        var frames: [ChatDelta] = []
        var seq = firstSeq
        var remaining = Substring(text)
        while !remaining.isEmpty {
            var piece = remaining
            while !fits(ChatDelta(id: id, seq: seq, text: String(piece))) {
                let half = piece.index(
                    piece.startIndex,
                    offsetBy: max(1, piece.count / 2))
                piece = piece[..<half]
            }
            frames.append(ChatDelta(id: id, seq: seq, text: String(piece)))
            seq += 1
            remaining = remaining[piece.endIndex...]
        }
        return frames
    }

    static func fits(_ delta: ChatDelta) -> Bool {
        guard let encoded = try? ControlMessageCodec.encode(.chatDelta(delta))
        else { return false }
        return encoded.count <= controlCap
    }
}

/// Owns the wire's conversations: one per connection, one turn
/// streaming at a time per connection, all of it through the same
/// harness the host page drives.
@MainActor
final class ChatWireService: ObservableObject {
    @Published private(set) var handoff: CodexLibrary?
    let reader: CodexAppServerClient
    private let permissions: UserDefaults?
    private static let desktopKey = "Chat.CodexLiveDesktop"
    @Published private(set) var liveDesktop: String?
    private var desktopMode: ChatDesktopMode {
        guard liveDesktop != nil else { return .queue }
        return desktopSession?.connected == true ? .live : .reconnect
    }

    @Published private(set) var desktopSession: CodexRelaySession?
    @Published private(set) var desktopStatus: String?
    @Published private(set) var checkingDesktop = false
    private var desktopAttempt = UUID()

    @Published private(set) var enrolled = CodexController.record() != nil
    @Published private(set) var needsPairing = false
    private var setupTask: Task<Void, Never>?

    // Opening the host sheet may check the pairing list, never sign a
    // controller challenge. A user can quit between enrollment and pairing.
    func inspectPairing(for key: GuestKey) async {
        guard approvedMachine == key.storageID, enrolled, !needsPairing,
              desktopSession == nil, liveDesktop == nil, !checkingDesktop else { return }
        let attempt = UUID()
        desktopAttempt = attempt
        checkingDesktop = true
        desktopStatus = "Checking paired computers…"
        defer { if desktopAttempt == attempt { checkingDesktop = false } }
        do {
            let api = try await ControllerAPI.authorized(reader)
            defer { api.network.invalidateAndCancel() }
            let paired = try await api.hasPairing()
            guard desktopAttempt == attempt else { return }
            needsPairing = !paired
            desktopStatus = nil
        } catch {
            if desktopAttempt == attempt {
                desktopStatus = Task.isCancelled ? nil : ((error as? CodexController.Fault) ?? .relay).rawValue
            }
        }
    }

    func setupDesktop(for key: GuestKey, code: String? = nil) {
        guard approvedMachine == key.storageID, !checkingDesktop, desktopSession == nil,
              enrolled == (code != nil) else { return }
        checkingDesktop = true
        desktopStatus = code == nil ? "Finish signing in with your browser." : "Checking pairing code…"
        let attempt = UUID()
        desktopAttempt = attempt
        setupTask = Task {
            defer {
                if attempt == desktopAttempt {
                    checkingDesktop = false
                    enrolled = CodexController.record() != nil
                    setupTask = nil
                }
            }
            do {
                let api = try await ControllerAPI.authorized(reader)
                defer { api.network.invalidateAndCancel() }
                try Task.checkCancellation()
                if let code { try await api.pair(code) }
                else { try await api.enroll() }
                guard attempt == desktopAttempt else { return }
                needsPairing = code == nil
                desktopStatus = code == nil ? nil : "Paired. Check Desktop to connect."
            } catch {
                if attempt == desktopAttempt {
                    desktopStatus = Task.isCancelled ? "Setup canceled." : ((error as? CodexController.Fault) ?? .relay).rawValue
                }
            }
        }
    }

    func cancelSetup() {
        setupTask?.cancel()
    }

    // Only application launch may initiate this without a host button press.
    // A failed attempt leaves the remembered destination for manual retry.
    func reconnectDesktopAtLaunch() async {
        guard enrolled, let machine = approvedMachine, GuestID(machine) != nil || (machine.hasPrefix("uuid:") && UUID(uuidString: String(machine.dropFirst(5))) != nil),
              let liveDesktop, !liveDesktop.isEmpty else { return }
        await connectDesktop()
    }

    func checkDesktop(for key: GuestKey) async {
        guard approvedMachine == key.storageID else { return }
        await connectDesktop()
    }

    private func connectDesktop() async {
        guard !checkingDesktop, desktopSession == nil else { return }
        let attempt = UUID()
        desktopAttempt = attempt
        checkingDesktop = true
        desktopStatus = nil
        defer { if desktopAttempt == attempt { checkingDesktop = false } }
        do {
            let connection = try await CodexRelayConnection.connect(reader: reader, expected: liveDesktop)
            let session = CodexRelaySession(connection) { [weak self] in
                Task { @MainActor in
                    guard let self, self.desktopAttempt == attempt, self.desktopSession != nil else { return }
                    self.desktopSession = nil
                    self.handoff?.desktopChanged(self.desktopMode)
                    self.desktopStatus = "Connection closed. Reconnect to Desktop."
                }
            }
            let client = CodexAppServerClient(transport: session.transport(), projectsEnabled: true)
            defer { Task { await client.stopServer() } }
            try await client.checkDesktop()
            guard desktopAttempt == attempt, session.connected else { session.close(); return }
            needsPairing = false
            desktopSession = session
            handoff?.desktopChanged(desktopMode)
        } catch {
            if desktopAttempt == attempt {
                desktopStatus = ((error as? CodexController.Fault) ?? .relay).rawValue
            }
        }
    }

    func setLiveDesktop(_ enabled: Bool, for key: GuestKey) {
        guard approvedMachine == key.storageID, !checkingDesktop else { return }
        if enabled {
            guard let session = desktopSession, session.connected else { return }
            liveDesktop = session.host
        } else {
            desktopAttempt = UUID()
            desktopSession = nil
            desktopStatus = nil
            liveDesktop = nil
        }
        permissions?.set(liveDesktop, forKey: Self.desktopKey)
        handoff?.desktopChanged(desktopMode)
    }

    private static let permissionKey = "Chat.CodexApprovedMachine"
    @Published private(set) var approvedMachine: String?
    @Published private(set) var pendingAccess: GuestKey?
    private var deniedAccess: Set<GuestKey> = []
    var requestAccess: (@MainActor (GuestKey, String, String?, @escaping (Bool) -> Void) -> Void)?
    private let openWorkspace: CodexWorkspace.Open
    private var opened: GuestKey? { handoff?.selection == nil ? nil : handoff?.key }
    // Only the front thread owns a wire stream. Suspended delivery never
    // suspends inference or redirects its output into another transcript.
    /// Execution belongs to the approved machine. Only delivery follows
    /// the current wire connection, and only after an explicit reopen.
    @MainActor private final class WorkspaceRoute {
        var target: CodexTarget
        let owner: String
        weak var session: Session?
        var restoreWhenCreated = false

        init(_ target: CodexTarget, key: GuestKey, session: Session) {
            self.target = target
            owner = key.storageID
            self.session = session
        }
    }

    private func subscriber(_ route: WorkspaceRoute) -> (GuestKey, Session)? {
        guard let session = route.session, let key = session.guestKey,
              handoff?.key == key, key.storageID == route.owner,
              handoff?.selection?.id == route.target.id,
              let job = jobs[route.target.id], job.route === route,
              active[key]?.requestID == job.request else { return nil }
        return (key, session)
    }

    private struct WorkspaceJob {
        let route: WorkspaceRoute
        var followUp: AgentFollowUp?
        var submitting = false
        let replay: ChatTurnReplay
        let review: CodexReview
        let request: Int
        let task: Task<Void, Never>
    }
    private var jobs: [String: WorkspaceJob] = [:]
    private var parked: [String: ActiveTurn] = [:]

    func allowLibrary(_ key: GuestKey) {
        guard !key.temporary, approvedMachine == nil || approvedMachine == key.storageID,
              handoff == nil || handoff?.key == key else { return }
        pendingAccess = nil
        approvedMachine = key.storageID
        permissions?.set(key.storageID, forKey: Self.permissionKey)
        attachLibrary(key)
    }

    private func attachLibrary(_ key: GuestKey) {
        if handoff == nil, approvedMachine == key.storageID {
            handoff = CodexLibrary(key: key)
        }
    }

    func requestLibrary(_ key: GuestKey, name: String) {
        guard !key.temporary, pendingAccess == nil, handoff == nil, approvedMachine != key.storageID,
              let requestAccess else { return }
        let previous = approvedMachine
        pendingAccess = key
        requestAccess(key, name, previous) { [weak self] allowed in
            guard let self, self.pendingAccess == key else { return }
            self.pendingAccess = nil
            guard allowed else { self.deniedAccess.insert(key); return }
            // The previous machine may have reattached while the sheet was open.
            guard self.approvedMachine == previous, self.handoff == nil else { return }
            if previous != nil { self.revoke() }
            self.deniedAccess.remove(key)
            self.allowLibrary(key)
        }
    }

    private func recovery(_ key: GuestKey) -> ChatRecovery {
        ChatRecovery(defaults: permissions, machine: key.storageID)
    }

    func restoreProfile(from source: String, to destination: String) {
        if approvedMachine == source || approvedMachine == destination { revoke(keepSelection: true) }
        guard let permissions else { return }
        ChatRecovery(defaults: permissions, machine: destination)
            .inheritDraftAnchors(from: ChatRecovery(defaults: permissions, machine: source))
        for (prefix, suffix) in [("Chat.navigator.", ""), ("Chat.navigator.", ".width"),
                                 ("Chat.navigator.", ".hidden"), ("Chat.expanded.", ""),
                                 ("Chat.resume.", ".now"), ("Chat.resume.", ".codex")] {
            let old = prefix + source + suffix
            if let value = permissions.object(forKey: old) {
                permissions.set(value, forKey: prefix + destination + suffix)
                permissions.removeObject(forKey: old)
            }
        }
    }

    func revoke(keepSelection: Bool = false) {
        if !keepSelection, let approvedMachine { ChatRecovery(defaults: permissions, machine: approvedMachine).select(nil) }
        pendingAccess = nil
        cancelSetup()
        setupTask = nil
        needsPairing = false
        desktopAttempt = UUID()
        checkingDesktop = false
        desktopStatus = nil
        desktopSession = nil
        liveDesktop = nil
        permissions?.removeObject(forKey: Self.desktopKey)
        approvedMachine = nil
        permissions?.removeObject(forKey: Self.permissionKey)
        handoff?.desktopChanged(.revoked)
        detachLibrary()
    }

    private func detachLibrary() {
        if let target = handoff?.selection, let job = jobs[target.id],
           let (key, session) = subscriber(job.route) {
            result(ChatResult(id: job.request, ok: false, code: "cancelled",
                              message: "Codex access revoked."),
                   key: key, on: session, clearActive: true)
        }
        _ = handoff?.select(nil)
        handoff = nil
        for job in jobs.values {
            job.review.stop()
            job.task.cancel()
        }
        jobs.removeAll()
        parked.removeAll()
    }

    private func parkLibrary(_ key: GuestKey) {
        guard let grant = handoff, grant.key == key else { return }
        if let target = grant.selection, let job = jobs[target.id],
           var turn = active.removeValue(forKey: key) {
            // The replay already includes the unsent coalesced tail.
            turn.pendingText = ""
            turn.flushScheduled = false
            parked[target.id] = turn
            job.route.restoreWhenCreated = target.isDraft
        }
        for job in jobs.values where job.route.owner == key.storageID {
            job.route.session = nil
            job.review.renewReferences()
        }
        _ = grant.select(nil)
        handoff = nil
    }

    private func continueCodex(_ request: ChatSend, key: GuestKey, on asker: Session) {
        guard let grant = handoff, grant.key == key, request.ref == grant.writableRef,
              let target = grant.selection, request.mode == "build" else {
            asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                code: "unknown-model", message: "Reopen the Codex thread in Chat")))
            return
        }
        guard jobs[target.id] == nil else {
            asker.send(.chatResult(ChatResult(notSubmitted: true, id: request.id, ok: false,
                code: "busy", message: "This thread is running")))
            return
        }
        let wireModel = request.modelRef.flatMap { refs[key]?[$0] }
        guard let mode = CodexMode(rawValue: request.codexMode ?? "Ask"),
              request.modelRef == nil || wireModel?.hasPrefix("codex/") == true else {
            asker.send(.chatResult(ChatResult(notSubmitted: true, id: request.id, ok: false,
                code: "unknown-model", message: "Choose a current Codex model and review mode.")))
            return
        }
        guard reserve(request, key: key, on: asker) else { return }
        receipts.mark(request.submission, on: key.storageID,
                      conversation: "codex/" + target.id, outcome: .unknown)
        let model = wireModel.map { String($0.dropFirst("codex/".count)) }
        active[key] = ActiveTurn(requestID: request.id)
        beat(key: key, on: asker, requestID: request.id)
        handle(.activity(!target.isDraft ? "Resuming Codex" : "Starting Codex"), key: key, on: asker)
        let replay = ChatTurnReplay(history: grant.recentRows, prompt: request.prompt)
        let route = WorkspaceRoute(target, key: key, session: asker)
        let review = CodexReview(request: request.id, parts: request.reviewParts == true, hasLibraryGrant: { [weak self] in
            self?.approvedMachine == route.owner && self?.jobs[route.target.id]?.route === route
        }) { [weak self] status in
            self?.subscriber(route)?.1.send(.chatStatus(status))
        }
        review.desktopID = liveDesktop
        review.desktopSession = desktopSession
        let task = Task { @MainActor [self] in
            var ok = false
            var notSubmitted = false
            defer {
                let id = route.target.id
                receipts.mark(request.submission, on: key.storageID,
                    conversation: "codex/" + id,
                    outcome: notSubmitted ? .refused : (ok && !Task.isCancelled ? .completed : .unknown))
                review.stop()
                if jobs[id]?.route === route {
                    if ok {
                        handoff?.remember(replay.rows, for: route.target)
                        handoff?.sidebar.failed.remove(id)
                    } else if !Task.isCancelled { handoff?.sidebar.failed.insert(id) }
                    jobs[id] = nil
                    parked[id] = nil
                }
            }
            var failure = "Turn stopped. Check Codex before retrying."
            do {
                let effort = request.effort.flatMap { $0.isEmpty ? nil : $0 }
                let transfer = ChatArtifactTransfer(directory: target.cwd, machine: key.machine.slug, review: review)
                let tools = await harness.toolSession(selector: key.machine.slug, mode: .build, transfer: transfer, questions: request.questions == true ? review : nil) { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self, let (key, asker) = self.subscriber(route) else { return }
                        self.handle(event, key: key, on: asker)
                    }
                }
                try Task.checkCancellation()
                let input = AgentTurnInput(prompt: request.prompt, model: model, effort: effort, tools: tools)
                let workspace = try await openWorkspace(reader, target, input, mode, review)
                defer { Task { await workspace.stop() } }
                guard jobs[target.id]?.route === route else { return }
                try Task.checkCancellation()
                if let id = workspace.createdThreadID, target.isDraft {
                    // A reconnect learns the real thread ID from Codex, not
                    // the temporary draft ID minted by the old directory.
                    guard id == target.id || jobs[id] == nil else { throw CodexTarget.unavailable }
                    let created = CodexTarget(id: id, cwd: target.cwd)
                    if grant.selection == target || route.restoreWhenCreated {
                        recovery(key).select(created)
                    }
                    grant.materialize(target, as: created, ref: request.ref, prompt: request.prompt)
                    if id != target.id {
                        jobs[id] = jobs.removeValue(forKey: target.id)
                        parked[id] = parked.removeValue(forKey: target.id)
                    }
                    route.target = created
                }
                jobs[route.target.id]?.followUp = workspace.followUp
                if let action = workspace.followUp?.action, let (_, session) = subscriber(route) {
                    session.send(.chatStatus(ChatStatus(followUp: action, id: request.id, text: "Working...")))
                }
                let stream = workspace.events
                for try await event in stream {
                    try Task.checkCancellation()
                    replay.record(event)
                    if case .finished = event { ok = true }
                    guard let (key, asker) = subscriber(route) else { continue }
                    switch event {
                    case .textDelta(let text): handle(.delta(text), key: key, on: asker)
                    case .activity(let line): handle(.activity(line), key: key, on: asker)
                    case .workSummary(let step):
                        flush(key: key, on: asker)
                        status(step.text, call: step.call, phase: step.failed ? .failed : .completed,
                               verb: "Workspace", outcome: step.text, action: step.action, key: key, on: asker)
                    case .finished: ok = true
                    }
                }
            } catch let refusal as CodexNotSubmitted {
                notSubmitted = true
                failure = refusal.reason
            } catch let ChatFault.refuse(_, reason) {
                ok = false
                failure = CloudText.displayable(reason)
            } catch { ok = false }
            guard jobs[route.target.id]?.route === route else { return }
            if parked[route.target.id] != nil {
                route.session?.send(.chatResult(ChatResult(id: request.id, ok: ok && !Task.isCancelled,
                    code: ok && !Task.isCancelled ? nil : "provider-error",
                    message: "Background turn ended")))
                return
            }
            guard let (key, asker) = subscriber(route) else { return }
            if !Task.isCancelled { flush(key: key, on: asker) }
            ok = ok && !Task.isCancelled
            result(ChatResult(notSubmitted: notSubmitted ? true : nil, id: request.id, ok: ok,
                code: ok ? nil : "provider-error",
                message: ok ? nil : failure),
                key: key, on: asker, clearActive: true)
        }
        jobs[target.id] = WorkspaceJob(route: route, replay: replay, review: review, request: request.id, task: task)
    }

    private func switchStream(from old: CodexTarget?, to target: CodexTarget?,
                              key: GuestKey, request: ChatOpen, on asker: Session) {
        if let old, let turn = active[key], jobs[old.id]?.request == turn.requestID {
            flush(key: key, on: asker)
            parked[old.id] = active.removeValue(forKey: key)
        }
        var answer = ChatResult(id: request.id, ok: true)
        if let target, let job = jobs[target.id], job.route.owner == key.storageID,
           let resumed = parked.removeValue(forKey: target.id) {
            job.route.session = asker
            active[key] = resumed
            active[key]?.heartbeatGeneration += 1
            answer.runningID = resumed.requestID
            answer.nextSeq = resumed.seq
            answer.followUp = job.followUp?.action
            job.replay.attach(to: &answer)
        }
        asker.send(.chatResult(answer))
        if let id = answer.runningID {
            beat(key: key, on: asker, requestID: id)
            if let target { jobs[target.id]?.review.present() }
        }
    }

    private let harness: ChatHarness
    /// Cached at construction from the harness, because reading it is
    /// an actor hop and a slash command is answered on the main actor.
    private let skills: ChatSkillLibrary
    /// Asked fresh per chat.models — a guest never reads a page cache.
    private let providers: () async -> [ChatCatalogProvider]
    /// The named provider's full list; the paging and the refs happen
    /// here, so the page never learns about frames.
    private let models: (String) async -> [ChatModel]?

    /// Where a guest's conversations live now. Optional because a store
    /// that cannot be opened must not take chat down with it: without
    /// one the family behaves exactly as it did before this slice —
    /// one conversation per connection, held in memory, gone on
    /// disconnect — and every session ask answers honestly unavailable.
    private let store: ChatStore?
    private let runtimeRegistry: ChatSessionRuntimeRegistry?
    /// Which saved chat each connection is currently on.
    private var currentChat: [GuestKey: ChatID] = [:]
    /// The in-memory fallback, and the working copy while a turn runs.
    private var conversations: [GuestKey: [ChatTurn]] = [:]
    /// Minted refs for chats and projects, per connection — the model
    /// ref rule: a title or a project name is a person's sentence and
    /// outgrows a classic buffer, so only opaque refs cross.
    /// Which skills this connection has loaded, in the order they were
    /// asked for. Per connection rather than per chat: a person loads a
    /// skill for the work they are doing now, and carrying it into a
    /// chat they reopen a week later would be a surprise.
    private var loadedSkills: [GuestKey: [String]] = [:]
    private var chatRefs: [GuestKey: [String: ChatID]] = [:]
    private enum ProjectDestination: Equatable {
        case folder(ChatProjectID)
        case code(ProjectID)
    }
    private let toolchainPin: (ProjectID) -> String?
    private let projectCatalog: () -> [ProjectStatus]
    private var projectRefs: [GuestKey: [String: ProjectDestination]] = [:]
    /// Mints the ProjectStore half of a created chat project — the
    /// once-dead `linkedProjectID`/`associate` seam, wired. Injected
    /// because the store project is the adapter's authority, not this
    /// service's; nil (tests, degraded hosts) files the chat folder
    /// alone, which is still worth having.
    private let mintLinkedProject: ((String, ProjectHome, String?) async
        -> Result<ProjectID, ProjectGround.Refusal>)?
    private struct ActiveTurn {
        let requestID: Int
        var seq: Int = 0
        var pendingText: String = ""
        var flushScheduled = false
        /// The last thing this turn was seen doing, repeated by the
        /// heartbeat. Empty until something happens.
        var lastActivity: String = ""
        /// When a frame for this turn last left. The heartbeat measures
        /// silence from here, so a talkative turn costs no extra frames.
        var heartbeatGeneration = 0
        var lastFrameAt: Date = .init()
        var nextCall = 0
        var callRefs: [String: String] = [:]
        var callLabels: [String: String] = [:]
    }
    /// Harness cancellation needs the original conversation identifier
    /// even after a replacement session has subscribed to the same chat.
    @MainActor private final class LocalRoute {
        let conversation: String
        var key: GuestKey
        weak var session: Session?

        init(_ key: GuestKey, _ session: Session) {
            conversation = key.text
            self.key = key
            self.session = session
        }
    }

    private struct LocalRun {
        let route: LocalRoute
        let chat: ChatID
        let submission: String?
        let review: CodexReview?
        let replay: ChatTurnReplay
        var parked: ActiveTurn?
    }
    private lazy var receipts = ChatReceipts(defaults: permissions)

    private func reserve(_ request: ChatSend, key: GuestKey, on asker: Session) -> Bool {
        guard let token = request.submission else { return true }
        guard receipts.reserve(token, machine: key.storageID) else {
            asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "busy",
                message: "Already received or invalid submission. Check history before retrying.")))
            return false
        }
        return true
    }

    private var localRuns: [GuestKey: LocalRun] = [:]
    private var active: [GuestKey: ActiveTurn] = [:]

    /* The ref table: what chat.send's opaque refs mean, per
       connection. Minted fresh for every models page ("m1", "m2", ...,
       one counter per connection so refs never collide across
       providers or re-asks), resolved at send, gone with the session.
       A provider's model NAME never crosses the wire: names are
       unbounded out in the world and a classic buffer is not (metal,
       2026-08-02 - a 48-byte name lost its last byte and every send
       of it answered not-found). */
    private var refs: [GuestKey: [String: String]] = [:]
    private var refLabels: [GuestKey: [String: String]] = [:]
    private var minted: [GuestKey: Int] = [:]

    /// ChatSend.prompt, bounded independently of the encoded control frame.
    static let promptCap = 2048
    /// Rows per chat.catalog models page — the contract's frame bound;
    /// `more` carries the rest.
    static let pageRows = 16
    /// How long a turn may go without a frame before this side says
    /// something anyway.
    ///
    /// **The contract obliges the host, not the guest**: "a host that
    /// serves chat MUST keep one of the two flowing while a turn is
    /// open — a guest is entitled to declare a turn dead after 60
    /// seconds of total silence and cancel it" (hostServesChat). The
    /// harness's own tools answer in seconds and never came close. The
    /// workspace lane does: one `Bash` call running a cross-compile is
    /// several minutes inside a single tool, and the runtime says
    /// nothing until it returns — so without this, a guest that asked
    /// for a build would correctly kill it at sixty seconds and the
    /// person would watch a build die for looking dead.
    ///
    /// Well under the deadline rather than near it, because the frame
    /// still has a slow wire to cross.
    nonisolated static let heartbeat: TimeInterval = 20

    private let heartbeatInterval: TimeInterval

    /// Rows per roster page — the frame bound, `more` carries the rest.
    static let rosterRows = 12
    /// Transcript rows per history page.
    static let historyRows = 24

    init(
        harness: ChatHarness,
        providers: @escaping () async -> [ChatCatalogProvider],
        models: @escaping (String) async -> [ChatModel]?,
        store: ChatStore? = nil,
        runtimeRegistry suppliedRuntimeRegistry:
            ChatSessionRuntimeRegistry? = nil,
        heartbeatInterval: TimeInterval = ChatWireService.heartbeat,
        openWorkspace: CodexWorkspace.Open? = nil,
        permissions: UserDefaults? = nil,
        reader: CodexAppServerClient,
        toolchainPin: @escaping (ProjectID) -> String? = { _ in nil },
        projectCatalog: @escaping () -> [ProjectStatus] = { [] },
        mintLinkedProject: ((String, ProjectHome, String?) async
            -> Result<ProjectID, ProjectGround.Refusal>)? = nil
    ) {
        self.reader = reader
        self.permissions = permissions
        approvedMachine = permissions?.string(forKey: Self.permissionKey)
        liveDesktop = permissions?.string(forKey: Self.desktopKey)
        self.harness = harness
        self.skills = harness.skills
        self.providers = providers
        self.models = models
        self.store = store
        self.runtimeRegistry = suppliedRuntimeRegistry ?? store.map {
            ChatSessionRuntimeRegistry(store: $0, defaults: .standard)
        }
        self.heartbeatInterval = heartbeatInterval
        self.openWorkspace = openWorkspace ?? CodexWorkspace.open
        self.toolchainPin = toolchainPin
        self.projectCatalog = projectCatalog
        self.mintLinkedProject = mintLinkedProject
    }

    func serve(_ ask: GuestListener.ChatAsk, on asker: Session, guestLabel: String) {
        if let key = asker.guestKey, localRuns[key] == nil,
           let old = localRuns.first(where: {
               $0.key.storageID == key.storageID && $0.value.route.session == nil
           })?.key, let run = localRuns.removeValue(forKey: old) {
            run.route.key = key
            run.route.session = asker
            localRuns[key] = run
        }
        switch ask {
        case .models(let request):
            serveModels(request, on: asker)
        case .send(let request):
            serveSend(request, on: asker)
        case .cancel(let request):
            serveCancel(request, on: asker)
        case .reset(let request):
            serveReset(request, on: asker)
        case .chats(let request):
            serveChats(request, on: asker)
        case .open(let request):
            serveOpen(request, on: asker, guestLabel: guestLabel)
        case .history(let request):
            serveHistory(request, on: asker)
        case .projects(let request):
            serveProjects(request, on: asker)
        case .project(let request):
            serveProject(request, on: asker)
        case .skillList(let request):
            serveSkills(request, on: asker)
        case .queue(let request):
            serveQueue(request, on: asker)
        }
    }

    /// The same catalogue the system prompt carries, as rows a guest
    /// can draw. One page in practice — the shipped tree is a handful —
    /// but paged in shape so a grown tree never breaks a frame bound.
    private func serveSkills(_ request: ChatSkills, on asker: Session) {
        let rows = skills.skills.prefix(12).map { skill in
            ChatSkillRow(
                command: String(skill.command.prefix(40)),
                detail: skill.description.isEmpty
                    ? nil : String(CloudText.displayable(
                        skill.description).prefix(96)))
        }
        asker.send(.chatSkillRoster(ChatSkillRoster(
            id: request.id, skills: Array(rows),
            more: skills.skills.count > rows.count)))
    }

    private func serveModels(_ request: ChatModels, on asker: Session) {
        guard let key = asker.guestKey else { return }
        guard let providerID = request.provider else {
            Task { [weak self, weak asker] in
                guard let self else { return }
                let rows = Array(await self.providers().prefix(8))
                await MainActor.run {
                    asker?.send(.chatCatalog(ChatCatalog(
                        id: request.id, providers: rows)))
                }
            }
            return
        }
        Task { [weak self, weak asker] in
            guard let self else { return }
            var list = await self.models(providerID) ?? []
            var settings: CodexThreadSettings?
            if providerID == "codex", self.opened == key, let target = self.handoff?.selection {
                if !target.isDraft { settings = try? await self.reader.settings(target) }
                guard self.opened == key, self.handoff?.selection == target else { return }
                if let settings, settings.desktop, !list.contains(where: { $0.modelID == settings.model }) {
                    list.append(ChatModel(providerID: providerID, modelID: settings.model, displayName: settings.model))
                }
            }
            await MainActor.run {
                guard let asker else { return }
                self.sendModelsPage(
                    request, providerID: providerID, list: list, settings: settings,
                    key: key, on: asker)
            }
        }
    }

    private func sendModelsPage(
        _ request: ChatModels, providerID: String, list: [ChatModel], settings: CodexThreadSettings?,
        key: GuestKey, on asker: Session
    ) {
        let start = min(max(0, request.cursor ?? 0), list.count)
        // Leave room for per-model reasoning options in a control frame.
        let limit = providerID == "codex" ? Self.pageRows / 2 : Self.pageRows
        let page = list[start..<min(start + limit, list.count)]
        let rows = page.map { model -> ChatCatalogModel in
            let count = (minted[key] ?? 0) + 1
            minted[key] = count
            let ref = "m\(count)"
            refs[key, default: [:]][ref] = model.wireID
            refLabels[key, default: [:]][ref] = model.displayName
            let selected = settings?.model == model.modelID
            let desktop = selected && settings?.desktop == true
            let current = selected ? settings?.effort : nil
            return ChatCatalogModel(
                ref: ref, label: ChatWireText.label(model.displayName), detail: nil,
                efforts: model.efforts.isEmpty ? nil : model.efforts.joined(separator: ","),
                effort: current ?? (desktop ? nil : model.defaultEffort),
                selected: selected ? true : nil, desktop: desktop ? true : nil)
        }
        asker.send(.chatCatalog(ChatCatalog(
            id: request.id, provider: providerID, models: rows,
            more: start + page.count < list.count)))
    }

    func sessionClosed(key: GuestKey?) {
        guard let key else { return }
        /* The conversation is no longer lost with the link — it is on
           disk. What goes is this connection's view of it: the working
           copy and every ref minted for it, because a ref is a promise
           about one connection's listing and nothing else. */
        if pendingAccess == key { pendingAccess = nil }
        deniedAccess.remove(key)
        parkLibrary(key)
        if var run = localRuns[key] {
            run.route.session = nil
            run.review?.renewReferences()
            if run.parked == nil, var turn = active.removeValue(forKey: key) {
                turn.pendingText = ""
                turn.flushScheduled = false
                run.parked = turn
            }
            localRuns[key] = run
        }
        conversations[key] = nil
        currentChat[key] = nil
        loadedSkills[key] = nil
        chatRefs[key] = nil
        projectRefs[key] = nil
        refs[key] = nil
        refLabels[key] = nil
        minted[key] = nil
        if active[key] != nil {
            active[key] = nil
            Task { [harness] in
                _ = await harness.cancel(conversation: key.text)
            }
        }
    }

    private func serveFollowUp(_ request: ChatSend, key: GuestKey, on asker: Session) {
        guard let original = request.followUpTo, original != request.id,
              active[key]?.requestID == original, let grant = handoff, grant.key == key,
              grant.writableRef == request.ref, let target = grant.selection,
              let job = jobs[target.id], job.request == original, !job.submitting,
              let input = job.followUp, input.action == request.followUp,
              request.mode == "build", !request.prompt.isEmpty,
              request.prompt.utf8.count <= Self.promptCap else {
            asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "not-running",
                                               message: "Input unavailable. Draft kept.")))
            return
        }
        jobs[target.id]?.submitting = true
        Task {
            defer {
                if jobs[target.id]?.request == original { jobs[target.id]?.submitting = false }
            }
            do {
                guard handoff === grant, grant.selection == target, active[key]?.requestID == original,
                      !job.task.isCancelled else { throw CodexTarget.unavailable }
                try await input.submit(request.prompt)
                job.replay.add(request.prompt, kind: "person")
                asker.send(.chatResult(ChatResult(id: request.id, ok: true)))
            } catch {
                asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "provider-error",
                                                  message: "Check Codex before retrying. Draft kept.")))
            }
        }
    }

    private func serveSend(_ request: ChatSend, on asker: Session) {
        guard let key = asker.guestKey else { return }
        if request.followUpTo != nil || request.followUp != nil {
            serveFollowUp(request, key: key, on: asker)
            return
        }
        guard active[key] == nil else {
            result(
                ChatResult(id: request.id, ok: false, code: "busy",
                           message: "An answer is still arriving"),
                key: key, on: asker, clearActive: false)
            return
        }
        guard request.prompt.utf8.count <= Self.promptCap else {
            result(
                ChatResult(id: request.id, ok: false, code: "too-long",
                           message: "The prompt is over \(Self.promptCap) bytes"),
                key: key, on: asker, clearActive: false)
            return
        }
        guard localRuns[key] == nil else {
            asker.send(.chatResult(ChatResult(notSubmitted: true, id: request.id, ok: false,
                code: "busy", message: "Return to the running NOW chat first.")))
            return
        }
        if opened == key { return continueCodex(request, key: key, on: asker) }
        guard let wireModelID = refs[key]?[request.ref] else {
            result(
                ChatResult(id: request.id, ok: false, code: "unknown-model",
                           message: "No model with that ref on this connection"),
                key: key, on: asker, clearActive: false)
            return
        }
        guard reserve(request, key: key, on: asker) else { return }
        /* The conversation comes from the STORE when there is one, so
           a turn typed after a reconnect continues the chat the person
           was in rather than a fresh page that looks identical. The
           in-memory copy is the working one for the turn. */
        var chatID: ChatID?
        if let store {
            chatID = ensureCurrent(key, store: store)
            if let chatID, conversations[key] == nil {
                conversations[key] = (try? runtimeRegistry?.runtime(
                    for: chatID).projection.providerTurns) ?? []
            }
        }
        /* A slash is a command, answered HERE with no model turn and no
           line in the conversation the model is re-sent. It reaches the
           same place from either face because it is only ever prompt
           text — which is why this costs no contract change and no
           second verb for the console to fall behind on. */
        if let command = ChatSlashCommand.parse(
            request.prompt, known: harnessSkills.names) {
            serveSlash(command, request: request, key: key, on: asker)
            return
        }
        var conversation = conversations[key] ?? []
        conversation.append(.user(request.prompt))
        let mode = ChatMode(wire: request.mode)
        let loaded = skillsFor(key)
        let turns = conversation
        /* The chat's project rides into the prompt as ground: a turn
           that was not told its project's home cross-compiled a
           guest-home project on the modern Mac (2026-08-19). */
        var project: ChatProjectContext?
        if let store, let chatID,
           let projectID = try? store.summary(chatID).projectID,
           let record = try? store.project(projectID) {
            project = ChatProjectContext(
                name: record.name,
                home: record.intendedHome?.rawValue,
                toolchainPin: record.linkedProjectID.flatMap(toolchainPin))
        }
        receipts.mark(request.submission, on: key.storageID,
                      conversation: chatID.map { "now/" + $0.rawValue }, outcome: .unknown)
        startTurn(
            id: request.id, wireModelID: wireModelID, mode: mode,
            loadedSkills: loaded,
            project: project, turns: turns, key: key, on: asker, questions: request.questions == true, parts: request.reviewParts == true,
            submission: request.submission
        ) { [weak self] in
            guard let self else { return }
            guard let chatID else {
                self.conversations[key] = turns
                return
            }
            guard let runtime = try self.runtimeRegistry?.runtime(for: chatID)
            else { throw ChatQueueRunError.runtimeUnavailable }
            _ = try runtime.beginTurn(prompt: request.prompt)
            self.conversations[key] = runtime.projection.providerTurns
            if let store = self.store,
               let summary = try? store.summary(chatID),
               summary.title == ChatStore.untitled {
                _ = try? store.rename(
                    chatID, to: String(request.prompt.prefix(60)))
            }
        }
    }

    /// The one road from a resolved guest request into the harness. Ordinary
    /// chat.send resolves connection refs above; queued work resolves its
    /// durable stamped identities in serveQueue. Everything after that point
    /// must be identical: active ownership, heartbeat, event projection and
    /// terminal correlation all live here.
    private func startTurn(
        id: Int, wireModelID: String, mode: ChatMode,
        loadedSkills: [String], project: ChatProjectContext?,
        turns: [ChatTurn], key: GuestKey, on asker: Session, questions: Bool = false, parts: Bool = false,
        submission: String? = nil,
        accepted: (@MainActor () throws -> Void)? = nil
    ) {
        guard localRuns[key] == nil else {
            asker.send(.chatResult(ChatResult(id: id, ok: false, code: "busy",
                message: "Return to the running NOW chat first.")))
            return
        }
        let route = LocalRoute(key, asker)
        let review = questions && currentChat[key] != nil ? CodexReview(request: id, parts: parts) { [weak self] status in
            guard self?.active[route.key]?.requestID == id,
                  self?.localRuns[route.key]?.parked == nil else { return }
            route.session?.send(.chatStatus(status))
        } : nil
        active[key] = ActiveTurn(requestID: id)
        beat(key: key, on: asker, requestID: id)
        Task { @MainActor [weak self, weak asker, harness] in
            guard let self, let asker else { return }
            let started = await harness.run(
                conversation: key.text,
                wireModelID: wireModelID,
                transcript: turns,
                addressing: key.machine.slug,
                origin: .guestWire,
                mode: mode,
                loadedSkills: loadedSkills,
                project: project, questions: review
            ) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let key = route.key
                    guard (self.localRuns[key]?.parked ?? self.active[key])?.requestID == id else { return }
                    self.handle(event, key: key, on: route.session)
                }
            }
            guard started else {
                /* The service gate normally makes this unreachable, but the
                   harness is the final atomic owner. In particular, a queued
                   prompt is consumed only by `accepted`, so this refusal
                   cannot lose it. */
                self.result(
                    ChatResult(id: id, ok: false, code: "busy",
                               message: "An answer is still arriving"),
                    key: key, on: asker, clearActive: true)
                return
            }
            do {
                guard self.active[key]?.requestID == id else {
                    _ = await harness.cancel(conversation: key.text)
                    return
                }
                try accepted?()
                if let chat = self.currentChat[key], case .text(let prompt) = turns.last?.content.first {
                    self.localRuns[key] = LocalRun(route: route, chat: chat, submission: submission, review: review,
                        replay: ChatTurnReplay(history: [], prompt: prompt))
                }
            } catch {
                review?.stop()
                self.active[key] = nil
                _ = await harness.cancel(conversation: key.text)
                asker.send(.chatResult(ChatResult(
                    id: id, ok: false, code: "provider-error",
                    message: "The pending prompt could not be started")))
            }
        }
    }

    private func serveCancel(_ request: ChatCancel, on asker: Session) {
        guard let key = asker.guestKey else { return }
        guard let turn = active[key], turn.requestID == request.id else {
            // Always answered — an unknown id gets not-running, the
            // exec.cancel hardening inherited rather than rediscovered.
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "not-running",
                message: nil)))
            return
        }
        if opened == key, let target = handoff?.selection {
            jobs[target.id]?.review.stop()
            jobs[target.id]?.task.cancel()
            return
        }
        localRuns[key]?.review?.stop()
        let conversation = localRuns[key]?.route.conversation ?? key.text
        Task { [harness] in
            _ = await harness.cancel(conversation: conversation)
            // The cancelled run's finished(cancelled) event sends the
            // terminal chat.result - one result per send, exec's rule.
        }
    }

    private func serveReset(_ request: ChatReset, on asker: Session) {
        guard let key = asker.guestKey else { return }
        guard active[key] == nil else {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "busy",
                message: "Cancel the streaming answer first")))
            return
        }
        if let store {
            var project = (try? currentSummary(key, store: store))?.projectID
            if let ref = request.project {
                project = resolveProject(ref, key: key, store: store)
                guard ref == "none" || project != nil else {
                    asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                        code: "unknown-model", message: "Refresh the project list")))
                    return
                }
            }
            guard let chat = try? store.createChat(in: project, origin: .guest) else {
                asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                    code: "provider-error", message: "Could not create chat")))
                return
            }
            currentChat[key] = chat.id
            recovery(key).selectNow(chat.id)
        }
        if handoff?.key == key { handoff?.resetToChats() }
        conversations[key] = []
        asker.send(.chatResult(ChatResult(
            id: request.id, ok: true, code: nil, message: nil)))
    }

    // MARK: - Skills

    /// The library the HARNESS holds, asked of it rather than read
    /// again here: two libraries could list different names, and a
    /// command the parser accepted but the prompt never carried would
    /// be a skill that loads and does nothing.
    private var harnessSkills: ChatSkillLibrary { skills }

    /// What the wire face will accept as a slash command. Exposed so a
    /// test drives the names this build actually installed rather than
    /// a name it invented — a fixture name would pass with `skills/`
    /// missing entirely.
    var installedSkillNames: [String] { harnessSkills.names }

    private func skillsFor(_ key: GuestKey) -> [String] {
        loadedSkills[key] ?? []
    }

    private func serveSlash(
        _ command: ChatSlashCommand, request: ChatSend,
        key: GuestKey, on asker: Session
    ) {
        func answer(_ text: String) {
            /* Delivered as DELTA then result, the family's one shape for
               "here is some text": a guest that had to learn a second
               way to receive words would be a second thing to get
               wrong, and the page already draws deltas. */
            let converted = CloudText.displayable(text)
            for frame in ChatDeltaChunking.frames(
                id: request.id, firstSeq: 0, text: converted) {
                asker.send(.chatDelta(frame))
            }
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: true, code: nil, message: nil)))
        }
        switch command {
        case .list:
            let skills = harnessSkills.skills
            guard !skills.isEmpty else {
                return answer("No skills are installed on the other Mac.")
            }
            var lines = ["Available skills:"]
            for skill in skills {
                lines.append("\(skill.command)")
                lines.append("   \(skill.description)")
            }
            if !skillsFor(key).isEmpty {
                lines.append("Loaded now: "
                    + skillsFor(key).map { "/" + $0 }.joined(separator: " "))
            }
            answer(lines.joined(separator: "\n"))
        case .unknown(let name):
            /* Not passed to the model. Somebody who mistyped wants to be
               told, not to watch a model improvise an answer to it. */
            answer("No skill called /\(name). Type /skills for the list.")
        case .load(let name, let rest):
            var loaded = skillsFor(key)
            if !loaded.contains(name) {
                loaded.append(name)
                loadedSkills[key] = loaded
            }
            let skill = harnessSkills[name]
            if rest.isEmpty {
                answer("Loaded /\(name). "
                    + (skill?.description ?? "")
                    + " Applies from the next message.")
            } else {
                /* A command with a question after it does both, so
                   "/classic-mac-carbon-ui how do I draw a tab?" is one
                   round trip rather than two. */
                answer("Loaded /\(name).")
                var followUp = request
                followUp.prompt = rest
                serveSend(followUp, on: asker)
            }
        }
    }

    // MARK: - Sessions, history and projects

    private func serveQueue(_ request: ChatQueue, on asker: Session) {
        guard let key = asker.guestKey,
              let store = requireStore(id: request.id, on: asker) else { return }
        if opened == key {
            asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                code: "provider-error", message: "Queue unavailable in Codex")))
            return
        }
        if request.op == .list, currentChat[key] == nil {
            asker.send(.chatQueued(ChatQueued(id: request.id)))
            return
        }
        guard let chatID = ensureCurrent(key, store: store) else {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "provider-error",
                message: "A saved chat could not be created")))
            return
        }
        do {
            guard let runtime = try runtimeRegistry?.runtime(for: chatID)
            else { throw ChatQueueRunError.runtimeUnavailable }
            switch request.op {
            case .list:
                break
            case .cancel:
                for prompt in runtime.projection.queuedPrompts {
                    try runtime.cancelQueuedPrompt(prompt.id)
                }
            case .run:
                guard active[key] == nil else {
                    asker.send(.chatResult(ChatResult(
                        id: request.id, ok: false, code: "busy",
                        message: "An answer is still arriving")))
                    return
                }
                guard let pending = runtime.projection.queuedPrompts.first else {
                    asker.send(.chatResult(ChatResult(
                        id: request.id, ok: false, code: "not-running",
                        message: "There is no pending prompt")))
                    return
                }
                guard let settings = pending.settings else {
                    asker.send(.chatResult(ChatResult(
                        id: request.id, ok: false, code: "provider-error",
                        message: "The pending prompt has no saved settings")))
                    return
                }
                let projectRecord = settings.projectID.flatMap {
                    try? store.project($0)
                }
                let project = projectRecord.map {
                    ChatProjectContext(
                        name: $0.name, home: $0.intendedHome?.rawValue,
                        toolchainPin: $0.linkedProjectID.flatMap(toolchainPin))
                }
                let turns = runtime.projection.providerTurns
                    + [.user(pending.text)]
                /* A queued prompt is model work by definition. Unlike an
                   ordinary chat.send, it is never reparsed as an operational
                   slash after reconnect; the skills it requested were already
                   validated and stamped when it entered the queue. */
                startTurn(
                    id: request.id, wireModelID: settings.modelWireID,
                    mode: settings.mode,
                    loadedSkills: settings.skills, project: project,
                    turns: turns, key: key, on: asker
                ) { [weak self] in
                    guard let self else { return }
                    let taken = try runtime.takeNextQueuedPrompt()
                    guard taken?.id == pending.id else {
                        throw ChatQueueRunError.pendingChanged
                    }
                    self.conversations[key] = runtime.projection.providerTurns
                    if let summary = try? store.summary(chatID),
                       summary.title == ChatStore.untitled {
                        _ = try? store.rename(
                            chatID, to: String(pending.text.prefix(60)))
                    }
                }
                return
            case .replace:
                guard let prompt = request.prompt,
                      !prompt.isEmpty,
                      prompt.utf8.count <= Self.promptCap else {
                    asker.send(.chatResult(ChatResult(
                        id: request.id, ok: false, code: "too-long",
                        message: "A queued prompt must be 1-\(Self.promptCap) bytes")))
                    return
                }
                guard let ref = request.ref,
                      let model = refs[key]?[ref] else {
                    asker.send(.chatResult(ChatResult(
                        id: request.id, ok: false, code: "unknown-model",
                        message: "No model with that ref on this connection")))
                    return
                }
                let projectID: ChatProjectID?
                if let project = request.project {
                    guard let resolved = resolveProject(project, key: key, store: store) else {
                        asker.send(.chatResult(ChatResult(
                            id: request.id, ok: false, code: "unknown-model",
                            message: "No project with that ref on this connection")))
                        return
                    }
                    projectID = resolved
                } else {
                    projectID = try store.summary(chatID).projectID
                }
                let requestedSkills = request.skills ?? skillsFor(key).map {
                    "/\($0)"
                }
                let skillNames = requestedSkills.map {
                    String($0.drop(while: { $0 == "/" }))
                }
                guard skillNames.allSatisfy(harnessSkills.names.contains)
                else {
                    asker.send(.chatResult(ChatResult(
                        id: request.id, ok: false, code: "provider-error",
                        message: "The queue named a skill this host does not have")))
                    return
                }
                let project = projectID.flatMap { try? store.project($0) }
                _ = try runtime.replaceQueuedPrompt(
                    prompt,
                    settings: ChatQueuedSettings(
                        modelWireID: model,
                        modelLabel: refLabels[key]?[ref],
                        mode: ChatMode(wire: request.mode),
                        projectID: projectID,
                        projectLabel: project?.name,
                        skills: skillNames))
            }
            let pending = runtime.projection.queuedPrompts.first
            asker.send(.chatQueued(ChatQueued(
                id: request.id,
                pending: pending.map {
                    ChatQueuedItem(
                        prompt: CloudText.displayable($0.text),
                        mode: ($0.settings?.mode ?? .chat).rawValue,
                        model: $0.settings?.modelLabel.map(ChatWireText.label),
                        project: $0.settings?.projectLabel.map(ChatWireText.label))
                })))
        } catch {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "provider-error",
                message: "The pending prompt could not be saved")))
        }
    }

    private enum ChatQueueRunError: Error {
        case pendingChanged
        case runtimeUnavailable
    }

    /// The store, or a served refusal. One place, so every session ask
    /// answers the same way when saving is unavailable rather than
    /// four subtly different ways.
    private func requireStore(id: Int, on asker: Session) -> ChatStore? {
        guard let store else {
            asker.send(.chatResult(ChatResult(
                id: id, ok: false, code: "unreachable",
                message: "Saved chats are unavailable on this Mac")))
            return nil
        }
        return store
    }

    private func currentSummary(_ key: GuestKey, store: ChatStore) throws
        -> ChatSummary? {
        guard let id = currentChat[key] else { return nil }
        return try? store.summary(id)
    }

    /// The chat this connection writes to, made if it does not exist —
    /// a person who just starts typing gets a saved chat without having
    /// asked for one.
    private func ensureCurrent(_ key: GuestKey, store: ChatStore) -> ChatID? {
        if let id = currentChat[key], (try? store.summary(id)) != nil {
            return id
        }
        let made = try? store.createChat(origin: .guest)
        currentChat[key] = made?.id
        if let made { recovery(key).selectNow(made.id) }
        return made?.id
    }

    private func serveChats(_ request: ChatChats, on asker: Session) {
        guard let key = asker.guestKey,
              let store = requireStore(id: request.id, on: asker) else { return }
        attachLibrary(key)
        let grant = handoff.flatMap { $0.key == key ? $0 : nil }
        let offset = max(0, request.cursor ?? 0)
        let setting = "Chat.navigator." + key.storageID
        if let mode = request.navigator, offset == 0 {
            if mode == "codex" || mode == "now" { permissions?.set(mode, forKey: setting) }
            if let width = request.width { permissions?.set(min(320, max(150, width)), forKey: setting + ".width") }
            if let hidden = request.collapsed { permissions?.set(hidden, forKey: setting + ".hidden") }
        }
        let scope = request.navigator == "restore" ? permissions?.string(forKey: setting) ?? "codex" : request.navigator
        let width = permissions?.object(forKey: setting + ".width") as? Int
        let collapsed = permissions?.object(forKey: setting + ".hidden") as? Bool
        let restoring = request.navigator == "restore" && offset == 0
        if scope == "codex", let grant {
            Task {
                do {
                    var page = try await grant.sidebar.page(request, library: grant, reader: reader,
                        defaults: permissions) { [self] id in
                        guard let job = jobs[id] else { return nil }
                        return job.review.awaitingDecision ? "approval" : "running"
                    }
                    guard handoff === grant else { throw CodexTarget.unavailable }
                    if restoring, let target = await recovery(key).resume(using: reader) {
                        guard handoff === grant, asker.guestKey == key else { throw CodexTarget.unavailable }
                        page.resumeRef = grant.register(target)
                        page.resumeLabel = ChatWireText.label(target.title ?? "Codex thread")
                    }
                    let mode = desktopMode
                    page.desktopMode = mode
                    if request.watchDesktop == true { grant.observeDesktop(on: asker, current: mode) }
                    page.width = width
                    page.collapsed = collapsed
                    asker.send(.chatRoster(page))
                } catch {
                    asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "provider-error",
                        message: "Could not load the Codex sidebar")))
                }
            }
            return
        }
        if scope == nil, let listing = grant?.listing {
            let start = min(offset, listing.count)
            let end = min(start + Self.rosterRows, listing.count)
            asker.send(.chatRoster(ChatRoster(id: request.id, chats: Array(listing[start..<end]),
                                                more: end < listing.count)))
            return
        }
        var pinned = grant?.home ?? []
        if !key.temporary, handoff == nil, approvedMachine != key.storageID, requestAccess != nil {
            let waiting = pendingAccess == key
            let label = deniedAccess.contains(key) ? "Retry Codex access" : "Connect to Codex"
            pinned = [ChatRosterRow(ref: waiting ? "check" : "access",
                label: waiting ? "Waiting for approval..." : label, origin: "browse")]
        }
        if scope == "codex" {
            if pinned.isEmpty {
                let label = key.temporary ? "Check NOW Machine ID" : handoff == nil ? "Codex unavailable" : "Codex in use on another Mac"
                pinned = [ChatRosterRow(ref: "empty", label: label, origin: "browse", role: "empty")]
            }
            asker.send(.chatRoster(ChatRoster(id: request.id, chats: pinned, more: false, navigator: "codex")))
            return
        }
        guard let savedChats = try? store.list() else {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "provider-error",
                message: "The saved chats could not be read")))
            return
        }
        if scope != nil { pinned = [] }
        let all = savedChats.filter { summary in
            guard let query = request.query, !query.isEmpty else { return true }
            return summary.title.localizedCaseInsensitiveContains(query)
        }
        var rows = offset == 0 ? pinned : []
        let start = min(max(0, offset - pinned.count), all.count)
        let page = all[start..<min(start + Self.rosterRows - rows.count, all.count)]
        let current = currentChat[key]
        rows += page.map { summary -> ChatRosterRow in
            let ref = mintChatRef(summary.id, key: key)
            var detail = summary.turnCount == 0
                ? "empty" : "\(summary.turnCount) turns"
            detail += " - " + Self.when.string(from: summary.updatedAt)
            return ChatRosterRow(
                ref: ref,
                label: ChatWireText.label(summary.title),
                origin: summary.whereTyped.rawValue,
                project: summary.projectID.flatMap {
                    projectRef(for: $0, key: key)
                },
                detail: CloudText.displayable(detail),
                current: summary.id == current ? true : nil,
                activity: localRuns[key]?.chat == summary.id
                    ? (localRuns[key]?.review?.awaitingDecision == true ? "approval" : "running") : nil)
        }
        let saved = restoring ? all.first { $0.id == recovery(key).savedNow } : nil
        asker.send(.chatRoster(ChatRoster(
            resumeRef: saved.map { mintChatRef($0.id, key: key) },
            resumeLabel: saved.map { ChatWireText.label($0.title) },
            id: request.id, chats: Array(rows),
            more: start + page.count < all.count, navigator: scope == nil ? nil : "now",
            width: width, collapsed: collapsed)))
    }

    private func serveOpen(_ request: ChatOpen, on asker: Session, guestLabel: String) {
        guard let key = asker.guestKey,
              let store = requireStore(id: request.id, on: asker) else { return }
        if request.action == nil, let run = localRuns[key], run.parked == nil,
           run.review?.answer(request.ref, text: request.answer) == true {
            asker.send(.chatResult(ChatResult(id: request.id, ok: true)))
            return
        }
        if let text = request.answer {
            let ok = request.action == nil && opened == key && handoff?.selection.flatMap { target in
                jobs[target.id].map { job in
                    active[key]?.requestID == job.request && job.review.answer(request.ref, text: text)
                }
            } == true
            asker.send(.chatResult(ChatResult(id: request.id, ok: ok,
                code: ok ? nil : "busy", message: ok ? nil : "Check the question and choice.")))
            return
        }
        if request.action != nil {
            Task {
                do {
                    guard let grant = handoff, grant.key == key, let target = grant.resolve(request.ref),
                          jobs[target.id] == nil, !target.isDraft else { throw CodexTarget.unavailable }
                    try await grant.sidebar.manage(request, target: target, reader: reader)
                    asker.send(.chatResult(ChatResult(id: request.id, ok: true)))
                } catch {
                    asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "provider-error",
                        message: "Unable to change this thread")))
                }
            }
            return
        }
        if requestAccess != nil, ["access", "check"].contains(request.ref) {
            if request.ref == "access" { requestLibrary(key, name: guestLabel) }
            asker.send(.chatResult(ChatResult(id: request.id, ok: true)))
            return
        }
        let previous = opened == key ? handoff?.selection : nil
        let browsing = localRuns[key] != nil && chatRefs[key]?[request.ref] != nil
        guard active[key] == nil || ((previous != nil || browsing) && request.background == true) else {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "busy",
                message: "Cancel the streaming answer first")))
            return
        }
        if let grant = handoff, grant.key == key {
            if let target = grant.selection, let job = jobs[target.id],
               active[key]?.requestID == job.request, job.review.answer(request.ref) {
                asker.send(.chatResult(ChatResult(id: request.id, ok: true)))
                return
            }
            if request.background != true, let target = grant.resolve(request.ref),
               jobs[target.id] != nil {
                asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                    code: "busy", message: "This thread is running")))
                return
            }
            if grant.canNavigate(request.ref) {
                Task {
                    do {
                        try await grant.navigate(request.ref, reader: reader)
                        guard handoff === grant else { throw CodexTarget.unavailable }
                        asker.send(.chatResult(ChatResult(id: request.id, ok: true)))
                    } catch {
                        asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                            code: "provider-error", message: "Could not load Codex threads")))
                    }
                }
                return
            }
            if grant.select(request.ref) {
                for job in jobs.values { job.route.restoreWhenCreated = false }
                recovery(key).select(grant.selection)
                currentChat[key] = nil
                conversations[key] = nil
                switchStream(from: previous, to: grant.selection, key: key,
                             request: request, on: asker)
                return
            }
        }
        guard let id = chatRefs[key]?[request.ref],
              let summary = try? store.summary(id) else {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: false, code: "unknown-model",
                message: "No chat with that ref on this connection")))
            return
        }
        /* The turns are read HERE and the rows are not: the model needs
           the conversation to answer, the guest asks for the rows it can
           draw. Opening a long chat therefore costs one read on this
           side and nothing on the wire. */
        if opened == key { _ = handoff?.select(nil) }
        if var run = localRuns[key], previous == nil || active[key] == nil {
            guard request.background == true || summary.id != run.chat else {
                asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "busy", message: "Still running")))
                return
            }
            if run.parked == nil {
                flush(key: key, on: asker)
                run.parked = active.removeValue(forKey: key)
            }
            if summary.id == run.chat, let resumed = run.parked {
                run.parked = nil
                active[key] = resumed
                active[key]?.heartbeatGeneration += 1
                currentChat[key] = summary.id
                recovery(key).selectNow(summary.id)
                var answer = ChatResult(id: request.id, ok: true)
                answer.runningID = resumed.requestID
                answer.nextSeq = resumed.seq
                run.replay.attach(to: &answer)
                localRuns[key] = run
                asker.send(.chatResult(answer))
                beat(key: key, on: asker, requestID: resumed.requestID)
                run.review?.present()
                return
            }
            localRuns[key] = run
        }
        currentChat[key] = summary.id
        recovery(key).selectNow(summary.id)
        conversations[key] = (try? store.loadTranscript(summary.id))?.turns ?? []
        switchStream(from: previous, to: nil, key: key, request: request, on: asker)
    }

    private func serveHistory(_ request: ChatHistory, on asker: Session) {
        guard let key = asker.guestKey,
              let store = requireStore(id: request.id, on: asker) else { return }
        if request.view == .setup {
            let target = opened == key ? handoff?.selection : nil
            let chat = currentChat[key]
            let project = chat.flatMap { try? store.summary($0) }.flatMap(\.projectID)
                .flatMap { try? store.project($0) }
            let status = project?.linkedProjectID.flatMap { id in projectCatalog().first { $0.projectID == id } }
            Task {
                let catalog = await harness.toolSession(selector: key.text, mode: .build) { _ in }
                guard asker.guestKey == key, currentChat[key] == chat,
                      (opened == key ? handoff?.selection : nil) == target else {
                    asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "busy",
                                                      message: "Selection changed. Check setup again.")))
                    return
                }
                var rows = WorkbenchHistory.setup(target: target, machine: key.machine.slug,
                    project: project, status: status, pin: project?.linkedProjectID.flatMap(toolchainPin),
                    tools: catalog.descriptors.map(\.name))
                let identity = target.map { "codex/" + $0.id } ?? chat.map { "now/" + $0.rawValue }
                if let identity, let latest = receipts.latest(on: key.storageID, conversation: identity) {
                    let running = target.map { jobs[$0.id] != nil } ?? (localRuns[key]?.chat == chat && chat != nil)
                    rows += CodexTarget.lines("Last submission: " + (running ? "Running" : latest.rawValue), kind: "model")
                }
                asker.send(.chatTranscript(CodexTarget.page(rows, request: request)))
            }
            return
        }
        if request.view == .search && !(1...80).contains(request.query?.count ?? 0) {
            asker.send(.chatResult(ChatResult(id: request.id, ok: false, code: "provider-error", message: "Enter 1 to 80 characters.")))
            return
        }
        if opened == key, let grant = handoff, grant.key == key {
            Task {
                do {
                    var page = try await grant.page(request, reader: reader)
                    if request.since != nil, let target = grant.selection, !target.isDraft {
                        page.anchor = recovery(key).anchor("codex/" + target.id)
                        if jobs[target.id] != nil { page.state = "running" }
                    }
                    guard opened == key, handoff === grant else { throw CodexTarget.unavailable }
                    asker.send(.chatTranscript(page))
                } catch {
                    asker.send(.chatResult(ChatResult(id: request.id, ok: false,
                        code: "provider-error", message: "Reopen the thread in Chat")))
                }
            }
            return
        }
        guard let id = currentChat[key],
              let transcript = try? store.loadTranscript(id) else {
            // A conversation nobody has saved yet has no history, and
            // that is an answer rather than a fault.
            asker.send(.chatTranscript(ChatTranscript(
                id: request.id, rows: [], more: false)))
            return
        }
        /* Counted from the END: the newest page first, older pages by
           asking again. That is what makes an open cheap on a machine
           that can hold 300 lines of a transcript with thousands. */
        if let view = request.view, view != .conversation {
            let filtered = WorkbenchHistory.saved(transcript, view: view, query: request.query)
            asker.send(.chatTranscript(CodexTarget.page(filtered, request: request)))
            return
        }
        let rows = transcript.rows
        let taken = min(max(0, request.cursor ?? 0), rows.count)
        let end = rows.count - taken
        let start = max(0, end - Self.historyRows)
        let page = rows[start..<end].map {
            if $0.kind == .tool {
                let name = $0.toolName ?? $0.text
                return ChatStep.localTool(name, failed: $0.toolOK == false).row
            }
            return ChatTranscriptRow(kind: $0.kind.rawValue, text: CloudText.displayable($0.text))
        }
        var answer = CodexTarget.page(page, request: ChatHistory(id: request.id, since: request.since))
        answer.more = answer.more || start > 0
        if request.since != nil { answer.anchor = recovery(key).anchor("now/" + id.rawValue) }
        asker.send(.chatTranscript(answer))
    }

    private func serveProjects(_ request: ChatProjects, on asker: Session) {
        guard let key = asker.guestKey,
              let store = requireStore(id: request.id, on: asker) else { return }
        if request.navigator == "codex" {
            guard let grant = handoff, grant.key == key else {
                asker.send(.chatProjectRoster(ChatProjectRoster(id: request.id, projects: [], more: false)))
                return
            }
            Task {
                let page = try? await grant.sidebar.projectPage(request, library: grant, reader: reader)
                let empty = ChatProjectRoster(id: request.id, projects: [], more: false)
                asker.send(.chatProjectRoster(handoff === grant ? page ?? empty : empty))
            }
            return
        }
        let folders = (try? store.listProjects()) ?? []
        let current = (try? currentSummary(key, store: store))??.projectID
        let linked = Set(folders.compactMap(\.linkedProjectID))
        var rows = folders.map { record in
            ChatProjectRow(ref: mintProjectRef(.folder(record.id), key: key),
                           label: ChatWireText.label(record.name), home: record.intendedHome?.rawValue,
                           current: record.id == current ? true : nil)
        }
        for project in projectCatalog() where !linked.contains(project.projectID) {
            rows.append(ChatProjectRow(ref: mintProjectRef(.code(project.projectID), key: key),
                                       label: ChatWireText.label(project.name), home: project.home.rawValue))
        }
        let start = max(0, request.cursor ?? 0)
        let page = rows.dropFirst(start).prefix(Self.rosterRows)
        asker.send(.chatProjectRoster(ChatProjectRoster(
            id: request.id, projects: Array(page), more: start + page.count < rows.count)))
    }

    /// Browsing never creates folders. On selection, reuse a link made
    /// since discovery or create one pointing to the existing code project.
    private func resolveProject(_ ref: String, key: GuestKey, store: ChatStore) -> ChatProjectID? {
        switch projectRefs[key]?[ref] {
        case .folder(let id): return id
        case .code(let id):
            guard let project = projectCatalog().first(where: { $0.projectID == id }),
                  let folders = try? store.listProjects() else { return nil }
            let folder = folders.first { $0.linkedProjectID == id }
                ?? (try? store.createProject(name: project.name, linkedProjectID: id, intendedHome: project.home))
            guard let folder else { return nil }
            projectRefs[key]?[ref] = .folder(folder.id)
            return folder.id
        case nil: return nil
        }
    }

    private func serveProject(_ request: ChatProject, on asker: Session) {
        guard let key = asker.guestKey,
              let store = requireStore(id: request.id, on: asker) else { return }
        func answer(_ ok: Bool, _ code: String? = nil, _ message: String? = nil) {
            asker.send(.chatResult(ChatResult(
                id: request.id, ok: ok, code: code,
                message: message.map(CloudText.displayable))))
        }
        if opened == key { return answer(false, "provider-error", "Codex owns this workspace") }
        guard let chat = ensureCurrent(key, store: store) else {
            return answer(false, "provider-error", "This chat could not be saved")
        }
        switch request.op {
        case "none":
            _ = try? store.move(chat, to: nil)
            answer(true)
        case "select":
            guard let ref = request.ref,
                  let project = resolveProject(ref, key: key, store: store) else {
                return answer(false, "unknown-model",
                              "No project with that ref on this connection")
            }
            guard (try? store.move(chat, to: project)) != nil else {
                return answer(false, "provider-error",
                              "The chat could not be filed there")
            }
            answer(true)
        case "create":
            guard let name = request.name, !name.isEmpty else {
                return answer(false, "provider-error", "A project needs a name")
            }
            /* Absent home is REFUSED rather than defaulted. Which
               machine holds the authoritative copy is the question this
               product exists to ask, and a default would answer it
               silently for somebody's source. */
            guard let home = request.home.flatMap(ProjectHome.init(rawValue:))
            else {
                return answer(false, "provider-error",
                              "Name the project's home: this Mac or the "
                                  + "modern one")
            }
            guard let record = try? store.createProject(
                name: name, intendedHome: home) else {
                return answer(false, "provider-error",
                              "The project could not be made")
            }
            _ = try? store.move(chat, to: record.id)
            /* The chat folder exists either way — it is not worthless
               without a store project. The CODE half is minted through
               the same ground rules as an agent create (ProjectGround):
               a guest home is a typed refusal there, because
               ProjectStore requires a verified guest digest — the
               classic Mac holds the authoritative copy and a second
               minter of guest projects is exactly the drift this
               contract exists to prevent — so the answer is ok, filed,
               with the refusal's own story. A host home mints a real
               starter project and wires the once-dead associate seam. */
            guard let mintLinkedProject else {
                return answer(true, nil, home == .guest
                    ? "Filed. Its code is staged here and promoted to "
                        + "this machine on build."
                    : "Filed. Its code is stored on the modern Mac.")
            }
            Task { @MainActor in
                /* The wire carries home only; the toolchain follows
                   from ProjectGround's defaulting rule. */
                switch await mintLinkedProject(name, home, nil) {
                case .success(let projectID):
                    _ = try? store.associate(record.id, with: projectID)
                    answer(true, nil, "Filed. A starter project was "
                        + "created on the modern Mac and linked; build "
                        + "it to see it here.")
                case .failure(let refusal):
                    answer(true, nil,
                           "Filed as a chat folder. " + refusal.message)
                }
            }
        default:
            answer(false, "provider-error", "Unknown project operation")
        }
    }

    private func mintChatRef(_ id: ChatID, key: GuestKey) -> String {
        if let existing = chatRefs[key]?.first(where: { $0.value == id })?.key {
            return existing
        }
        let count = (minted[key] ?? 0) + 1
        minted[key] = count
        let ref = "c\(count)"
        chatRefs[key, default: [:]][ref] = id
        return ref
    }

    private func mintProjectRef(_ id: ProjectDestination, key: GuestKey) -> String {
        if let existing = projectRefs[key]?
            .first(where: { $0.value == id })?.key {
            return existing
        }
        let count = (minted[key] ?? 0) + 1
        minted[key] = count
        let ref = "p\(count)"
        projectRefs[key, default: [:]][ref] = id
        return ref
    }

    private func projectRef(for id: ChatProjectID, key: GuestKey) -> String? {
        mintProjectRef(.folder(id), key: key)
    }

    private static let when: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter
    }()

    // MARK: - Streaming back

    private func handle(
        _ event: ChatHarnessEvent, key: GuestKey, on asker: Session?
    ) {
        let run = localRuns[key]
        let visible = run?.parked == nil
        guard var turn = run?.parked ?? active[key] else { return }
        let runtime = (run?.chat ?? currentChat[key]).flatMap {
            try? runtimeRegistry?.runtime(for: $0)
        }
        switch event {
        case .delta(let part):
            runtime?.receiveDelta(part)
            run?.replay.record(.textDelta(part))
            guard visible, let asker else { return }
            turn.pendingText += part
            active[key] = turn
            // Coalesce: token-sized frames would flood a 68030. Flush
            // early once a frame's worth is waiting.
            if turn.pendingText.utf8.count >= 1024 {
                flush(key: key, on: asker)
            } else if !turn.flushScheduled {
                turn.flushScheduled = true
                active[key] = turn
                Task { @MainActor [weak self, weak asker] in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard let self, let asker else { return }
                    self.flush(key: key, on: asker)
                }
            }
        case .activity(let line):
            try? runtime?.reportProviderActivity(line)
            run?.replay.add(line, kind: "note")
            guard visible, let asker else { return }
            flush(key: key, on: asker)
            remember(line, key: key)
            // Workspace providers report prose but no stable call identity.
            // Keep the typed lifecycle while leaving `call` absent rather
            // than pretending unrelated reports belong to one activity.
            status(line, phase: .running, verb: line, key: key, on: asker)
        case .toolStarted(let callID, let name, let argumentsJSON):
            try? runtime?.beginTool(
                callID: ChatCallID(callID), name: name,
                argumentsJSON: argumentsJSON)
            guard visible, let asker else {
                localRuns[key]?.parked?.callLabels[callID] = name
                return
            }
            flush(key: key, on: asker)
            remember("Using \(name)", key: key)
            guard var current = active[key] else { return }
            current.nextCall += 1
            let ref = "c\(current.nextCall)"
            current.callRefs[callID] = ref
            current.callLabels[callID] = name
            active[key] = current
            status("Using \(name)", call: ref, phase: .running,
                   verb: "Using \(name)", key: key, on: asker)
        case .toolFinished(let callID, let text, let imagePNG, let isError):
            try? runtime?.finishTool(
                callID: ChatCallID(callID), text: text,
                imagePNG: imagePNG, isError: isError)
            let name = turn.callLabels[callID] ?? "Tool"
            let step = ChatStep.localTool(name, failed: isError)
            run?.replay.record(.workSummary(step))
            guard visible, let asker else { return }
            let ref = turn.callRefs[callID]
            status(isError ? "\(name) failed" : "", call: ref,
                   phase: isError ? .failed : .completed,
                   verb: "Using \(name)",
                   outcome: step.text, action: step.action, key: key, on: asker)
        case .skillLoaded(let name):
            if run == nil && opened == key, let asker {
                status("Loaded skill \(name)", key: key, on: asker)
                return
            }
            try? runtime?.loadSkill(name)
            guard visible, let asker else { return }
            /* Recorded so the NEXT turn's system prompt carries the
               body; this turn already read it as the tool result. */
            var loaded = loadedSkills[key] ?? []
            if !loaded.contains(name) {
                loaded.append(name)
                loadedSkills[key] = loaded
            }
            status("Loaded skill \(name)", key: key, on: asker)
        case .finished(let outcome):
            if let run {
                receipts.mark(run.submission, on: key.storageID, conversation: "now/" + run.chat.rawValue,
                              outcome: outcome.ok ? .completed : .stopped)
                run.review?.stop()
            }
            localRuns[key] = nil
            guard visible, let asker else {
                try? runtime?.finish(ok: outcome.ok, code: outcome.code, message: outcome.message)
                return
            }
            flush(key: key, on: asker)
            if outcome.ok {
                status("", key: key, on: asker)
            } else {
                let phase: ChatActivityPhase = outcome.code == "cancelled"
                    ? .interrupted : .failed
                status(outcome.message ?? outcome.code ?? "Turn failed",
                       call: "turn", phase: phase, verb: "Answering",
                       outcome: outcome.message ?? outcome.code,
                       key: key, on: asker)
            }
            var conversation = conversations[key] ?? []
            conversation.append(contentsOf: outcome.appended)
            conversations[key] = conversation
            try? runtime?.finish(
                ok: outcome.ok, code: outcome.code,
                message: outcome.message)
            if let runtime {
                conversations[key] = runtime.projection.providerTurns
            }
            result(
                ChatResult(
                    id: turn.requestID, ok: outcome.ok,
                    code: outcome.ok ? nil : (outcome.code ?? "provider-error"),
                    message: outcome.message.map(CloudText.displayable)),
                key: key, on: asker, clearActive: true)
        }
    }

    private func flush(key: GuestKey, on asker: Session) {
        guard var turn = active[key] else { return }
        turn.flushScheduled = false
        let text = turn.pendingText
        turn.pendingText = ""
        guard !text.isEmpty else {
            active[key] = turn
            return
        }
        // Convert AFTER coalescing, so a combining mark is never split
        // from its base across a chunk boundary.
        let converted = CloudText.displayable(text)
        let frames = ChatDeltaChunking.frames(
            id: turn.requestID, firstSeq: turn.seq, text: converted)
        turn.seq += frames.count
        turn.lastFrameAt = Date()
        active[key] = turn
        for frame in frames {
            asker.send(.chatDelta(frame))
        }
    }

    private func status(
        _ text: String, call: String? = nil,
        phase: ChatActivityPhase? = nil, verb: String? = nil,
        outcome: String? = nil, action: ChatStepAction? = nil, key: GuestKey, on asker: Session
    ) {
        guard var turn = active[key] else { return }
        turn.lastFrameAt = Date()
        active[key] = turn
        asker.send(.chatStatus(ChatStatus(
            id: turn.requestID, text: CloudText.displayable(text),
            call: call.map { String($0.prefix(16)) }, phase: phase,
            verb: verb.map { ChatWireText.label($0) },
            outcome: outcome.map {
                String(CloudText.displayable($0).prefix(96))
            }, action: action)))
    }

    private func remember(_ line: String, key: GuestKey) {
        guard var turn = active[key] else { return }
        turn.lastActivity = line
        active[key] = turn
    }

    /// One self-rescheduling beat per turn, ending when the turn does.
    ///
    /// It repeats what the turn was last seen doing rather than
    /// inventing a new line, because the status field is display-only
    /// and un-sequenced: each replaces the last, so a repeat costs the
    /// guest nothing and a made-up line would be a claim. `requestID`
    /// is carried so a beat left over from a finished turn cannot speak
    /// for the next one.
    private func beat(key: GuestKey, on asker: Session, requestID: Int) {
        let generation = active[key]?.heartbeatGeneration
        Task { @MainActor [weak self, weak asker] in
            let interval = self?.heartbeatInterval
                ?? ChatWireService.heartbeat
            try? await Task.sleep(
                nanoseconds: UInt64(interval * 1_000_000_000))
            guard let self, let asker,
                  let turn = self.active[key], turn.heartbeatGeneration == generation,
                  turn.requestID == requestID else { return }
            if Date().timeIntervalSince(turn.lastFrameAt) >= interval {
                let line = turn.lastActivity.isEmpty
                    ? "Working" : "Still: \(turn.lastActivity)"
                self.status(line, key: key, on: asker)
            }
            self.beat(key: key, on: asker, requestID: requestID)
        }
    }

    private func result(
        _ result: ChatResult, key: GuestKey, on asker: Session,
        clearActive: Bool
    ) {
        if clearActive { active[key] = nil }
        asker.send(.chatResult(Self.fittingResult(result)))
    }

    // Only the immediate receipt must fit a single frame. History pages
    // retain the complete text even for heavily escaped provider messages.
    static func fittingResult(_ result: ChatResult) -> ChatResult {
        guard !result.ok, let text = result.message else { return result }
        var answer = result
        var prefix = text.prefix(ChatDeltaChunking.controlCap)
        while !prefix.isEmpty {
            answer.message = String(prefix) + (prefix.endIndex == text.endIndex ? "" : "...")
            if let data = try? ControlMessageCodec.encode(.chatResult(answer)),
               data.count < ChatDeltaChunking.controlCap { return answer }
            prefix = prefix.prefix(prefix.count / 2)
        }
        answer.message = "Turn failed. Check history."
        return answer
    }
}
