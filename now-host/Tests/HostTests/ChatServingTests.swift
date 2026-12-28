import Foundation
import Network
import XCTest

@testable import Host
@testable import NOWAgentIntegration

/// The chat.* family over a real loopback wire: a guest asks this
/// Mac's model harness and the answers stream back down the connection
/// that asked. The model is a scripted fake — what only a live
/// provider can prove is ledgered, not claimed here.
@MainActor
final class ChatServingTests: XCTestCase {
    private var listener: GuestListener!
    /// Held strongly here: the listener's reference is weak on purpose.
    private var chatService: ChatWireService!
    private var provider: WireScriptedProvider!

    override func setUp() async throws {
        listener = GuestListener(
            identity: .init(version: "0.1-test", name: "Test Host"),
            timing: .init(idleTimeout: 60))
        listener.start(port: 0)
        try await waitUntil("listening") {
            if case .listening = self.listener.state { return true }
            return false
        }
    }

    override func tearDown() async throws {
        if let storeRoot { try? FileManager.default.removeItem(at: storeRoot) }
        store = nil
        storeRoot = nil
        listener.stop()
        listener = nil
        chatService = nil
        provider = nil
    }

    /// A store in a throwaway directory, so a serving test never writes
    /// into the real Application Support — and nil where a test wants
    /// the store-less behaviour on purpose.
    private var store: ChatStore?
    private var storeRoot: URL?

