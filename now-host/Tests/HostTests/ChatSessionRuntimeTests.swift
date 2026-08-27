import Foundation
import XCTest

@testable import Host

final class ChatSessionRuntimeTests: XCTestCase {
    private func root() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-chat-runtime-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func defaults() -> UserDefaults {
        let suite = "now.chat-runtime-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(
                forName: suite)
        }
        return defaults
    }

    func testQueuedPromptsAndDraftsSurviveRuntimeRecreation() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let defaults = defaults()
        let first = ChatSessionRuntime(store: store, defaults: defaults)
        try first.restore(chat.id)

        first.draft = "still composing"
        let queued = try first.queue("inspect the Finder")
        try first.editQueuedPrompt(queued.id, text: "inspect the desktop")

        let reopened = ChatSessionRuntime(store: store, defaults: defaults)
        try reopened.restore(chat.id)
        XCTAssertEqual(reopened.draft, "still composing")
        XCTAssertEqual(reopened.projection.queuedPrompts,
                       [ChatQueuedPrompt(id: queued.id,
                                         text: "inspect the desktop")])

        try reopened.cancelQueuedPrompt(queued.id)
        let third = ChatSessionRuntime(store: store, defaults: defaults)
        try third.restore(chat.id)
        XCTAssertTrue(third.projection.queuedPrompts.isEmpty)
    }

    func testMeaningfulBoundariesPersistButDeltasRemainBuffered() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let runtime = ChatSessionRuntime(store: store, defaults: defaults())
        try runtime.restore(chat.id)
        let turn = try runtime.beginTurn(prompt: "hello")

        runtime.receiveDelta("partial")
        XCTAssertFalse(try store.loadEvents(chat.id).contains {
            if case .assistantDelta = $0.kind { return true }
            return false
        }, "a token must not rewrite the transcript file")

        try runtime.beginTool(
            callID: ChatCallID("call-1"), name: "screen.capture",
            argumentsJSON: "{}")
        let persisted = try store.loadEvents(chat.id)
        XCTAssertTrue(persisted.contains {
            if case .assistantFinal(text: "partial") = $0.kind { return true }
            return false
        })
        XCTAssertTrue(persisted.contains {
            if case .toolStarted(let id, _, _) = $0.kind {
                return id == ChatCallID("call-1") && $0.turnID == turn
            }
            return false
        })
    }

    func testRestartSettlesIncompleteWorkAsInterrupted() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let first = ChatSessionRuntime(store: store, defaults: defaults())
        try first.restore(chat.id)
        _ = try first.beginTurn(prompt: "hello")
        first.receiveDelta("unfinished")
        try first.persistBoundary()

        let reopened = ChatSessionRuntime(store: store, defaults: defaults())
        try reopened.restore(chat.id)
        XCTAssertEqual(reopened.projection.state, .interrupted)
        XCTAssertEqual(reopened.projection.settledRows.last?.text, "unfinished")
        XCTAssertEqual(reopened.projection.settledRows.last?.activityState,
                       .interrupted)
    }

    func testTakingQueuedPromptUsesItsStableTurnIdentity() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let runtime = ChatSessionRuntime(store: store, defaults: defaults())
        try runtime.restore(chat.id)
        let settings = ChatQueuedSettings(
            modelWireID: "fake/model-a", modelLabel: "Model A",
            mode: .plan, projectID: nil, projectLabel: nil,
            skills: ["inspect"])
        let prompt = try runtime.queue("next", settings: settings)

        let taken = try XCTUnwrap(runtime.takeNextQueuedPrompt())
        XCTAssertEqual(taken.text, "next")
        XCTAssertEqual(taken.turnID.rawValue, "queued-\(prompt.id.rawValue)")
        XCTAssertEqual(taken.settings, settings)
        XCTAssertEqual(runtime.projection.providerTurns.last, .user("next"))
        XCTAssertTrue(runtime.projection.queuedPrompts.isEmpty)
    }

    /// Queue state describes pending work only when no turn is active. A
    /// prompt arriving during a stream must not make Stop disappear or let a
    /// second turn begin alongside the first.
    func testQueueingDuringAStreamPreservesTheActiveLifecycle() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let runtime = ChatSessionRuntime(store: store, defaults: defaults())
        try runtime.restore(chat.id)
        _ = try runtime.beginTurn(prompt: "first")
        runtime.receiveDelta("working")

        _ = try runtime.queue("second")

        XCTAssertEqual(runtime.projection.state, .streaming)
        XCTAssertEqual(runtime.projection.queuedPrompts.map(\.text), ["second"])
    }

    func testProviderReportedActivityRemainsAnUnverifiedToolRow() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let runtime = ChatSessionRuntime(store: store, defaults: defaults())
        try runtime.restore(chat.id)
        _ = try runtime.beginTurn(prompt: "inspect")

        try runtime.reportProviderActivity("Reading prefs.c")

        let row = try XCTUnwrap(runtime.projection.settledRows.last)
        XCTAssertEqual(row.kind, .tool(name: "Reading prefs.c"))
        XCTAssertEqual(row.activityState, .pending)
        XCTAssertTrue(row.providerReported)
        XCTAssertNil(runtime.projection.storedTranscript.rows.last?.toolOK)
    }

    func testLoadedSkillsRestorePerChatWithoutLeaking() throws {
        let store = try ChatStore(root: root())
        let firstChat = try store.createChat()
        let secondChat = try store.createChat()
        let defaults = defaults()
        let first = ChatSessionRuntime(store: store, defaults: defaults)
        try first.restore(firstChat.id)
        try first.loadSkill("inspect")

        let reopened = ChatSessionRuntime(store: store, defaults: defaults)
        try reopened.restore(firstChat.id)
        XCTAssertEqual(reopened.projection.loadedSkills, ["inspect"])

        let second = ChatSessionRuntime(store: store, defaults: defaults)
        try second.restore(secondChat.id)
        XCTAssertTrue(second.projection.loadedSkills.isEmpty)
    }

    func testIncrementalRuntimeProjectionMatchesFullReplay() throws {
        let store = try ChatStore(root: root())
        let chat = try store.createChat()
        let runtime = ChatSessionRuntime(store: store, defaults: defaults())
        try runtime.restore(chat.id)
        _ = try runtime.beginTurn(prompt: "inspect")
        runtime.receiveDelta("one ")
        runtime.receiveDelta("two")
        try runtime.beginTool(callID: ChatCallID("call-1"),
                              name: "screen.capture", argumentsJSON: "{}")
        try runtime.finishTool(callID: ChatCallID("call-1"), text: "done",
                               imagePNG: nil, isError: false)
        try runtime.finish(ok: true, code: nil, message: nil)

        XCTAssertEqual(runtime.projection,
                       ChatSessionProjection(events: runtime.events))
    }
}
