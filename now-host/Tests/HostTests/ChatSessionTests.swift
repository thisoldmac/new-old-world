import Foundation
import XCTest
@testable import Host

/* The page's side of saved chats: what happens when the page appears,
   when the selection moves, and when a chat is deleted. Built against
   a real ChatModuleModel with a temporary store and an unstarted
   listener — no provider is ever reached, because every case here is
   about which transcript is on screen, not about answering. */
@MainActor
final class ChatSessionTests: XCTestCase {
    private func makeModel(store: ChatStore,
                           defaults suppliedDefaults: UserDefaults? = nil,
                           turnDriver: (any ChatHostTurnDriving)? = nil)
        -> ChatModuleModel {
        let listener = GuestListener(
            identity: .init(version: "chat-test", name: "Chat Test Host"))
        let defaults = suppliedDefaults ?? UserDefaults(
            suiteName: "now.chat-tests.\(UUID().uuidString)")!
        /* No lane in a unit test, said out loud. Absent-grant means
           GRANTED since 2026-08-19, so a suite that stays silent here
           provisions a real workspace under the developer's own
           Application Support and copies the skill tree into it — which
           `swift test` was doing until this line. */
        defaults.set(false, forKey: ChatWorkspaceLaneStore.grantKey)
        return ChatModuleModel(
            agentIntegration: AgentIntegrationHostAdapter(listener: listener),
            guestFiles: GuestFilesCommandService(
                listener: listener,
                policy: GuestFileAccessPolicy(defaults: defaults),
                currentSessionID: { nil }),
            agentActivity: nil,
            defaults: defaults,
            chatStore: store,
            hostTurnDriver: turnDriver)
    }