    private func makeStore() -> ChatStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-chats-\(UUID().uuidString)")
        storeRoot = root
        // swiftlint:disable:next force_try
        let store = try! ChatStore(root: root)
        self.store = store
        return store
    }

    private func installChat(
        script: [[ChatStreamEvent]], hangsWhenDry: Bool = false,
        saved: Bool = true,
        permissions: UserDefaults? = nil,
        reader: CodexAppServerClient = CodexAppServerClient(projectsEnabled: true),
        openWorkspace: CodexWorkspace.Open? = nil,
        heartbeatInterval: TimeInterval = ChatWireService.heartbeat,
        providers: [ChatCatalogProvider] = [
            ChatCatalogProvider(
                provider: "fake", label: "Fake", state: "serving",
                detail: nil)
        ],
        models: [String: [ChatModel]] = [
            "fake": [ChatModel(providerID: "fake", modelID: "m",
                               displayName: "m")]
        ],
        projectCatalog: @escaping () -> [ProjectStatus] = { [] },
        mintLinkedProject: ((String, ProjectHome, String?) async
            -> Result<ProjectID, ProjectGround.Refusal>)? = nil
    ) {
        if saved { _ = makeStore() }
        let scripted = WireScriptedProvider(script)
        scripted.hangsWhenDry = hangsWhenDry
        provider = scripted
        let registry = ChatProviderRegistry()
        registry.register(scripted)
        let harness = ChatHarness(
            registry: registry,
            makeClient: { _ in NoHostChatClient() },
            audit: NoOpAuditSink())
        chatService = ChatWireService(
            harness: harness,
            providers: { providers },
            models: { models[$0] },
            store: store,
            heartbeatInterval: heartbeatInterval,
            openWorkspace: openWorkspace,
            permissions: permissions, reader: reader,
            projectCatalog: projectCatalog, mintLinkedProject: mintLinkedProject)
        listener.chatService = chatService
    }

    private func roster(on guest: FakeGuest, id: Int) async throws
        -> ChatRoster {
        try await waitUntil("roster \(id)") {
            guest.received.contains {
                if case .chatRoster(let r) = $0 { return r.id == id }
                return false
            }
        }
        for frame in guest.received.reversed() {
            if case .chatRoster(let r) = frame, r.id == id { return r }
        }
        throw WaitTimeout(what: "roster \(id)")
    }

    private func transcriptPage(on guest: FakeGuest, id: Int) async throws
        -> ChatTranscript {
        try await waitUntil("transcript \(id)") {
            guest.received.contains {
                if case .chatTranscript(let t) = $0 { return t.id == id }
                return false
            }
        }
        for frame in guest.received.reversed() {
            if case .chatTranscript(let t) = frame, t.id == id { return t }
        }
        throw WaitTimeout(what: "transcript \(id)")
    }

    private func projectRoster(on guest: FakeGuest, id: Int) async throws
        -> ChatProjectRoster {
        try await waitUntil("projects \(id)") {
            guest.received.contains {
                if case .chatProjectRoster(let r) = $0 { return r.id == id }
                return false
            }
        }
        for frame in guest.received.reversed() {
            if case .chatProjectRoster(let r) = frame, r.id == id { return r }
        }
        throw WaitTimeout(what: "projects \(id)")
    }

    private struct WaitTimeout: Error { let what: String }

    private func waitUntil(_ what: String, timeout: TimeInterval = 5,
                           _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)")
                throw WaitTimeout(what: what)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func connectedGuest() async throws -> FakeGuest {
        let guest = FakeGuest(port: listener.boundPort!)
        guest.start()
        try guest.send(.hello(Hello(contract: Contract.revision,
                                    side: "guest", version: "0.1.0",
                                    name: "PowerBook 1400", os: "9.1",
                                    chunk: 8192)))
        try await waitUntil("connected") {
            if case .connected = self.listener.state { return true }
            return false
        }
        return guest
    }

    /// One models page for `provider`, as a guest would ask it.
    private func modelsPage(
        on guest: FakeGuest, provider: String = "fake",
        cursor: Int? = nil, id: Int
    ) async throws -> ChatCatalog {
        try guest.send(.chatModels(ChatModels(
            id: id, provider: provider, cursor: cursor)))
        try await waitUntil("models page #\(id)") {
            guest.received.contains {
                if case .chatCatalog(let c) = $0 { return c.id == id }
                return false
            }
        }
        guard case .chatCatalog(let page)? = guest.received.last(where: {
            if case .chatCatalog(let c) = $0 { return c.id == id }
            return false
        }) else {
            XCTFail("no models page")
            throw WaitTimeout(what: "models page")
        }
        return page
    }

    /// The full ask-then-send dance: mint a ref the way a guest earns
    /// one, because a send without a catalog ask is not a flow the
    /// wire has.
    private func mintedRef(on guest: FakeGuest, id: Int = 1000)
        async throws -> String {
        let page = try await modelsPage(on: guest, id: id)
        guard let ref = page.models?.first?.ref else {
            XCTFail("no model rows to send with")
            throw WaitTimeout(what: "a ref")
        }
        return ref
    }

    private func result(on guest: FakeGuest, id: Int) async throws
        -> ChatResult {
        try await waitUntil("chat.result #\(id)") {
            guest.received.contains {
                if case .chatResult(let r) = $0 { return r.id == id }
                return false
            }
        }
        return guest.received.compactMap {
            if case .chatResult(let r) = $0, r.id == id { return r }
            return nil
        }.last!
    }

    private func queued(on guest: FakeGuest, id: Int) async throws
        -> ChatQueued {
        try await waitUntil("chat.queued #\(id)") {
            guest.received.contains {
                if case .chatQueued(let queued) = $0 { return queued.id == id }
                return false
            }
        }
        return guest.received.compactMap {
            if case .chatQueued(let queued) = $0, queued.id == id {
                return queued
            }
            return nil
        }.last!
    }

    // MARK: - Discovery

    func testProvidersAnswerWithStatesNotModels() async throws {
        installChat(
            script: [],
            providers: [
                ChatCatalogProvider(
                    provider: "fake", label: "Fake", state: "serving",
                    detail: nil),
                ChatCatalogProvider(
                    provider: "omlx", label: "oMLX", state: "unavailable",
                    detail: "Nothing answering at localhost:8000"),
            ])
        let guest = try await connectedGuest()
        try guest.send(.chatModels(ChatModels(id: 7)))
        try await waitUntil("providers catalog") {
            guest.received.contains {
                if case .chatCatalog(let c) = $0 { return c.id == 7 }
                return false
            }
        }
        guard case .chatCatalog(let catalog)? = guest.received.last(where: {
            if case .chatCatalog(let c) = $0 { return c.id == 7 }
            return false
        }) else { return XCTFail("no catalog") }
        XCTAssertEqual(catalog.providers?.map(\.provider),
                       ["fake", "omlx"])
        XCTAssertEqual(catalog.providers?.last?.state, "unavailable")
        XCTAssertNil(catalog.models, "the providers shape carries no models")
    }

    func testModelPagesMintRefsAndTheNameNeverCrosses() async throws {
        // The metal shape: model names longer than any classic buffer.
        let longNames = (0..<20).map {
            "Qwen3.5-122B-A10B-Heretic-v2-MLX-mixed-6bit-variant-\($0)"
        }
        installChat(
            script: [],
            models: ["fake": longNames.map {
                ChatModel(providerID: "fake", modelID: $0, displayName: $0)
            }])
        let guest = try await connectedGuest()

        let first = try await modelsPage(on: guest, id: 20)
        XCTAssertEqual(first.provider, "fake")
        XCTAssertEqual(first.models?.count, 16, "the frame bound")
        XCTAssertEqual(first.more, true)
        let second = try await modelsPage(on: guest, cursor: 16, id: 21)
        XCTAssertEqual(second.models?.count, 4)
        XCTAssertEqual(second.more, false)

        let rows = (first.models ?? []) + (second.models ?? [])
        XCTAssertEqual(Set(rows.map(\.ref)).count, rows.count,
                       "refs never collide")
        for row in rows {
            XCTAssertLessThanOrEqual(row.ref.utf8.count, 8,
                                     "a ref fits any classic buffer")
            XCTAssertLessThanOrEqual(row.label.utf8.count, 31)
        }
        // The provider's own name is nowhere in any served frame.
        for frame in guest.received {
            guard case .chatCatalog = frame else { continue }
            let encoded = try ControlMessageCodec.encode(frame)
            XCTAssertFalse(
                String(decoding: encoded, as: UTF8.self)
                    .contains("Heretic-v2-MLX-mixed-6bit-variant-0"))
        }
    }

    /* The contract obliges the HOST to keep deltas or status flowing
       while a turn is open, and entitles the guest to kill a silent
       turn at sixty seconds. Every tool the harness runs answers in
       seconds, so nothing ever tested it. A workspace lane's single
       `Bash` call is a cross-compile: minutes inside one tool, with the
       runtime saying nothing until it returns — a build dying at sixty
       seconds for looking dead. */
    func testASilentTurnStillSpeaksBeforeTheGuestsDeadline() async throws {
        /* The turn is held open the way a real one is: the provider
           says what it is doing, asks for a tool, and the next round
           never answers — a runtime inside a long `Bash`. */
        installChat(
            script: [[
                .activity("Bash scripts/build-guests"),
                .finished(.toolUse([ChatToolCall(
                    id: "c1", name: "now_machine_facts",
                    argumentsJSON: "{}")])),
            ]],
            hangsWhenDry: true, heartbeatInterval: 0.15)
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)

        try guest.send(.chatSend(ChatSend(id: 40, ref: ref, prompt: "build")))
        try await waitUntil("a repeat of the last thing seen") {
            guest.received.filter {
                if case .chatStatus(let s) = $0 {
                    return s.id == 40 && s.text.hasPrefix("Still:")
                }
                return false
            }.count >= 2
        }

        let lines = guest.received.compactMap { frame -> String? in
            if case .chatStatus(let s) = frame { return s.text }
            return nil
        }
        // The first line is what it is doing; the repeats say the same
        // thing rather than inventing a new claim about the machine.
        XCTAssertEqual(lines.first, "Bash scripts/build-guests")
        let typed = guest.received.compactMap { frame -> ChatStatus? in
            guard case .chatStatus(let status) = frame,
                  status.text == "Bash scripts/build-guests" else { return nil }
            return status
        }.first
        XCTAssertNil(typed?.call, "provider-reported work has no call identity")
        XCTAssertEqual(typed?.phase, .running)
        XCTAssertEqual(typed?.verb, "Bash scripts/build-guests")
        XCTAssertTrue(lines.contains { $0.hasPrefix("Still: ") }, "\(lines)")
        // A repeat, never a new claim about the machine.
        for line in lines where line.hasPrefix("Still: ") {
            XCTAssertTrue(
                lines.contains(String(line.dropFirst("Still: ".count))),
                "the heartbeat invented \(line)")
        }
        _ = try? guest.send(.chatCancel(ChatCancel(id: 40)))
    }

    // MARK: - Sessions, lazily

    func testQueuedPromptIsHostOwnedReplaceableAndDurable() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)

        try guest.send(.chatQueue(ChatQueue(
            id: 45, op: .replace, prompt: "inspect the desktop", ref: ref,
            mode: "plan", project: nil,
            skills: ["/classic-mac-carbon-ui"])))
        let replaced = try await queued(on: guest, id: 45)
        XCTAssertEqual(replaced.pending?.prompt, "inspect the desktop")
        XCTAssertEqual(replaced.pending?.mode, "plan")

        try guest.send(.chatQueue(ChatQueue(
            id: 46, op: .replace, prompt: "inspect and summarize", ref: ref,
            mode: "build", project: nil, skills: [])))
        let edited = try await queued(on: guest, id: 46)
        XCTAssertEqual(edited.pending?.prompt, "inspect and summarize")
        XCTAssertEqual(edited.pending?.mode, "build")

        let persisted = try XCTUnwrap(store?.list().first)
        let reopened = ChatSessionRuntime(
            store: store, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        try reopened.restore(persisted.id)
        XCTAssertEqual(reopened.projection.queuedPrompts.map(\.text),
                       ["inspect and summarize"])

        try guest.send(.chatQueue(ChatQueue(id: 47, op: .cancel)))
        let cancelled = try await queued(on: guest, id: 47)
        XCTAssertNil(cancelled.pending)
    }

    func testQueuedPromptRunsAfterReconnectWithStampedSettings() async throws {
        installChat(
            script: [[.textDelta("queued answer"), .finished(.endTurn)]],
            models: ["fake": [ChatModel(
                providerID: "fake", modelID: "durable-model",
                displayName: "Durable Model")]])
        let firstGuest = try await connectedGuest()
        let ref = try await mintedRef(on: firstGuest)
        let skill = try XCTUnwrap(chatService.installedSkillNames.first)

        try firstGuest.send(.chatProject(ChatProject(
            id: 48, op: "create", name: "Queued Project", home: "guest")))
        let projectMade = try await result(on: firstGuest, id: 48)
        XCTAssertTrue(projectMade.ok)
        try firstGuest.send(.chatQueue(ChatQueue(
            id: 49, op: .replace, prompt: "/queued-model-work", ref: ref,
            mode: "plan", skills: ["/\(skill)"])))
        _ = try await queued(on: firstGuest, id: 49)

        firstGuest.connection.cancel()
        try await waitUntil("first chat guest disconnected") {
            if case .listening = self.listener.state { return true }
            return false
        }
        let secondGuest = try await connectedGuest()
        try secondGuest.send(.chatChats(ChatChats(id: 50)))
        let roster = try await roster(on: secondGuest, id: 50)
        let chatRef = try XCTUnwrap(roster.chats.first?.ref)
        try secondGuest.send(.chatOpen(ChatOpen(id: 51, ref: chatRef)))
        let opened = try await result(on: secondGuest, id: 51)
        XCTAssertTrue(opened.ok)

        try secondGuest.send(.chatQueue(ChatQueue(id: 52, op: .list)))
        let pendingBeforeRun = try await queued(on: secondGuest, id: 52)
        XCTAssertEqual(pendingBeforeRun.pending?.prompt, "/queued-model-work")
        try secondGuest.send(.chatQueue(ChatQueue(id: 53, op: .run)))
        let run = try await result(on: secondGuest, id: 53)
        XCTAssertTrue(run.ok)

        let request = try XCTUnwrap(provider.requests.first)
        XCTAssertEqual(request.model, "durable-model")
        XCTAssertEqual(request.turns.last, .user("/queued-model-work"),
                       "queued prompts are model work, not slash operations")
        XCTAssertTrue(request.system.contains("MODE: plan"), request.system)
        XCTAssertTrue(request.system.contains("Queued Project"), request.system)
        XCTAssertTrue(request.system.contains("SKILL: \(skill)"), request.system)
        try secondGuest.send(.chatQueue(ChatQueue(id: 54, op: .list)))
        let pendingAfterRun = try await queued(on: secondGuest, id: 54)
        XCTAssertNil(pendingAfterRun.pending)
    }

    func testNOWQuestionAnswerIsSingleUseAndSubmissionDoesNotRepeat() async throws {
        let call = ChatToolCall(id: "shade", name: "chat_ask_user",
            argumentsJSON: #"{"question":"Choose a color","choices":["Red","Blue"]}"#)
        installChat(script: [[.finished(.toolUse([call]))], [.textDelta("ok"), .finished(.endTurn)]])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        var request = ChatSend(questions: true, submission: "ink-1", id: 70, ref: ref,
                               mode: "build", prompt: "Choose")
        try guest.send(.chatSend(request))
        func pending() -> ChatStatus? {
            guest.received.compactMap { frame -> ChatStatus? in
                if case .chatStatus(let row) = frame, row.question != nil { return row }
                return nil
            }.first
        }
        try await waitUntil("guest question") { pending() != nil }
        let token = try XCTUnwrap(pending()?.allowRef)
        try guest.send(.chatOpen(ChatOpen(answer: "2", id: 71, ref: token)))
        let accepted = try await result(on: guest, id: 71)
        XCTAssertTrue(accepted.ok)
        _ = try await result(on: guest, id: 70)
        try guest.send(.chatOpen(ChatOpen(answer: "1", id: 72, ref: token)))
        let repeated = try await result(on: guest, id: 72)
        XCTAssertFalse(repeated.ok)
        request.id = 73
        try guest.send(.chatSend(request))
        let duplicate = try await result(on: guest, id: 73)
        XCTAssertEqual(duplicate.code, "busy")
        XCTAssertEqual(provider.requests.count, 2)
    }

    func testNOWRejoinsAfterExitAndStopsOriginalProvider() async throws {
        installChat(script: [], hangsWhenDry: true)
        let first = try await connectedGuest()
        let ref = try await mintedRef(on: first)
        try first.send(.chatSend(ChatSend(id: 71, ref: ref, prompt: "Run a build")))
        try await waitUntil("provider began") { self.provider.requests.count == 1 }
        first.connection.cancel()
        try await waitUntil("guest exited") { self.listener.activeKey == nil }
        let second = try await connectedGuest()
        try second.send(.chatChats(ChatChats(id: 72, navigator: "now")))
        let list = try await roster(on: second, id: 72)
        let running = try XCTUnwrap(list.chats.first { $0.activity == "running" })
        try second.send(.chatOpen(ChatOpen(id: 74, ref: running.ref, background: true)))
        let joined = try await result(on: second, id: 74)
        XCTAssertEqual(joined.runningID, 71)
        XCTAssertTrue(joined.rows?.contains { $0.text == "Run a build" } == true)
        try second.send(.chatCancel(ChatCancel(id: 71)))
        let stopped = try await result(on: second, id: 71)
        XCTAssertEqual(stopped.code, "cancelled")
        XCTAssertEqual(provider.requests.count, 1)
    }

    func testBrowseAndRejoinRunningNOWChat() async throws {
        installChat(script: [], hangsWhenDry: true)
        let other = try XCTUnwrap(store).createChat(title: "Another chat")
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        try guest.send(.chatSend(ChatSend(id: 71, ref: ref, prompt: "Run a build")))
        try await waitUntil("began") { self.provider.requests.count == 1 }
        try guest.send(.chatChats(ChatChats(id: 72)))
        let list = try await roster(on: guest, id: 72)
        let running = try XCTUnwrap(list.chats.first { $0.current == true })
        let away = try XCTUnwrap(list.chats.first { $0.label == other.title })
        try guest.send(.chatOpen(ChatOpen(id: 73, ref: away.ref, background: true)))
        let switched = try await result(on: guest, id: 73)
        XCTAssertTrue(switched.ok)
        try guest.send(.chatOpen(ChatOpen(id: 74, ref: running.ref, background: true)))
        let joined = try await result(on: guest, id: 74)
        XCTAssertEqual(joined.runningID, 71)
        XCTAssertTrue(joined.rows?.contains { $0.text == "Run a build" } == true)
        try guest.send(.chatCancel(ChatCancel(id: 71)))
        _ = try await result(on: guest, id: 71)
    }

    func testBusyQueuedRunRefusesWithoutConsumingPendingPrompt() async throws {
        installChat(script: [], hangsWhenDry: true)
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        try guest.send(.chatSend(ChatSend(
            id: 55, ref: ref, prompt: "keep running")))
        try await waitUntil("first turn streaming") {
            self.provider.requests.count == 1
        }
        try guest.send(.chatQueue(ChatQueue(
            id: 56, op: .replace, prompt: "run me later", ref: ref)))
        _ = try await queued(on: guest, id: 56)

        try guest.send(.chatQueue(ChatQueue(id: 57, op: .run)))
        let busy = try await result(on: guest, id: 57)
        XCTAssertEqual(busy.code, "busy")
        try guest.send(.chatQueue(ChatQueue(id: 58, op: .list)))
        let stillPending = try await queued(on: guest, id: 58)
        XCTAssertEqual(stillPending.pending?.prompt, "run me later")

        try guest.send(.chatCancel(ChatCancel(id: 55)))
        _ = try await result(on: guest, id: 55)
    }

    /// The regression this slice answers: a guest conversation used to
    /// live in a dictionary and die with the link.
    func testAGuestTurnIsSavedAndListedWithItsOrigin() async throws {
        installChat(script: [[.textDelta("hello back"), .finished(.endTurn)]])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)

        try guest.send(.chatSend(ChatSend(
            id: 50, ref: ref, prompt: "hello from the classic Mac")))
        _ = try await result(on: guest, id: 50)

        try guest.send(.chatChats(ChatChats(id: 51)))
        let roster = try await roster(on: guest, id: 51)
        XCTAssertEqual(roster.chats.count, 1)
        let row = try XCTUnwrap(roster.chats.first)
        XCTAssertEqual(row.origin, "guest")
        XCTAssertEqual(row.current, true)
        XCTAssertEqual(row.label, "hello from the classic Mac")
        // Metadata only: not one byte of what was said.
        let encoded = try ControlMessageCodec.encode(.chatRoster(roster))
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self)
            .contains("hello back"))
    }

    func testStorelessFallbackRetainsAcceptedConversationInMemory()
        async throws {
        installChat(
            script: [
                [.textDelta("first answer"), .finished(.endTurn)],
                [.textDelta("second answer"), .finished(.endTurn)],
            ],
            saved: false)
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)

        try guest.send(.chatSend(ChatSend(id: 7, ref: ref, prompt: "first")))
        _ = try await result(on: guest, id: 7)
        try guest.send(.chatSend(ChatSend(id: 8, ref: ref, prompt: "second")))
        _ = try await result(on: guest, id: 8)

        XCTAssertEqual(provider.requests.count, 2)
        XCTAssertEqual(provider.requests[1].turns.compactMap { turn in
            guard turn.role == .user,
                  case .text(let text) = turn.content.first else { return nil }
            return text
        }, ["first", "second"])
    }

    /// A chat typed at the modern Mac is listed to the guest — the
    /// widening decided 2026-08-18 — and it is marked as such.
    func testAHostChatIsListedToTheGuestAndSaysWhereItWasTyped() async throws {
        installChat(script: [])
        let store = try XCTUnwrap(store)
        _ = try store.createChat(title: "typed upstairs", origin: .host)
        let guest = try await connectedGuest()

        try guest.send(.chatChats(ChatChats(id: 60)))
        let roster = try await roster(on: guest, id: 60)

        XCTAssertEqual(roster.chats.map(\.origin), ["host"])
        XCTAssertEqual(roster.chats.first?.label, "typed upstairs")
    }

    /// Opening pushes NOTHING; history pages from the end.
    func testLiveCodexDirectoryAndContinuationOverWire() async throws {
        guard let id = ProcessInfo.processInfo.environment["NOW_CODEX_FIXTURE"],
              let root = ProcessInfo.processInfo.environment["NOW_CODEX_FIXTURE_DIR"]
        else { throw XCTSkip("Requires an isolated local Codex thread") }
        installChat(script: [])
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        let target = try await chatService.reader.lookup(id)
        guard target.cwd == root else { return XCTFail("Wrong fixture") }
        defer { chatService.revoke() }
        chatService.allowLibrary(key)
        try guest.send(.chatChats(ChatChats(id: 1)))
        let home = try await roster(on: guest, id: 1)
        let directory = try XCTUnwrap(home.chats.first { $0.origin == "browse" })
        try guest.send(.chatOpen(ChatOpen(id: 2, ref: directory.ref)))
        let listed = try await result(on: guest, id: 2)
        XCTAssertTrue(listed.ok)
        try guest.send(.chatChats(ChatChats(id: 3)))
        let page = try await roster(on: guest, id: 3)
        XCTAssertTrue(page.chats.contains { $0.origin == "codex" })
        let ref = try XCTUnwrap(page.chats.first { chatService.handoff?.resolve($0.ref) == target }?.ref)
        try guest.send(.chatOpen(ChatOpen(id: 4, ref: ref)))
        let opened = try await result(on: guest, id: 4)
        XCTAssertTrue(opened.ok)
        try guest.send(.chatHistory(ChatHistory(id: 5)))
        let history = try await transcriptPage(on: guest, id: 5)
        XCTAssertTrue(history.rows.contains { $0.text.contains("BLUEBIRD") })
        try guest.send(.chatSend(ChatSend(id: 6, ref: ref, mode: "build",
            prompt: "Reply with the remembered code only. No tools.")))
        try await waitUntil("Codex reply", timeout: 90) {
            guest.received.contains { if case .chatResult(let r) = $0 { return r.id == 6 }; return false }
        }
        let finished = try await result(on: guest, id: 6)
        XCTAssertTrue(finished.ok)
        let answer = guest.received.compactMap { frame -> String? in
            if case .chatDelta(let delta) = frame { return delta.text }
            return nil
        }.joined()
        XCTAssertTrue(answer.contains("BLUEBIRD"))
        XCTAssertTrue(try XCTUnwrap(store).list().isEmpty)
        await chatService.reader.stopServer()
    }

    func testLiveDesktopOwnerReceivesApprovedTurn() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let id = env["NOW_CODEX_FIXTURE"], let root = env["NOW_CODEX_FIXTURE_DIR"],
              let binary = env["NOW_CODEX_OWNER_BIN"] else { throw XCTSkip("Requires isolated writer fixture") }
        let reader = CodexAppServerClient(projectsEnabled: true)
        let models = try await reader.models()
        installChat(script: [], reader: reader, models: ["codex": models])
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        let target = try await chatService.reader.lookup(id)
        guard target.cwd == root else { return XCTFail("Wrong fixture") }
        let owner = CodexAppServerClient(transport: SystemCodexAppServerTransport(
            executable: URL(fileURLWithPath: binary), arguments: ["app-server", "--stdio"]))
        defer { Task { await owner.stopServer() } }
        _ = try await owner.request(method: "thread/resume", params: [
            "threadId": id, "excludeTurns": true, "approvalPolicy": "never", "sandbox": "read-only"
        ])
        chatService.allowLibrary(key)
        defer { chatService.revoke() }
        let library = try XCTUnwrap(chatService.handoff)
        try await library.navigate("browse", reader: chatService.reader)
        let ref = try XCTUnwrap(library.listing?.first { library.resolve($0.ref) == target }?.ref)
        try guest.send(.chatOpen(ChatOpen(id: 10, ref: ref)))
        let opened = try await result(on: guest, id: 10)
        XCTAssertTrue(opened.ok)
        let settings = try await chatService.reader.settings(target)
        XCTAssertEqual(settings?.desktop, true)
        let expected = try XCTUnwrap(models.first { $0.modelID == settings?.model })
        var rows: [ChatCatalogModel] = []
        repeat {
            let page = try await modelsPage(on: guest, provider: "codex", cursor: rows.count, id: 100 + rows.count)
            let batch = try XCTUnwrap(page.models)
            rows += batch
            if page.more != true || batch.isEmpty { break }
        } while rows.count < models.count
        XCTAssertEqual(rows.count, models.count)
        let selected = rows.filter { $0.selected == true }
        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first?.desktop, true)
        XCTAssertEqual(selected.first?.label, expected.displayName)
        XCTAssertEqual(selected.first?.effort, settings?.effort)
        XCTAssertEqual(selected.first?.efforts, expected.efforts.joined(separator: ","))
        for sendID in [11, 13] {
            try guest.send(.chatSend(ChatSend(id: sendID, ref: ref, mode: "build",
                prompt: "Reply only OWNER_OK. No tools.")))
            func approval() -> ChatStatus? {
                guest.received.compactMap { frame -> ChatStatus? in
                    guard case .chatStatus(let row) = frame, row.id == sendID, row.approval != nil else { return nil }
                    return row
                }.first
            }
            try await waitUntil("owner confirmation", timeout: 15) { approval() != nil }
            let review = try XCTUnwrap(approval())
            let choice = try XCTUnwrap(sendID == 11 ? review.denyRef : review.allowRef)
            try guest.send(.chatOpen(ChatOpen(id: sendID + 1, ref: choice, background: true)))
            try await waitUntil("desktop reply", timeout: 90) {
                guest.received.contains { if case .chatResult(let r) = $0 { return r.id == sendID }; return false }
            }
            let answer = try await result(on: guest, id: sendID)
            if sendID == 11 { XCTAssertEqual(answer.notSubmitted, true) }
            else { XCTAssertTrue(answer.ok, answer.message ?? "") }
        }
        let replies = guest.received.compactMap { frame -> String? in
            if case .chatDelta(let delta) = frame { return delta.text }
            return nil
        }
        XCTAssertEqual(replies.joined(), "OWNER_OK")
        await chatService.reader.stopServer()
    }

    func testCodexPreflightReturnsDraftWithoutClaimingContention() async throws {
        let target = CodexTarget(id: UUID().uuidString, cwd: "/tmp/fixture")
        installChat(script: [], reader: directoryReader(target), openWorkspace: { _, _, _, _, _ in
            throw CodexNotSubmitted(reason: "Not sent. Check the workspace.")
        })
        let guest = try await connectedGuest()
        chatService.allowLibrary(try XCTUnwrap(listener.guests.first?.key))
        defer { chatService.revoke() }
        try guest.send(.chatChats(ChatChats(id: 1)))
        _ = try await roster(on: guest, id: 1)
        try await chatService.handoff?.navigate("browse", reader: chatService.reader)
        let thread = try XCTUnwrap(chatService.handoff?.listing?.first { $0.origin == "codex" })
        try guest.send(.chatOpen(ChatOpen(id: 2, ref: thread.ref, background: true)))
        let opened = try await result(on: guest, id: 2)
        XCTAssertTrue(opened.ok)
        try guest.send(.chatSend(ChatSend(id: 3, ref: thread.ref, mode: "build", prompt: "test")))
        let refusal = try await result(on: guest, id: 3)
        XCTAssertEqual(refusal.code, "provider-error")
        XCTAssertEqual(refusal.notSubmitted, true)
        XCTAssertEqual(refusal.message, "Not sent. Check the workspace.")
    }

    func testCodexCompletesWhileGuestIsGone() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let thread = CodexTarget(id: UUID().uuidString, cwd: "/kit")
        let (stream, output) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        defer { output.finish() }
        installChat(script: [], permissions: defaults, openWorkspace: { _, _, _, _, _ in
            .init(events: stream, stop: {})
        })
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.activeKey)
        chatService.allowLibrary(key)
        let ref = try XCTUnwrap(chatService.handoff).register(thread)
        try guest.send(.chatOpen(ChatOpen(id: 1, ref: ref, background: true)))
        _ = try await result(on: guest, id: 1)
        try guest.send(.chatSend(ChatSend(submission: "stay-1", id: 2, ref: ref, mode: "build", prompt: "Work")))
        output.yield(.textDelta("started"))
        try await waitUntil("provider started") {
            guest.received.contains { if case .chatDelta = $0 { return true }; return false }
        }
        guest.connection.cancel()
        try await waitUntil("guest gone") { self.chatService.handoff == nil }
        output.yield(.textDelta("done"))
        output.yield(.finished(.endTurn))
        output.finish()
        try await waitUntil("host recorded completion while offline") {
            ChatReceipts(defaults: defaults).latest(on: key.machine.slug,
                conversation: "codex/" + thread.id) == .completed
        }
    }

    func testCodexRejoinsCreatedThreadAfterExit() async throws {
        let thread = CodexTarget(id: UUID().uuidString, cwd: "/kit")
        let (stream, output) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        defer { output.finish() }
        var starts = 0
        var pending: CodexReview?
        installChat(script: [], openWorkspace: { _, _, _, _, review in
            starts += 1
            pending = review
            return .init(events: stream, stop: { output.finish() }, createdThreadID: thread.id)
        })
        let first = try await connectedGuest()
        let key = try XCTUnwrap(listener.activeKey)
        chatService.allowLibrary(key)
        defer { chatService.revoke() }
        let draft = CodexTarget(id: UUID().uuidString, cwd: thread.cwd, newProject: "sample")
        let ref = try XCTUnwrap(chatService.handoff).register(draft)
        try first.send(.chatOpen(ChatOpen(id: 1, ref: ref, background: true)))
        _ = try await result(on: first, id: 1)
        try first.send(.chatSend(ChatSend(id: 42, ref: ref, mode: "build", prompt: "Build")))
        output.yield(.textDelta("before"))
        try await waitUntil("live delta") {
            first.received.contains { if case .chatDelta = $0 { return true }; return false }
        }
        let review = try XCTUnwrap(pending)
        let decision = Task { await review.ask("Run command?") }
        func approval(_ guest: FakeGuest) -> String? {
            guest.received.compactMap {
                if case .chatStatus(let status) = $0 { return status.allowRef }
                return nil
            }.last
        }
        try await waitUntil("initial approval") { approval(first) != nil }
        let stale = try XCTUnwrap(approval(first))
        first.connection.cancel()
        try await waitUntil("library detached") { self.chatService.handoff == nil }
        output.yield(.textDelta(" offline"))
        let second = try await connectedGuest()
        try second.send(.chatChats(ChatChats(id: 3)))
        _ = try await roster(on: second, id: 3)
        let fresh = try XCTUnwrap(chatService.handoff).register(thread)
        try second.send(.chatOpen(ChatOpen(id: 4, ref: fresh, background: true)))
        let joined = try await result(on: second, id: 4)
        XCTAssertEqual(joined.runningID, 42)
        XCTAssertEqual(joined.rows?.map(\.text), ["Build", "before offline"])
        guard joined.runningID == 42 else { return }
        try await waitUntil("approval on replacement session") { approval(second) != nil }
        XCTAssertNotEqual(approval(second), stale)
        try second.send(.chatOpen(ChatOpen(id: 5, ref: stale, background: true)))
        let rejected = try await result(on: second, id: 5)
        XCTAssertFalse(rejected.ok)
        XCTAssertTrue(review.awaitingDecision)
        try second.send(.chatCancel(ChatCancel(id: 42)))
        let end = try await result(on: second, id: 42)
        XCTAssertFalse(end.ok)
        let allowed = await decision.value
        XCTAssertFalse(allowed)
        XCTAssertEqual(starts, 1)
    }

    func testCodexSwitchParksAndReattachesOnlyTheOriginalStream() async throws {
        let target = CodexTarget(id: UUID().uuidString, cwd: "/tmp/fixture")
        let (stream, output) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        defer { output.finish() }
        installChat(script: [], reader: directoryReader(target), openWorkspace: { _, selected, input, mode, _ in
            XCTAssertEqual(selected, target)
            XCTAssertEqual(input.model, "chosen")
            XCTAssertEqual(input.effort, "high")
            XCTAssertEqual(mode, .auto)
            return .init(events: stream, stop: {}, followUp: AgentFollowUp(action: .steer) { text in
                output.yield(.textDelta("Got " + text))
            })
        }, models: ["codex": [ChatModel(providerID: "codex", modelID: "chosen", displayName: "Chosen")]])
        let saved = try XCTUnwrap(store)
        _ = try saved.createChat(title: "Other", origin: .host)
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        chatService.allowLibrary(key)
        defer { chatService.revoke() }
        try guest.send(.chatChats(ChatChats(id: 1)))
        let list = try await roster(on: guest, id: 1)
        try await chatService.handoff?.navigate("browse", reader: chatService.reader)
        let first = try XCTUnwrap(chatService.handoff?.listing?.first { $0.origin == "codex" })
        let second = try XCTUnwrap(list.chats.first { $0.label == "Other" })
        func open(_ id: Int, _ ref: String, background: Bool = true) async throws -> ChatResult {
            try guest.send(.chatOpen(ChatOpen(id: id, ref: ref, background: background)))
            return try await result(on: guest, id: id)
        }
        let original = try await open(2, first.ref)
        XCTAssertTrue(original.ok)
        try guest.send(.chatSend(ChatSend(modelRef: "stale", id: 20, ref: first.ref, mode: "build", prompt: "No")))
        let refusedModel = try await result(on: guest, id: 20)
        XCTAssertEqual(refusedModel.notSubmitted, true)
        let catalog = try await modelsPage(on: guest, provider: "codex", id: 21)
        let model = try XCTUnwrap(catalog.models?.first?.ref)
        try guest.send(.chatSend(ChatSend(modelRef: model, codexMode: "Auto", effort: "high", id: 3,
                                          ref: first.ref, mode: "build", prompt: "Build")))
        output.yield(.textDelta("before"))
        try await waitUntil("first delta") {
            guest.received.contains { if case .chatDelta(let d) = $0 { return d.id == 3 }; return false }
        }
        let refused = try await open(4, second.ref, background: false)
        XCTAssertEqual(refused.code, "busy")
        let other = try await open(5, second.ref)
        XCTAssertTrue(other.ok)
        XCTAssertNil(other.runningID)
        output.yield(.textDelta(" while away"))
        try guest.send(.chatSend(ChatSend(followUpTo: 3, followUp: .steer, id: 30,
                                 ref: first.ref, mode: "build", prompt: "parked")))
        let wrong = try await result(on: guest, id: 30)
        XCTAssertFalse(wrong.ok)
        let resumed = try await open(6, first.ref)
        XCTAssertEqual(resumed.runningID, 3)
        XCTAssertEqual(resumed.nextSeq, 1)
        XCTAssertEqual(resumed.rows?.map(\.text), ["Build", "before while away"])
        XCTAssertEqual(resumed.followUp, .steer)
        for id in [31, 32, 33] {
            try guest.send(.chatSend(ChatSend(followUpTo: id == 31 ? 99 : 3, followUp: id == 32 ? .queue : .steer,
                                     id: id, ref: first.ref, mode: "build", prompt: "blue")))
            let receipt = try await result(on: guest, id: id)
            XCTAssertEqual(receipt.ok, id == 33)
        }
        try await waitUntil("steered response") {
            guest.received.contains { if case .chatDelta(let d) = $0 { return d.id == 3 && d.seq == 1 && d.text == "Got blue" }; return false }
        }
        output.yield(.textDelta("after"))
        output.yield(.finished(.endTurn))
        output.finish()
        let finished = try await result(on: guest, id: 3)
        XCTAssertTrue(finished.ok)
        XCTAssertTrue(guest.received.contains {
            if case .chatDelta(let d) = $0 { return d.id == 3 && d.seq == 2 && d.text == "after" }
            return false
        })
    }

    func testCodexConnectRequiresApprovalToReplaceRememberedMachine() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        installChat(script: [], permissions: defaults)
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        let prior = GuestKey(machine: try XCTUnwrap(GuestID("previous-mac")), session: UUID())
        chatService.allowLibrary(prior)
        var decisions: [(Bool) -> Void] = []
        _ = try listener.renameGuestDisplayName(key, to: "Studio G4").get()
        chatService.requestAccess = { _, name, previous, callback in
            XCTAssertEqual(name, "Studio G4")
            XCTAssertEqual(previous, prior.machine.slug)
            decisions.append(callback)
        }
        func sidebar(_ id: Int) async throws -> [ChatRosterRow] {
            try guest.send(.chatChats(ChatChats(id: id, navigator: "codex")))
            return try await roster(on: guest, id: id).chats
        }
        func connect(_ id: Int) async throws {
            try guest.send(.chatOpen(ChatOpen(id: id, ref: "access")))
            let reply = try await result(on: guest, id: id)
            XCTAssertTrue(reply.ok)
        }
        let busy = try await sidebar(1)
        XCTAssertEqual(busy.first?.role, "empty")
        try await connect(2)
        XCTAssertTrue(decisions.isEmpty)
        chatService.sessionClosed(key: prior)
        let offer = try await sidebar(3)
        XCTAssertEqual(offer.map(\.ref), ["access"])
        XCTAssertEqual(offer.first?.label, "Connect to Codex")
        XCTAssertTrue(decisions.isEmpty)
        try await connect(4)
        try await connect(5)
        XCTAssertEqual(decisions.count, 1)
        let waiting = try await sidebar(6)
        XCTAssertEqual(waiting.map(\.ref), ["check"])
        XCTAssertEqual(waiting.first?.label, "Waiting for approval...")
        _ = try await sidebar(60)
        XCTAssertEqual(decisions.count, 1)
        _ = try XCTUnwrap(store).createChat(title: "Saved NOW conversation")
        try guest.send(.chatChats(ChatChats(id: 7, navigator: "now")))
        let saved = try await roster(on: guest, id: 7)
        XCTAssertEqual(saved.chats.map(\.label), ["Saved NOW conversation"])
        try XCTUnwrap(decisions.last)(false)
        XCTAssertEqual(chatService.approvedMachine, prior.machine.slug)
        let retry = try await sidebar(8)
        XCTAssertEqual(retry.map(\.ref), ["access"])
        try await connect(9)
        try XCTUnwrap(decisions.last)(true)
        XCTAssertEqual(chatService.handoff?.key, key)
        XCTAssertEqual(defaults.string(forKey: "Chat.CodexApprovedMachine"), key.machine.slug)
    }

    func testCodexConnectCannotReplaceReattachedLibrary() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        let other = GuestKey(machine: try XCTUnwrap(GuestID("other-mac")), session: UUID())
        chatService.allowLibrary(key)
        chatService.sessionClosed(key: key)
        var decide: ((Bool) -> Void)?
        chatService.requestAccess = { _, _, _, callback in decide = callback }
        chatService.requestLibrary(other, name: "Other Mac")
        try guest.send(.chatChats(ChatChats(id: 1)))
        _ = try await roster(on: guest, id: 1)
        XCTAssertEqual(chatService.handoff?.key, key)
        try XCTUnwrap(decide)(true)
        XCTAssertEqual(chatService.approvedMachine, key.machine.slug)
        XCTAssertEqual(chatService.handoff?.key, key)
        XCTAssertNil(chatService.pendingAccess)
    }

    func testLibraryPermissionRequiresLiveDecisionAndSurvivesRestart() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        installChat(script: [], permissions: defaults)
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        var decide: ((Bool) -> Void)?
        chatService.requestAccess = { _, _, _, callback in decide = callback }
        func open(_ id: Int) async throws {
            try guest.send(.chatOpen(ChatOpen(id: id, ref: "access")))
            let answer = try await result(on: guest, id: id)
            XCTAssertTrue(answer.ok)
        }
        try await open(1)
        chatService.sessionClosed(key: key)
        try XCTUnwrap(decide)(true)
        XCTAssertNil(chatService.approvedMachine)
        try await open(2)
        try XCTUnwrap(decide)(false)
        XCTAssertNil(chatService.approvedMachine)
        try await open(3)
        try XCTUnwrap(decide)(true)
        chatService.sessionClosed(key: key)
        installChat(script: [], permissions: defaults)
        XCTAssertEqual(chatService.approvedMachine, key.machine.slug)
        try guest.send(.chatChats(ChatChats(id: 4)))
        let home = try await roster(on: guest, id: 4)
        XCTAssertEqual(home.chats.prefix(2).map(\.ref), ["browse", "projects"])
        chatService.revoke()
        installChat(script: [], permissions: defaults)
        XCTAssertNil(chatService.approvedMachine)
    }

    func testNewNOWChatReturnsHomeEvenWhenOnlyBrowsing() async throws {
        let reader = directoryReader(CodexTarget(id: "one", cwd: "/kit"))
        installChat(script: [], reader: reader)
        let guest = try await connectedGuest()
        chatService.allowLibrary(try XCTUnwrap(listener.guests.first?.key))
        let library = try XCTUnwrap(chatService.handoff)
        try await library.navigate("browse", reader: reader)
        XCTAssertNil(library.selection)
        try guest.send(.chatReset(ChatReset(id: 1)))
        let reset = try await result(on: guest, id: 1)
        XCTAssertTrue(reset.ok)
        try guest.send(.chatChats(ChatChats(id: 2)))
        let page = try await roster(on: guest, id: 2)
        XCTAssertNil(library.listing)
        XCTAssertTrue(page.chats.contains { $0.origin == "guest" && $0.current == true })
        await reader.stopServer()
    }

    func testDirectoryOverflowPreservesAllActionsOnTheWire() async throws {
        let projects = (0..<9).map { ["id": String($0), "name": "Project " + String($0), "roots": []] as [String: Any] }
        let reader = CodexAppServerClient(transport: ScriptedCodexTransport(responses: [
            "project/list": [["data": projects, "nextCursor": "second"],
                             ["data": projects, "nextCursor": "third"]]
        ]))
        installChat(script: [], reader: reader)
        let guest = try await connectedGuest()
        chatService.allowLibrary(try XCTUnwrap(listener.guests.first?.key))
        let library = try XCTUnwrap(chatService.handoff)
        try await library.navigate("projects", reader: reader)
        try await library.navigate("next", reader: reader)
        try guest.send(.chatChats(ChatChats(id: 1)))
        let first = try await roster(on: guest, id: 1)
        XCTAssertTrue(first.more)
        XCTAssertEqual(first.chats.count, ChatWireService.rosterRows)
        try guest.send(.chatChats(ChatChats(id: 2, cursor: first.chats.count)))
        let second = try await roster(on: guest, id: 2)
        XCTAssertFalse(second.more)
        XCTAssertEqual(second.chats.map(\.ref), ["next"])
        XCTAssertEqual(first.chats + second.chats, library.listing)
        await reader.stopServer()
    }

    func testBothDirectoriesOfferProjectScopedCreation() async throws {
        for start in ["browse", "projects"] {
            let page: [String: Any] = ["data": [
                ["id": "kit", "name": "Kit", "roots": [["path": "/kit"]]],
                ["id": "multi", "name": "Multi", "roots": [["path": "/a"], ["path": "/b"]]]
            ]]
            let reader = CodexAppServerClient(transport: ScriptedCodexTransport(responses: [
                "thread/list": [["data": []]], "project/list": [page, page]
            ]))
            let library = CodexLibrary(key: GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID()))
            try await library.navigate(start, reader: reader)
            let create = try XCTUnwrap(library.listing?.first { $0.label == "New Codex thread..." })
            try await library.navigate(create.ref, reader: reader)
            let choices = try XCTUnwrap(library.listing?.filter { $0.origin == "codex" })
            XCTAssertEqual(choices.map(\.label), ["New in Kit"])
            let draft = try XCTUnwrap(choices.first)
            XCTAssertTrue(library.select(draft.ref))
            XCTAssertEqual(library.selection?.newProject, "kit")
            XCTAssertEqual(library.selection?.cwd, "/kit")
            await reader.stopServer()
        }
    }

    func testDesktopAttachmentCannotFollowAReplacementGrant() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        defer { guest.connection.cancel() }
        let key = try XCTUnwrap(listener.activeKey)
        chatService.allowLibrary(key)
        let original = try XCTUnwrap(chatService.handoff)
        let review = CodexReview(request: 10, hasLibraryGrant: { self.chatService.handoff === original }) { _ in
            XCTFail("A handoff should never prompt")
        }
        XCTAssertTrue(review.canAttachToDesktop)
        chatService.sessionClosed(key: key)
        chatService.allowLibrary(GuestKey(machine: key.machine, session: UUID()))
        let reader = CodexAppServerClient(transport: ScriptedCodexTransport(responses: [
            "thread/read": [["thread": ["id": "one", "cwd": "/kit"]]]
        ]))
        do {
            try await CodexWorkspace.validateDesktopAttachment(reader: reader,
                target: CodexTarget(id: "one", cwd: "/kit"), review: review)
            XCTFail("The old turn inherited a new session's grant")
        } catch is CodexNotSubmitted {}
        await reader.stopServer()
    }

    func testLibraryGrantAttachesDesktopAcrossThreadsAndReconnectWithoutApprovingActions() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var commandsReviewed = 0
        let transport = ScriptedCodexTransport(responses: [
            "thread/read": [10, 20, 30].map { ["thread": ["id": String($0), "cwd": "/kit"]] }
        ])
        let reader = CodexAppServerClient(transport: transport)
        let open: CodexWorkspace.Open = { client, target, _, _, review in
            try await CodexWorkspace.validateDesktopAttachment(reader: client, target: target, review: review)
            commandsReviewed += 1
            let approved = await review.ask("Run command?")
            XCTAssertFalse(approved)
            return .init(events: AsyncThrowingStream { $0.yield(.finished(.endTurn)); $0.finish() },
                         stop: {}, createdThreadID: nil)
        }
        installChat(script: [], permissions: defaults, reader: reader, openWorkspace: open)
        var guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        chatService.allowLibrary(key)
        for id in [10, 20, 30] {
            if id == 30 {
                guest.connection.cancel()
                try await waitUntil("first guest disconnected") { self.chatService.handoff == nil }
                installChat(script: [], permissions: defaults, reader: reader, openWorkspace: open)
                guest = try await connectedGuest()
                XCTAssertNotEqual(listener.activeKey, key)
                try guest.send(.chatChats(ChatChats(id: 25)))
                _ = try await roster(on: guest, id: 25)
            }
            let library = try XCTUnwrap(chatService.handoff)
            let ref = library.register(CodexTarget(id: String(id), cwd: "/kit"))
            try guest.send(.chatOpen(ChatOpen(id: id - 1, ref: ref, background: true)))
            let opened = try await result(on: guest, id: id - 1)
            XCTAssertTrue(opened.ok)
            try guest.send(.chatSend(ChatSend(id: id, ref: ref, mode: "build", prompt: "test")))
            func prompts() -> [ChatStatus] {
                guest.received.compactMap {
                    guard case .chatStatus(let row) = $0, row.id == id, row.approval != nil else { return nil }
                    return row
                }
            }
            try await waitUntil("command review") { !prompts().isEmpty }
            XCTAssertEqual(prompts().map(\.approval), ["Run command?"])
            let deny = try XCTUnwrap(prompts().first?.denyRef)
            try guest.send(.chatOpen(ChatOpen(id: id + 1, ref: deny, background: true)))
            _ = try await result(on: guest, id: id)
        }
        XCTAssertEqual(commandsReviewed, 3)
        chatService.revoke()
        XCTAssertNil(chatService.handoff)
        XCTAssertNil(defaults.string(forKey: "Chat.CodexApprovedMachine"))
        await reader.stopServer()
    }

    func testProjectDraftCreatesOnlyOnSendAndContinuesWithSameGuestRef() async throws {
        let transport = ScriptedCodexTransport(responses: [
            "project/list": [["data": [["id": "p", "name": "Kit", "roots": [["path": "/kit"]]]]]],
            "thread/list": [["data": []], ["data": []]],
        ])
        let reader = CodexAppServerClient(transport: transport, projectsEnabled: true)
        var calls = [CodexTarget]()
        installChat(script: [], reader: reader, openWorkspace: { _, selected, input, _, _ in
            calls.append(selected)
            XCTAssertTrue(input.tools.descriptors.contains { $0.name == "now_list_processes" })
            let stream = AsyncThrowingStream<ChatStreamEvent, Error> { sink in
                sink.yield(.textDelta("Done"))
                sink.yield(.finished(.endTurn))
                sink.finish()
            }
            return .init(events: stream, stop: {}, createdThreadID: selected.newProject == nil ? nil : "durable")
        })
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        chatService.allowLibrary(key)
        let library = try XCTUnwrap(chatService.handoff)
        try await library.navigate("projects", reader: reader)
        let kit = try XCTUnwrap(library.listing?.first { $0.label == "Kit" })
        try await library.navigate(kit.ref, reader: reader)
        let draft = try XCTUnwrap(library.listing?.first { $0.origin == "codex" })
        try guest.send(.chatOpen(ChatOpen(id: 1, ref: draft.ref)))
        let opened = try await result(on: guest, id: 1)
        XCTAssertTrue(opened.ok)
        XCTAssertTrue(calls.isEmpty)
        for id in 2...3 {
            try guest.send(.chatSend(ChatSend(id: id, ref: draft.ref, mode: "build", prompt: "Count")))
            let answer = try await result(on: guest, id: id)
            XCTAssertTrue(answer.ok)
        }
        XCTAssertEqual(calls.map(\.newProject), ["p", nil])
        XCTAssertEqual(calls.last?.id, "durable")
        XCTAssertEqual(library.resolve(draft.ref)?.id, "durable")
        XCTAssertEqual(library.listing?.first { $0.ref == draft.ref }?.label, "Count")
        let fresh = try XCTUnwrap(library.listing?.first { $0.label == "New Codex thread" })
        XCTAssertNotEqual(fresh.ref, draft.ref)
        XCTAssertEqual(library.resolve(fresh.ref)?.newProject, "p")
        await reader.stopServer()
    }

    func testProjectCombinesNativeMembershipAndLegacyWorkspace() async throws {
        let transport = ScriptedCodexTransport(responses: [
            "project/list": [["data": [["id": "p", "name": "Tools", "roots": [["path": "/tools"]]]]]],
            "thread/list": [
                ["data": [["id": "a", "cwd": "/other", "projectId": "p", "updatedAt": 2, "name": "Native"]]],
                ["data": [["id": "b", "cwd": "/tools", "updatedAt": 4, "name": "Legacy"],
                          ["id": "c", "cwd": "/tools", "updatedAt": 3, "projectId": "x", "name": "Foreign"]]]
            ]
        ])
        let reader = CodexAppServerClient(transport: transport, projectsEnabled: true)
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        try await library.navigate("projects", reader: reader)
        let ref = try XCTUnwrap(library.listing?.first { $0.label == "Tools" }?.ref)
        try await library.navigate(ref, reader: reader)
        XCTAssertEqual(library.listing?.filter { $0.origin == "codex" }.map(\.label), ["New Codex thread", "Legacy", "Native"])
        let newRef = try XCTUnwrap(library.listing?.first { $0.label == "New Codex thread" }?.ref)
        XCTAssertTrue(library.select(newRef))
        XCTAssertEqual(library.selection?.cwd, "/tools")
        let empty = try await library.page(ChatHistory(id: 42), reader: reader)
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertFalse(library.canNavigate(ref))
        let params = try XCTUnwrap(transport.messages.last?["params"] as? [String: Any])
        XCTAssertTrue(params["projectId"] is NSNull)
        XCTAssertEqual(params["cwd"] as? [String], ["/tools"])
        await reader.stopServer()
    }

    private func directoryReader(_ target: CodexTarget) -> CodexAppServerClient {
        let transport = ScriptedCodexTransport(responses: [
            "thread/list": [["data": [["id": target.id, "cwd": target.cwd, "updatedAt": 12]]]]
        ])
        return CodexAppServerClient(transport: transport)
    }

    func testCodexGrantBindsSessionModeAndRef() async throws {
        let target = CodexTarget(id: UUID().uuidString, cwd: "/tmp/fixture")
        installChat(script: [], reader: directoryReader(target))
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        let other = GuestKey(machine: key.machine, session: UUID())
        chatService.allowLibrary(other)
        try guest.send(.chatChats(ChatChats(id: 1)))
        let denied = try await roster(on: guest, id: 1)
        XCTAssertTrue(denied.chats.isEmpty)
        chatService.sessionClosed(key: other)
        XCTAssertNil(chatService.handoff)
        try guest.send(.chatChats(ChatChats(id: 2)))
        let granted = try await roster(on: guest, id: 2)
        XCTAssertEqual(granted.chats.map(\.ref), ["browse", "projects"])
        try await chatService.handoff?.navigate("browse", reader: chatService.reader)
        let ref = try XCTUnwrap(chatService.handoff?.listing?.first { $0.origin == "codex" }?.ref)
        try guest.send(.chatOpen(ChatOpen(id: 3, ref: ref)))
        let opened = try await result(on: guest, id: 3)
        XCTAssertTrue(opened.ok)
        try guest.send(.chatSend(ChatSend(id: 4, ref: ref, mode: "chat", prompt: "no")))
        let refused = try await result(on: guest, id: 4)
        XCTAssertEqual(refused.code, "unknown-model")
        chatService.revoke()
        try guest.send(.chatSend(ChatSend(id: 5, ref: ref, mode: "build", prompt: "no")))
        let stale = try await result(on: guest, id: 5)
        XCTAssertEqual(stale.code, "unknown-model")
        XCTAssertTrue(try XCTUnwrap(store).list().isEmpty)
    }

    func testRestoreOffersSavedNOWConversationOnlyOnFirstRestorePage() async throws {
        let suite = "NOWRecovery-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        installChat(script: [], permissions: defaults)
        let store = try XCTUnwrap(store)
        let chat = try store.createChat(title: "Earlier", origin: .host)
        var transcript = StoredChatTranscript()
        transcript.rows.append(StoredChatRow(kind: .model, text: "saved reply", toolName: nil, toolOK: nil))
        _ = try store.saveTranscript(transcript, for: chat.id)
        let first = try await connectedGuest()
        try first.send(.chatChats(ChatChats(id: 51, navigator: "now")))
        let page = try await roster(on: first, id: 51)
        try first.send(.chatOpen(ChatOpen(id: 52, ref: try XCTUnwrap(page.chats.first?.ref))))
        _ = try await result(on: first, id: 52)
        try first.send(.chatHistory(ChatHistory(id: 53, since: "")))
        let before = try await transcriptPage(on: first, id: 53)
        XCTAssertNotNil(before.anchor)
        first.connection.cancel()
        try await waitUntil("guest disconnected") {
            if case .listening = self.listener.state { return true }
            return false
        }
        for index in 1...15 {
            _ = try store.createChat(title: "Later", origin: .host, now: Date().addingTimeInterval(Double(index)))
        }
        let second = try await connectedGuest()
        try second.send(.chatChats(ChatChats(id: 54, navigator: "restore")))
        let restored = try await roster(on: second, id: 54)
        XCTAssertEqual(restored.navigator, "now")
        XCTAssertFalse(restored.chats.contains { $0.label == "Earlier" })
        try second.send(.chatOpen(ChatOpen(id: 55, ref: try XCTUnwrap(restored.resumeRef))))
        _ = try await result(on: second, id: 55)
        try second.send(.chatHistory(ChatHistory(id: 56, since: "")))
        let after = try await transcriptPage(on: second, id: 56)
        XCTAssertEqual(before.anchor, after.anchor)
        XCTAssertEqual(after.rows.last?.text, "saved reply")
        try second.send(.chatChats(ChatChats(id: 57, navigator: "now")))
        let refreshed = try await roster(on: second, id: 57)
        XCTAssertNil(refreshed.resumeRef)
    }

    func testOpeningAChatSendsNoTranscriptAndHistoryPagesFromTheEnd()
        async throws {
        installChat(script: [])
        let store = try XCTUnwrap(store)
        let saved = try store.createChat(title: "long one", origin: .host)
        var transcript = StoredChatTranscript()
        for index in 0..<60 {
            transcript.rows.append(StoredChatRow(
                kind: index.isMultiple(of: 2) ? .person : .model,
                text: "line \(index)", toolName: nil, toolOK: nil))
        }
        _ = try store.saveTranscript(transcript, for: saved.id)
        let guest = try await connectedGuest()
        try guest.send(.chatChats(ChatChats(id: 70)))
        let roster = try await roster(on: guest, id: 70)
        let ref = try XCTUnwrap(roster.chats.first?.ref)

        try guest.send(.chatOpen(ChatOpen(id: 71, ref: ref)))
        let opened = try await result(on: guest, id: 71)
        XCTAssertTrue(opened.ok)
        XCTAssertFalse(
            guest.received.contains { if case .chatTranscript = $0 {
                return true } else { return false } },
            "an open pushed a transcript nobody asked for")

        try guest.send(.chatHistory(ChatHistory(id: 72)))
        let first = try await transcriptPage(on: guest, id: 72)
        XCTAssertEqual(first.rows.count, ChatWireService.historyRows)
        XCTAssertEqual(first.rows.last?.text, "line 59",
                       "the newest page comes first")
        XCTAssertTrue(first.more)

        try guest.send(.chatHistory(ChatHistory(
            id: 73, cursor: first.rows.count)))
        let second = try await transcriptPage(on: guest, id: 73)
        XCTAssertEqual(second.rows.last?.text, "line 35")
    }

    /// The question this product exists to ask must not be answered by
    /// a default.
    func testCreatingAProjectWithoutSayingWhereItLivesIsRefused()
        async throws {
        installChat(script: [])
        let guest = try await connectedGuest()

        try guest.send(.chatProject(ChatProject(
            id: 80, op: "create", name: "Beeper")))
        let refused = try await result(on: guest, id: 80)

        XCTAssertFalse(refused.ok)
        XCTAssertTrue(refused.message?.contains("modern") == true,
                      refused.message ?? "no message")
        XCTAssertEqual(try store?.listProjects().count, 0,
                       "a refused create still made a project")
    }

    /// The once-dead seam, wired: a host-home chat create also mints a
    /// real ProjectStore project and associates the chat folder with it.
    func testCreatingAHostProjectMintsAndAssociatesTheStoreProject()
        async throws {
        let minted = ProjectID.mint()
        var asked: [(String, ProjectHome, String?)] = []
        installChat(script: [], mintLinkedProject: { name, home, toolchain in
            asked.append((name, home, toolchain))
            return .success(minted)
        })
        let guest = try await connectedGuest()

        try guest.send(.chatProject(ChatProject(
            id: 85, op: "create", name: "Beeper", home: "host")))
        let made = try await result(on: guest, id: 85)

        XCTAssertTrue(made.ok)
        XCTAssertTrue(made.message?.contains("created") == true,
                      made.message ?? "no message")
        XCTAssertEqual(asked.map(\.0), ["Beeper"])
        XCTAssertEqual(asked.map(\.1), [.host])
        XCTAssertEqual(asked.map(\.2), [nil],
                       "the wire carries home only; the toolchain "
                           + "defaults in ProjectGround")
        let record = try XCTUnwrap(try store?.listProjects().first)
        XCTAssertEqual(record.linkedProjectID, minted,
                       "the chat folder was not associated with the "
                           + "minted project")
    }

    /// A refused mint still files the chat folder — it is not worthless
    /// without a store project — and the answer says why the code half
    /// was refused.
    func testARefusedMintStillCreatesTheChatFolderAndSaysWhy()
        async throws {
        installChat(script: [], mintLinkedProject: { _, _, _ in
            .failure(.storeRefused("the disk said no"))
        })
        let guest = try await connectedGuest()

        try guest.send(.chatProject(ChatProject(
            id: 86, op: "create", name: "Beeper", home: "host")))
        let made = try await result(on: guest, id: 86)

        XCTAssertTrue(made.ok, "the chat folder half still succeeded")
        XCTAssertTrue(made.message?.contains("the disk said no") == true,
                      made.message ?? "no message")
        let record = try XCTUnwrap(try store?.listProjects().first)
        XCTAssertNil(record.linkedProjectID)
        XCTAssertEqual(record.name, "Beeper")
    }

    /// A guest home reaches the same minting authority and comes back
    /// as the import-path story, with the folder still filed.
    func testAGuestHomeCreateCarriesTheImportPathStory() async throws {
        installChat(script: [], mintLinkedProject: { _, home, _ in
            home == .guest
                ? .failure(.guestHome)
                : .failure(.storeRefused("unexpected home"))
        })
        let guest = try await connectedGuest()

        try guest.send(.chatProject(ChatProject(
            id: 87, op: "create", name: "Beeper", home: "guest")))
        let made = try await result(on: guest, id: 87)

        XCTAssertTrue(made.ok)
        XCTAssertTrue(made.message?.contains("import") == true,
                      made.message ?? "no message")
        let record = try XCTUnwrap(try store?.listProjects().first)
        XCTAssertNil(record.linkedProjectID)
        XCTAssertEqual(record.intendedHome, .guest)
    }

    func testPersistentGuestGrantIsSeparateFromItsAliasAndProfileRecovery() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        installChat(script: [], permissions: defaults)
        let machine = try XCTUnwrap(GuestID("mac"))
        let fresh = GuestKey(machine: machine, session: UUID(), machineUUID: UUID())
        let temporary = GuestKey(machine: machine, session: UUID(), temporary: true)
        chatService.allowLibrary(temporary)
        XCTAssertNil(chatService.approvedMachine)
        chatService.allowLibrary(fresh)
        XCTAssertEqual(chatService.approvedMachine, fresh.storageID)
        XCTAssertNotEqual(chatService.approvedMachine, machine.slug)
        defaults.set("codex", forKey: "Chat.navigator.mac")
        let draft = ChatRecovery(defaults: defaults, machine: "mac").anchor("codex/example")
        chatService.restoreProfile(from: "mac", to: fresh.storageID)
        XCTAssertEqual(ChatRecovery(defaults: defaults, machine: fresh.storageID).anchor("codex/example"), draft)
        XCTAssertNil(chatService.approvedMachine)
        XCTAssertNil(defaults.string(forKey: "Chat.CodexApprovedMachine"))
        XCTAssertEqual(defaults.string(forKey: "Chat.navigator." + fresh.storageID), "codex")
    }

    func testIdleDesktopRouteChangesFollowOnlyTheOptedInGrant() async throws {
        try await checkDesktopChanges(watch: true)
    }

    func testLegacySidebarGetsNoDesktopEvents() async throws {
        try await checkDesktopChanges(watch: nil)
    }

    private func checkDesktopChanges(watch: Bool?) async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("paired", forKey: "Chat.CodexLiveDesktop")
        let transport = ScriptedCodexTransport(responses: [
            "project/list": [["data": []]], "threadSection/list": [["data": []]],
            "thread/list": [["data": []]]
        ])
        installChat(script: [], permissions: defaults,
                    reader: CodexAppServerClient(transport: transport, projectsEnabled: true))
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        chatService.allowLibrary(key)
        try guest.send(.chatChats(ChatChats(id: 1, navigator: "codex", watchDesktop: watch)))
        let initial = try await roster(on: guest, id: 1)
        XCTAssertEqual(initial.desktopMode, .reconnect)
        func updates() -> [ChatDesktopMode] {
            guest.received.compactMap {
                if case .chatDesktop(let change) = $0 { return change.desktopMode }
                return nil
            }
        }
        XCTAssertEqual(updates(), [])
        chatService.setLiveDesktop(false, for: key)
        chatService.setLiveDesktop(false, for: key)
        chatService.revoke()
        chatService.allowLibrary(key)
        chatService.revoke()
        if watch == true {
            try await waitUntil("idle Desktop updates") { updates().count >= 2 }
        }
        // Drain preceding events before checking for unwanted notifications.
        try guest.send(.chatChats(ChatChats(id: 2, navigator: "now")))
        _ = try await roster(on: guest, id: 2)
        XCTAssertEqual(updates(), watch == true ? [.queue, .revoked] : [])
    }

    func testHarnessProjectDestinationsAreIndependentOfVisibleFolders() async throws {
        let projects = (0..<25).map { i in
            ["id": "folder-\(i)", "name": "Folder \(i)", "roots": [["path": "/fixture"]]] as [String: Any]
        }
        let transport = ScriptedCodexTransport(responses: [
            "project/list": [["data": projects]], "threadSection/list": [["data": []]],
            "thread/list": [["data": []]]
        ])
        let reader = CodexAppServerClient(transport: transport, projectsEnabled: true)
        installChat(script: [], reader: reader)
        let guest = try await connectedGuest()
        let key = try XCTUnwrap(listener.guests.first?.key)
        func page(_ id: Int, _ offset: Int = 0) async throws -> ChatProjectRoster {
            try guest.send(.chatProjects(ChatProjects(id: id, navigator: "codex", cursor: offset)))
            return try await projectRoster(on: guest, id: id)
        }
        let denied = try await page(1)
        XCTAssertTrue(denied.projects.isEmpty)
        chatService.allowLibrary(key)
        try guest.send(.chatChats(ChatChats(id: 2, navigator: "codex", toggle: "projects")))
        let sidebar = try await roster(on: guest, id: 2)
        XCTAssertEqual(sidebar.desktopMode, .queue)
        var rows = [ChatProjectRow]()
        for id in 3...8 {
            let batch = try await page(id, rows.count)
            rows += batch.projects
            if !batch.more { break }
        }
        XCTAssertEqual(rows.count, 26)
        let library = try XCTUnwrap(chatService.handoff)
        let draft = try XCTUnwrap(rows.first?.draft)
        let target = try XCTUnwrap(library.resolve(draft))
        XCTAssertTrue(target.projectlessDraft)
        XCTAssertNil(target.newProject)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.cwd))
        XCTAssertEqual(library.resolve(try XCTUnwrap(rows.last?.draft))?.newProject, "folder-24")
        XCTAssertTrue(library.select(draft))
        library.materialize(target, as: CodexTarget(id: "created", cwd: target.cwd), ref: draft, prompt: "Test")
        let fresh = try await page(9)
        XCTAssertNotEqual(fresh.projects.first?.draft, draft)
        XCTAssertEqual(library.resolve(draft)?.id, "created")
        try guest.send(.chatProjects(ChatProjects(id: 10, navigator: "now")))
        let now = try await projectRoster(on: guest, id: 10)
        XCTAssertTrue(now.projects.isEmpty)
        await reader.stopServer()
    }

    func testExistingCodeProjectLinksOnlyOnSelection() async throws {
        let project = ProjectStatus(projectID: .mint(), name: "Existing", home: .host,
            formatVersion: 1, revision: 1, currentCommit: "", contentDigest: "",
            verifiedGuestDigest: nil, guestState: .notApplicable, activeWorkspaceID: nil)
        installChat(script: [], projectCatalog: { [project] })
        let guest = try await connectedGuest()
        try guest.send(.chatProjects(ChatProjects(id: 1, navigator: "now")))
        let before = try await projectRoster(on: guest, id: 1)
        XCTAssertEqual(before.projects.map(\.label), ["Existing"])
        XCTAssertEqual(try store?.listProjects().count, 0)
        let ref = try XCTUnwrap(before.projects.first?.ref)
        try guest.send(.chatReset(ChatReset(id: 2, project: ref)))
        let answer = try await result(on: guest, id: 2)
        XCTAssertTrue(answer.ok)
        try guest.send(.chatProjects(ChatProjects(id: 3, navigator: "now")))
        let after = try await projectRoster(on: guest, id: 3)
        XCTAssertEqual(after.projects.map(\.ref), [ref])
        XCTAssertEqual(after.projects.first?.current, true)
        XCTAssertEqual(try store?.listProjects().first?.linkedProjectID, project.projectID)
    }

    func testCreatingAProjectFilesTheChatAndRemembersItsHome() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()

        try guest.send(.chatProject(ChatProject(
            id: 81, op: "create", name: "Beeper", home: "guest")))
        let made = try await result(on: guest, id: 81)
        XCTAssertTrue(made.ok)

        try guest.send(.chatProjects(ChatProjects(id: 82)))
        let projects = try await projectRoster(on: guest, id: 82)
        XCTAssertEqual(projects.projects.map(\.label), ["Beeper"])
        XCTAssertEqual(projects.projects.first?.home, "guest")
        XCTAssertEqual(projects.projects.first?.current, true)
        let ref = try XCTUnwrap(projects.projects.first?.ref)
        for (id, destination) in [(83, "none"), (85, ref), (87, "expired")] {
            try guest.send(.chatReset(ChatReset(id: id, project: destination)))
            let answer = try await result(on: guest, id: id)
            XCTAssertEqual(answer.ok, destination != "expired")
            try guest.send(.chatProjects(ChatProjects(id: id + 1, navigator: "now")))
            let listed = try await projectRoster(on: guest, id: id + 1)
            XCTAssertEqual(listed.projects.first?.current == true, destination != "none")
        }
        XCTAssertEqual(try store?.list().count, 3)
    }

    /* The guest's mode popup is a promise, and it can only be honest if
       the reach crosses. Before this, a text-only provider looked
       identical on the wire to one with the whole catalog, and the page
       offered Build for both (metal, 2026-08-19). */
    func testTheProviderCatalogCarriesEachProvidersReach() async throws {
        installChat(script: [], providers: [
            ChatCatalogProvider(
                provider: "fake", label: "Fake", state: "serving",
                detail: nil, tools: "none"),
        ])
        let guest = try await connectedGuest()

        try guest.send(.chatModels(ChatModels(id: 90)))
        try await waitUntil("providers catalog") {
            guest.received.contains {
                if case .chatCatalog(let c) = $0 { return c.id == 90 }
                return false
            }
        }
        guard case .chatCatalog(let catalog)? = guest.received.last(where: {
            if case .chatCatalog(let c) = $0 { return c.id == 90 }
            return false
        }) else { return XCTFail("no catalog") }

        XCTAssertEqual(catalog.providers?.first?.tools, "none")
    }

    /// The spelling the contract uses, from the type the harness reads.
    func testEveryReachHasOneWireSpelling() {
        XCTAssertEqual(ChatModuleModel.wireReach(.harness), "full")
        XCTAssertEqual(
            ChatModuleModel.wireReach(.workspace(summary: "anything")),
            "workspace")
        XCTAssertEqual(ChatModuleModel.wireReach(.none(reason: "why")), "none")
    }

    /* The whole point of the skill lane, from the far end: a person at
       the classic machine types a slash and the model's NEXT turn is
       told the platform rules. Asserted through the real wire because
       the parts each passing proves nothing about the seam. */
    func testASlashLoadsASkillAndNeverBecomesAModelTurn() async throws {
        installChat(script: [[.textDelta("ok"), .finished(.endTurn)]])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        let name = try XCTUnwrap(chatService.installedSkillNames.first)

        try guest.send(.chatSend(ChatSend(
            id: 100, ref: ref, prompt: "/\(name)")))
        let loaded = try await result(on: guest, id: 100)
        XCTAssertTrue(loaded.ok)
        XCTAssertTrue(provider.requests.isEmpty,
                      "a slash command was sent to the model")

        try guest.send(.chatSend(ChatSend(
            id: 101, ref: ref, prompt: "how do I draw a tab?")))
        _ = try await result(on: guest, id: 101)

        let system = try XCTUnwrap(provider.requests.first?.system)
        XCTAssertTrue(system.contains("SKILL: \(name)"), system)
    }

    func testAnUnknownSlashAnswersAndDoesNotReachTheModel() async throws {
        installChat(script: [[.textDelta("ok"), .finished(.endTurn)]])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)

        try guest.send(.chatSend(ChatSend(
            id: 110, ref: ref, prompt: "/carbn")))
        let answered = try await result(on: guest, id: 110)

        XCTAssertTrue(answered.ok)
        XCTAssertTrue(provider.requests.isEmpty)
        let text = guest.received.compactMap { frame -> String? in
            if case .chatDelta(let d) = frame, d.id == 110 { return d.text }
            return nil
        }.joined()
        XCTAssertTrue(text.contains("No skill called /carbn"), text)
    }

    func testARefRidesBackToTheRealModelID() async throws {
        installChat(script: [[
            .textDelta("hey"), .finished(.endTurn),
        ]])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        try guest.send(.chatSend(ChatSend(id: 30, ref: ref, prompt: "hi")))
        let answer = try await result(on: guest, id: 30)
        XCTAssertTrue(answer.ok)
        XCTAssertEqual(provider.requests.first?.model, "m",
                       "the send resolved the ref to the provider's own id")
    }

    func testNoServiceWiredMeansPreFamilySilence() async throws {
        // No installChat: the honest answer to a host that predates
        // the family is nothing at all.
        let guest = try await connectedGuest()
        try guest.send(.chatModels(ChatModels(id: 3)))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(guest.received.contains {
            if case .chatCatalog = $0 { return true }
            if case .chatResult = $0 { return true }
            return false
        })
    }

    // MARK: - A streamed turn

    func testSendStreamsDeltasThenOneTerminalResult() async throws {
        installChat(script: [[
            .textDelta("Hello from"),
            .textDelta(" the model."),
            .finished(.endTurn),
        ]])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        try guest.send(.chatSend(ChatSend(id: 9, ref: ref, prompt: "hi")))
        let result = try await result(on: guest, id: 9)
        XCTAssertTrue(result.ok)
        XCTAssertNil(result.code)

        let deltas = guest.received.compactMap {
            if case .chatDelta(let d) = $0 { return d }
            return nil
        }
        XCTAssertFalse(deltas.isEmpty)
        XCTAssertEqual(deltas.map(\.seq), Array(0..<deltas.count),
                       "seq is 0-based and contiguous")
        XCTAssertEqual(deltas.map(\.text).joined(), "Hello from the model.")
        XCTAssertTrue(deltas.allSatisfy { $0.id == 9 })
        // The provider was asked with the guest's turn and the wire
        // origin's system prompt.
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertTrue(provider.requests[0].system.contains("Plain text only"))
        // The empty status that clears the line arrived by the end.
        XCTAssertTrue(guest.received.contains {
            if case .chatStatus(let s) = $0 { return s.text.isEmpty }
            return false
        })
    }

    func testSecondSendIsBusyAndCancelAnswersTheFirst() async throws {
        installChat(script: [], hangsWhenDry: true)
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        try guest.send(.chatSend(ChatSend(id: 1, ref: ref, prompt: "a")))
        try await waitUntil("first turn streaming") {
            self.provider.requests.count == 1
        }
        try guest.send(.chatSend(ChatSend(id: 2, ref: ref, prompt: "b")))
        let busy = try await result(on: guest, id: 2)
        XCTAssertEqual(busy.code, "busy")

        try guest.send(.chatCancel(ChatCancel(id: 1)))
        let cancelled = try await result(on: guest, id: 1)
        XCTAssertFalse(cancelled.ok)
        XCTAssertEqual(cancelled.code, "cancelled")
        let chat = try XCTUnwrap(store?.list().first)
        let projection = ChatSessionProjection(
            events: try XCTUnwrap(store).loadEvents(chat.id))
        XCTAssertEqual(projection.state, .interrupted)
    }

    func testProviderFailureReopensAsFailedRatherThanFinished() async throws {
        installChat(script: [])
        provider.failure = WireProviderFailure.scripted
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)

        try guest.send(.chatSend(ChatSend(
            id: 5, ref: ref, prompt: "a large answer")))
        let failed = try await result(on: guest, id: 5)

        XCTAssertFalse(failed.ok)
        let chat = try XCTUnwrap(store?.list().first)
        let projection = ChatSessionProjection(
            events: try XCTUnwrap(store).loadEvents(chat.id))
        XCTAssertEqual(projection.state, .failed)
        XCTAssertTrue(projection.settledRows.contains {
            $0.activityState == .failed
        })
    }

    func testListingQueueOnFirstShowDoesNotCreateEmptyChat() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        try guest.send(.chatQueue(ChatQueue(id: 6, op: .list)))
        let reply = try await queued(on: guest, id: 6)
        XCTAssertNil(reply.pending)
        XCTAssertTrue(try XCTUnwrap(store).list().isEmpty)
    }

    func testQueueCreationFailureAnswersInsteadOfTimingOut() async throws {
        installChat(script: [])
        let root = try XCTUnwrap(storeRoot)
        let chats = root.appendingPathComponent("chats")
        try FileManager.default.removeItem(at: chats)
        try Data("not a directory".utf8).write(to: chats)
        let guest = try await connectedGuest()

        try guest.send(.chatQueue(ChatQueue(id: 6, op: .replace, prompt: "save me")))
        let refusal = try await result(on: guest, id: 6)

        XCTAssertFalse(refusal.ok)
        XCTAssertEqual(refusal.code, "provider-error")
    }

    func testCancelForNothingIsAlwaysAnswered() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        try guest.send(.chatCancel(ChatCancel(id: 99)))
        let answer = try await result(on: guest, id: 99)
        XCTAssertEqual(answer.code, "not-running")
    }

    func testOverlongPromptIsRefusedNotTruncated() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        let long = String(repeating: "x", count: ChatWireService.promptCap + 1)
        try guest.send(.chatSend(ChatSend(id: 4, ref: "m1", prompt: long)))
        let answer = try await result(on: guest, id: 4)
        XCTAssertEqual(answer.code, "too-long")
        XCTAssertTrue(provider.requests.isEmpty, "nothing reached a model")
    }

    func testUnknownModelIsAWellFormedRefusal() async throws {
        installChat(script: [])
        let guest = try await connectedGuest()
        // Never minted on this connection - stale from a past life.
        try guest.send(.chatSend(ChatSend(id: 5, ref: "m9", prompt: "hi")))
        let answer = try await result(on: guest, id: 5)
        XCTAssertEqual(answer.code, "unknown-model")
    }

    func testResetForgetsTheConversation() async throws {
        installChat(script: [
            [.textDelta("one"), .finished(.endTurn)],
            [.textDelta("two"), .finished(.endTurn)],
        ])
        let guest = try await connectedGuest()
        let ref = try await mintedRef(on: guest)
        try guest.send(.chatSend(ChatSend(id: 10, ref: ref, prompt: "a")))
        _ = try await result(on: guest, id: 10)
        try guest.send(.chatReset(ChatReset(id: 11)))
        let reset = try await result(on: guest, id: 11)
        XCTAssertTrue(reset.ok)
        try guest.send(.chatSend(ChatSend(id: 12, ref: ref, prompt: "b")))
        _ = try await result(on: guest, id: 12)
        // The second turn started from a blank conversation: one user
        // turn, no history from before the reset.
        XCTAssertEqual(provider.requests.count, 2)
        XCTAssertEqual(provider.requests[1].turns.count, 1)
    }
}