    /* The mapping itself, not the plumbing around it. A serving test can
       hand ChatWireService any providers array it likes and prove
       nothing about where the field comes from — that mutation
       (`tools: nil` in wireProviders) passed the wire test and is the
       reason this one exists. */
    func testTheCatalogRowsCarryEachProvidersOwnReach() async throws {
        let store = try store()
        let model = makeModel(store: store)

        let rows = await model.wireProviders()

        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            XCTAssertNotNil(row.tools, "\(row.provider) reported no reach")
        }
        /* The four API providers speak through the harness; the two
           subprocess runtimes are text-only. Claude's row is "none"
           here because this model's lane store reads the suite the
           test injected, where the grant is off — a deterministic
           answer again, rather than one the desk could change. */
        XCTAssertEqual(rows.first { $0.provider == "anthropic" }?.tools,
                       "full")
        XCTAssertEqual(rows.first { $0.provider == "claude" }?.tools, "none")
        XCTAssertEqual(rows.first { $0.provider == "codex" }?.tools, "none")
    }

    private func store() throws -> ChatStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-chat-session-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try ChatStore(root: url)
    }

    /// The one way to put a row in the pane without a provider: asking
    /// with no model selected answers with a note, in the transcript.
    private func addRow(_ model: ChatModuleModel, _ text: String) {
        model.send(text)
    }

    func testFirstAppearanceCreatesChatOneAndSelectsIt() throws {
        let store = try store()
        let model = makeModel(store: store)
        model.bootstrapChats()

        XCTAssertEqual(model.chats.count, 1)
        XCTAssertEqual(model.selectedChatID, model.chats.first?.id)
        // Idempotent: appearing again is not a second chat.
        model.bootstrapChats()
        XCTAssertEqual(model.chats.count, 1)
    }

    func testAConversationAlreadyOnScreenBecomesChatOne() throws {
        let store = try store()
        let model = makeModel(store: store)
        addRow(model, "what is on screen?")
        XCTAssertFalse(model.transcript.isEmpty)

        model.bootstrapChats()

        let adopted = try XCTUnwrap(model.chats.first)
        XCTAssertEqual(model.selectedChatID, adopted.id)
        let saved = try store.loadTranscript(adopted.id)
        XCTAssertEqual(saved.rows.map(\.text), model.transcript.map(\.text))
    }

    func testSwitchingChatsSwapsTheTranscript() throws {
        let store = try store()
        let model = makeModel(store: store)
        model.bootstrapChats()
        let first = try XCTUnwrap(model.selectedChatID)
        addRow(model, "first chat")
        model.persistCurrentChat()

        model.newChat()
        let second = try XCTUnwrap(model.selectedChatID)
        XCTAssertNotEqual(second, first)
        XCTAssertTrue(model.transcript.isEmpty)

        model.selectChat(first)
        XCTAssertEqual(model.selectedChatID, first)
        XCTAssertEqual(model.transcript.first?.text, "Pick a model first")

        model.selectChat(second)
        XCTAssertTrue(model.transcript.isEmpty)
    }

    func testHarnessConversationIdentityFollowsTheSelectedChat() throws {
        let store = try store()
        let model = makeModel(store: store)
        model.bootstrapChats()
        let first = try XCTUnwrap(model.selectedChatID)
        XCTAssertEqual(model.sessionConversationID, first.rawValue)

        model.newChat()
        let second = try XCTUnwrap(model.selectedChatID)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(model.sessionConversationID, second.rawValue)

        model.selectChat(first)
        XCTAssertEqual(model.sessionConversationID, first.rawValue)
    }

    func testSwitchingAwayDuringAStreamKeepsCallbacksWithTheirOrigin()
        async throws {
        let store = try store()
        let driver = RecordingHostTurnDriver()
        let model = makeModel(store: store, turnDriver: driver)
        model.bootstrapChats()
        let first = try XCTUnwrap(model.selectedChatID)
        model.selectedWireModelID = "test:model"

        model.send("first question")
        await driver.waitUntilStarted(first.rawValue)
        XCTAssertEqual(model.status(for: first), .working)

        model.newChat()
        let second = try XCTUnwrap(model.selectedChatID)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(model.hasRunningTurn)
        XCTAssertFalse(model.isStreaming,
                       "the selected chat itself is not streaming")
        model.draft = "second draft"
        model.send("second question")
        XCTAssertEqual(model.queuedPrompts.map(\.text), ["second question"])

        await driver.emit(.delta("answer for first"),
                          conversation: first.rawValue)
        await Task.yield()
        XCTAssertFalse(model.transcript.contains {
            $0.text.contains("answer for first")
        })

        model.selectChat(first)
        XCTAssertTrue(model.transcript.contains {
            $0.text.contains("answer for first")
        })
        model.selectChat(second)
        XCTAssertEqual(model.draft, "second draft")
        XCTAssertEqual(model.queuedPrompts.map(\.text), ["second question"])
    }

    func testFinishingAndCancellingRouteToTheRunningChatWhenAnotherIsSelected()
        async throws {
        let store = try store()
        let driver = RecordingHostTurnDriver()
        let model = makeModel(store: store, turnDriver: driver)
        model.bootstrapChats()
        let first = try XCTUnwrap(model.selectedChatID)
        model.selectedWireModelID = "test:model"
        model.send("first question")
        await driver.waitUntilStarted(first.rawValue)

        model.newChat()
        let second = try XCTUnwrap(model.selectedChatID)
        model.cancel()
        await driver.waitUntilCancelled(first.rawValue)
        XCTAssertEqual(model.selectedChatID, second)

        await driver.emit(.delta("settled on first"),
                          conversation: first.rawValue)
        await driver.emit(.finished(ChatChatOutcome(
            ok: true, code: nil, message: nil, appended: [])),
            conversation: first.rawValue)
        await Task.yield()
        XCTAssertTrue(model.transcript.isEmpty)
        XCTAssertEqual(model.status(for: first), .done)

        model.selectChat(first)
        XCTAssertTrue(model.transcript.contains {
            $0.text.contains("settled on first")
        })
    }

    func testDraftAndQueueRestoreThroughAFreshModel() throws {
        let store = try store()
        let defaults = UserDefaults(
            suiteName: "now.chat-tests.\(UUID().uuidString)")!
        let first = makeModel(store: store, defaults: defaults)
        first.bootstrapChats()
        first.draft = "unfinished thought"
        let promptID = try XCTUnwrap(first.queuePrompt("inspect the desktop"))

        let reopened = makeModel(store: store, defaults: defaults)
        reopened.bootstrapChats()
        XCTAssertEqual(reopened.draft, "unfinished thought")
        XCTAssertEqual(reopened.queuedPrompts,
                       [ChatQueuedPrompt(id: promptID,
                                         text: "inspect the desktop")])
    }

    func testEmptyComposerRecallsNewestQueuedPrompt() throws {
        let store = try store()
        let model = makeModel(store: store)
        model.bootstrapChats()
        _ = model.queuePrompt("first")
        _ = model.queuePrompt("newest")

        model.recallNewestQueuedPrompt()

        XCTAssertEqual(model.draft, "newest")
        XCTAssertEqual(model.queuedPrompts.map(\.text), ["first"])
    }

    func testDeletingTheOpenChatMovesToAnother() throws {
        let store = try store()
        let model = makeModel(store: store)
        model.bootstrapChats()
        let first = try XCTUnwrap(model.selectedChatID)
        addRow(model, "keep me")
        model.newChat()
        let second = try XCTUnwrap(model.selectedChatID)

        model.deleteChat(second)
        XCTAssertEqual(model.selectedChatID, first)
        XCTAssertEqual(model.chats.map(\.id), [first])
        XCTAssertFalse(model.transcript.isEmpty)

        // Deleting the last one leaves a fresh empty chat, never none.
        model.deleteChat(first)
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertNotEqual(model.selectedChatID, first)
        XCTAssertTrue(model.transcript.isEmpty)
    }

    func testChatsFileUnderProjectsAndTakeTheirFirstPromptAsATitle() throws {
        let store = try store()
        let model = makeModel(store: store)
        model.bootstrapChats()
        let chat = try XCTUnwrap(model.selectedChatID)
        addRow(model, "does the Mac see the drive?")
        model.persistCurrentChat()
        XCTAssertEqual(try store.summary(chat).title, "Pick a model first")

        let project = try XCTUnwrap(model.newChatProject(name: "Memory Meter"))
        model.fileChat(chat, under: project.id)
        XCTAssertEqual(model.chats.first?.projectID, project.id)

        model.deleteChatProject(project.id)
        XCTAssertTrue(model.chatProjects.isEmpty)
        XCTAssertNil(model.chats.first?.projectID)
    }

    /// No store (Application Support unwritable) is a degraded chat,
    /// not a broken one: the pane still works, unsaved.
    func testWithoutAStoreThePaneStillWorks() {
        let listener = GuestListener(
            identity: .init(version: "chat-test", name: "Chat Test Host"))
        let defaults = UserDefaults(
            suiteName: "now.chat-tests.\(UUID().uuidString)")!
        /* No lane in a unit test, said out loud. Absent-grant means
           GRANTED since 2026-08-19, so a suite that stays silent here
           provisions a real workspace under the developer's own
           Application Support and copies the skill tree into it — which
           `swift test` was doing until this line. */
        defaults.set(false, forKey: ChatWorkspaceLaneStore.grantKey)
        let model = ChatModuleModel(
            agentIntegration: AgentIntegrationHostAdapter(listener: listener),
            guestFiles: GuestFilesCommandService(
                listener: listener,
                policy: GuestFileAccessPolicy(defaults: defaults),
                currentSessionID: { nil }),
            agentActivity: nil, defaults: defaults, chatStore: nil)
        model.bootstrapChats()
        XCTAssertTrue(model.chats.isEmpty)
        XCTAssertNil(model.selectedChatID)
        model.send("hello")
        XCTAssertFalse(model.transcript.isEmpty)
        model.newChat()
        XCTAssertTrue(model.transcript.isEmpty)
    }
}

private actor RecordingHostTurnDriver: ChatHostTurnDriving {
    private var sinks: [String: @Sendable (ChatHarnessEvent) -> Void] = [:]
    private var cancelled: Set<String> = []

    func run(_ request: ChatHostTurnRequest,
             events: @escaping @Sendable (ChatHarnessEvent) -> Void) -> Bool {
        sinks[request.conversationID] = events
        return true
    }

    func cancel(conversation: String) -> Bool {
        cancelled.insert(conversation)
        return sinks[conversation] != nil
    }

    func emit(_ event: ChatHarnessEvent, conversation: String) {
        sinks[conversation]?(event)
    }

    func waitUntilStarted(_ conversation: String) async {
        while sinks[conversation] == nil { await Task.yield() }
    }

    func waitUntilCancelled(_ conversation: String) async {
        while !cancelled.contains(conversation) { await Task.yield() }
    }
}