/// Every emitted frame fits the control cap by MEASURED encode, and
/// nothing is lost splitting. Fed hostile text on purpose: escaping is
/// what inflates a frame past a naive byte count.
final class ChatDeltaChunkingTests: XCTestCase {
    func testHostileTextSplitsIntoFittingFramesLosslessly() throws {
        let nasty = String(
            repeating: "quote \" backslash \\ newline \n tab \t bullet - ",
            count: 400)
        let frames = ChatDeltaChunking.frames(id: 3, firstSeq: 5, text: nasty)
        XCTAssertGreaterThan(frames.count, 1)
        for frame in frames {
            let encoded = try ControlMessageCodec.encode(.chatDelta(frame))
            XCTAssertLessThanOrEqual(
                encoded.count, ChatDeltaChunking.controlCap)
        }
        XCTAssertEqual(frames.map(\.text).joined(), nasty)
        XCTAssertEqual(frames.map(\.seq),
                       Array(5..<(5 + frames.count)))
    }

    func testTheCodecDoesNotEscapeSlashes() throws {
        // Foundation writes "/" as "\/" by default; a guest reading a
        // KEY with its non-decoding reader then sends the backslash
        // back (metal, 2026-08-02: "anthropic\\/claude-opus-5").
        let encoded = try ControlMessageCodec.encode(.chatCatalog(
            ChatCatalog(id: 1, provider: "omlx", models: [
                ChatCatalogModel(
                    ref: "m1", label: "qwen/qwen-3.5", detail: nil)
            ], more: false)))
        let text = String(decoding: encoded, as: UTF8.self)
        XCTAssertTrue(text.contains("qwen/qwen-3.5"))
        XCTAssertFalse(text.contains("\\/"))
    }

    func testSmallTextIsOneFrame() {
        let frames = ChatDeltaChunking.frames(id: 1, firstSeq: 0, text: "hi")
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames[0].text, "hi")
    }

    func testEmptyTextEmitsNothing() {
        XCTAssertTrue(
            ChatDeltaChunking.frames(id: 1, firstSeq: 0, text: "").isEmpty)
    }
}

// MARK: - Test doubles

/* The wiring, not the serving: does a host answer a guest's chat asks
   at all without somebody opening a page on this Mac? */
@MainActor
final class ChatServiceWiringTests: XCTestCase {
    func testAHostServesChatWithoutAnybodyOpeningItsPage() {
        let suite = "now.chat-wiring.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        // Not listening: this is about the SERVICE being wired, and a
        // test has no business binding a port to find that out.
        defaults.set(false, forKey: "listenAtLaunch")

        let state = HostAppState(registry: .standard, defaults: defaults)

        /* The invariant, not a fix for anything: module runtimes are
           built lazily, and `chat`'s runtime is also what assigns
           `listener.chatService`. If that ever stops happening during
           construction, every chat.models and chat.chats a classic Mac
           sends is answered with SILENCE — which the contract reserves
           for a host that predates the family, so the guest would be
           told a lie rather than shown an error.

           Written while chasing a guest stuck on "(asking...)" and
           WRONGLY suspected of being this. It was not: the wiring was
           always there, the defect was in the guest (one pending ask
           slot, two asks). Kept because the invariant is real and
           nothing else asserted it — but it is not evidence about that
           bug, and the mutation it survives says so. */
        XCTAssertNotNil(state.listener.chatService,
                        "a guest's chat asks would be answered with "
                            + "silence until somebody opened the Chat page "
                            + "on this Mac")
    }
}

private final class WireScriptedProvider: ChatProvider, @unchecked Sendable {
    let id = "fake"
    let label = "Fake"
    var toolReach = ChatToolReach.harness
    private let lock = NSLock()
    private var script: [[ChatStreamEvent]]
    private(set) var requests: [ChatCompletionRequest] = []
    var hangsWhenDry = false
    var failure: Error?

    init(_ script: [[ChatStreamEvent]]) {
        self.script = script
    }

    func entry() async -> ChatProviderEntry {
        ChatProviderEntry(id: id, label: label, state: "serving", detail: "")
    }

    func listModels() async throws -> [ChatModel] {
        [ChatModel(providerID: id, modelID: "m", displayName: "m")]
    }

    func stream(_ request: ChatCompletionRequest)
        -> AsyncThrowingStream<ChatStreamEvent, Error> {
        lock.lock()
        requests.append(request)
        let events = script.isEmpty ? nil : script.removeFirst()
        let hang = hangsWhenDry
        let failure = failure
        lock.unlock()
        return AsyncThrowingStream { continuation in
            if let failure {
                continuation.finish(throwing: failure)
                return
            }
            if let events {
                for event in events { continuation.yield(event) }
                continuation.finish()
                return
            }
            if hang {
                let task = Task {
                    try? await Task.sleep(nanoseconds: 60_000_000_000)
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            } else {
                continuation.yield(.finished(.endTurn))
                continuation.finish()
            }
        }
    }
}

private enum WireProviderFailure: Error {
    case scripted
}

private struct NoOpAuditSink: HostProjectionAuditSink {
    func record(_ event: HostProjectionAuditEvent) async {}
}

private struct NoHostChatClient: AgentIntegrationClient {
    func addressing(_ selector: String?) -> AgentIntegrationClient { self }
    func sessionHealth() async -> AgentIntegrationSessionHealthResult {
        .unavailable(.host)
    }
    func sessionCapabilities(probeCostly: Bool) async
        -> AgentIntegrationSessionCapabilitiesResult {
        .unavailable(.host)
    }
    func listProcesses() async -> AgentIntegrationProcessListResult {
        .unavailable(.host)
    }
    func launchSoftware(_ selection: AgentIntegrationLaunchSelection) async
        -> AgentIntegrationLaunchSoftwareResult {
        .unavailable(.host)
    }
    func requestQuit(reference: String) async -> AgentIntegrationQuitResult {
        .unavailable(.host)
    }
    func transferApprovedArtifact(receipt: String) async
        -> AgentIntegrationArtifactTransferResult {
        .unavailable(.host)
    }
    func guestFilesCapabilities() async
        -> AgentIntegrationGuestFileCapabilitiesResult {
        .hostUnavailable(.host)
    }
    func listGuestFiles(path: String, cursor: Int?) async
        -> AgentIntegrationGuestFileListResult {
        .hostUnavailable(.host)
    }
    func statGuestFile(path: String) async
        -> AgentIntegrationGuestFileStatResult {
        .hostUnavailable(.host)
    }
}
