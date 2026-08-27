import Foundation
import XCTest
@testable import Host

final class ChatSessionProjectionTests: XCTestCase {
    private let session = ChatID(rawValue: "0123456789abcdef0123456789abcdef")!
    private let turn = ChatTurnID("turn-1")

    private func event(_ sequence: UInt64, _ kind: ChatSessionEvent.Kind,
                       id: String? = nil) -> ChatSessionEvent {
        ChatSessionEvent(
            sessionID: session, turnID: turn,
            id: ChatEventID(id ?? "event-\(sequence)"),
            sequence: sequence, kind: kind)
    }

    func testHappyPathProjectsRowsTailStateQueueAndProviderTurns() {
        let prompt = ChatPromptID("prompt-1")
        let projection = ChatSessionProjection(
            events: ChatSessionScenarioFixtures.happyPath)

        XCTAssertEqual(projection.settledRows.map(\.text), [
            "Inspect the Mac", "screen.capture", "I looked.",
        ])
        XCTAssertNil(projection.liveTail)
        XCTAssertEqual(projection.state, .queued)
        XCTAssertEqual(projection.queuedPrompts,
                       [ChatQueuedPrompt(id: prompt, text: "Then summarize")])
        XCTAssertEqual(projection.providerTurns, [
            .user("Inspect the Mac"),
            ChatTurn(role: .assistant, content: [.toolCall(ChatToolCall(
                id: "call-1", name: "screen.capture", argumentsJSON: "{}"))]),
            ChatTurn(role: .tool, content: [.toolResult(
                id: "call-1", text: "captured", imagePNG: nil,
                isError: false)]),
            ChatTurn(role: .assistant, content: [.text("I looked.")]),
        ])
    }

    func testDuplicateSequenceIsIdempotentAndFinalReplacesDeltas() {
        let projection = ChatSessionProjection(
            events: ChatSessionScenarioFixtures.duplicateDeltaAndFinal)

        XCTAssertEqual(projection.settledRows.map(\.text), ["Hello", "complete"])
        XCTAssertFalse(projection.settledRows.contains { $0.text.contains("partial") })
        XCTAssertNil(projection.liveTail)
        XCTAssertEqual(projection.state, .idle)
    }

    func testRestartSettlesIncompleteToolAndTurnAsInterrupted() {
        let projection = ChatSessionProjection(
            events: ChatSessionScenarioFixtures.interruptedTool,
            recoveringAfterRestart: true)

        XCTAssertEqual(projection.state, .interrupted)
        XCTAssertNil(projection.liveTail)
        XCTAssertEqual(projection.settledRows.last?.activityState, .interrupted)
    }

    func testRestartNamesAnIncompleteTurnWithNoToolOrText() {
        let projection = ChatSessionProjection(events: [
            event(1, .userSubmitted(text: "Start")),
        ], recoveringAfterRestart: true)

        XCTAssertEqual(projection.state, .interrupted)
        XCTAssertEqual(projection.settledRows.last?.kind, .note)
        XCTAssertEqual(projection.settledRows.last?.activityState, .interrupted)
    }

    func testQueuedPromptCanBeEditedAndCancelled() {
        let prompt = ChatPromptID("prompt-1")
        let projection = ChatSessionProjection(events: [
            event(1, .promptQueued(promptID: prompt, text: "first")),
            event(2, .promptEdited(promptID: prompt, text: "second")),
            event(3, .promptCancelled(promptID: prompt)),
        ])
        XCTAssertTrue(projection.queuedPrompts.isEmpty)
        XCTAssertEqual(projection.state, .idle)
    }

    func testRepeatedToolStartUpdatesOneStableCallRow() {
        let call = ChatCallID("call-1")
        let projection = ChatSessionProjection(events: [
            event(1, .userSubmitted(text: "inspect")),
            event(2, .toolStarted(callID: call, name: "now_read_file",
                                  argumentsJSON: "{}")),
            event(3, .toolStarted(callID: call, name: "now_read_file",
                                  argumentsJSON: "{\"path\":\"prefs.c\"}")),
        ])

        XCTAssertEqual(projection.settledRows.filter {
            $0.id == call.rawValue
        }.count, 1)
        XCTAssertEqual(projection.settledRows.last?.activityState, .running)
    }

    func testLargeScenarioProjectsFiveThousandEventsAndOneHundredTwentyTools() {
        var events = [event(1, .userSubmitted(text: "Run the campaign"))]
        var sequence: UInt64 = 2

        for index in 0..<120 {
            let call = ChatCallID("call-\(index)")
            events.append(event(
                sequence,
                .toolStarted(callID: call, name: "tool.\(index)",
                             argumentsJSON: "{}")))
            sequence += 1
            events.append(event(
                sequence,
                .toolFinished(callID: call, text: "done", imagePNG: nil,
                              isError: false)))
            sequence += 1
        }
        while sequence < 4_999 {
            events.append(event(sequence, .assistantDelta(text: "x")))
            sequence += 1
        }
        let final = String(repeating: "answer ", count: 10_000)
        events.append(event(sequence, .assistantFinal(text: final)))
        sequence += 1
        events.append(event(sequence, .turnFinished))

        XCTAssertEqual(events.count, 5_000)
        let projection = ChatSessionProjection(events: events)
        XCTAssertEqual(projection.settledRows.count, 122)
        XCTAssertEqual(projection.settledRows.filter {
            if case .tool = $0.kind { return true }
            return false
        }.count, 120)
        XCTAssertEqual(projection.settledRows.last?.text, final)
        XCTAssertNil(projection.liveTail,
                     "the final replaces thousands of transient deltas")
        XCTAssertEqual(projection.state, .idle)
    }
}

final class ChatEventStoreTests: XCTestCase {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-chat-event-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testRealStorePersistsEventsAndReopensProjection() throws {
        let root = try root()
        let store = try ChatStore(root: root)
        let chat = try store.createChat(title: "Event chat")
        let turn = ChatTurnID("turn-1")
        let events = [
            ChatSessionEvent(sessionID: chat.id, turnID: turn,
                             id: ChatEventID("event-1"), sequence: 1,
                             kind: .userSubmitted(text: "Hello")),
            ChatSessionEvent(sessionID: chat.id, turnID: turn,
                             id: ChatEventID("event-2"), sequence: 2,
                             kind: .assistantFinal(text: "Hi")),
            ChatSessionEvent(sessionID: chat.id, turnID: turn,
                             id: ChatEventID("event-3"), sequence: 3,
                             kind: .turnFinished),
        ]

        try store.saveEvents(events, for: chat.id)
        let reopened = try ChatStore(root: root)
        XCTAssertEqual(try reopened.loadEvents(chat.id), events)
        XCTAssertEqual(try reopened.loadTranscript(chat.id).rows.map(\.text),
                       ["Hello", "Hi"])
    }

    func testOrdinaryTranscriptReadDoesNotRecoverOrRewriteLiveWork() throws {
        let root = try root()
        let store = try ChatStore(root: root)
        let chat = try store.createChat(title: "Still live")
        let runtime = ChatSessionRuntime(store: store, defaults: .standard)
        try runtime.restore(chat.id)
        _ = try runtime.beginTurn(prompt: "Keep going")
        runtime.receiveDelta("partial")
        try runtime.persistBoundary()
        let before = try store.loadEvents(chat.id)

        let read = try store.loadTranscript(chat.id)

        XCTAssertEqual(try store.loadEvents(chat.id), before)
        XCTAssertEqual(read.rows.map(\.text), ["Keep going"])
        XCTAssertFalse(try store.loadEvents(chat.id).contains {
            if case .interrupted = $0.kind { return true }
            return false
        })
    }

    func testLegacySaveCannotDowngradeAnEventBackedChat() throws {
        let store = try ChatStore(root: try root())
        let chat = try store.createChat(title: "Events stay authoritative")
        let runtime = ChatSessionRuntime(store: store, defaults: .standard)
        try runtime.restore(chat.id)
        try runtime.addNote("event note")

        XCTAssertThrowsError(try store.saveTranscript(
            StoredChatTranscript(rows: [
                StoredChatRow(kind: .note, text: "projected note"),
            ]), for: chat.id)) { error in
                XCTAssertEqual(
                    error as? ChatStoreError,
                    .invalidEventLog(
                        "A projected transcript cannot replace an event-backed chat."))
            }
        XCTAssertTrue(try store.loadEvents(chat.id).contains {
            if case .note("event note") = $0.kind { return true }
            return false
        })
    }

    func testLegacyTranscriptMigratesOnlyWhenEventsAreWritten() throws {
        let root = try root()
        let store = try ChatStore(root: root)
        let chat = try store.createChat(title: "Legacy")
        let legacy = StoredChatTranscript(
            rows: [
                StoredChatRow(kind: .person, text: "Old question"),
                StoredChatRow(kind: .model, text: "Old answer"),
            ],
            turns: [.user("Old question"), ChatTurn(
                role: .assistant, content: [.text("Old answer")])])
        try store.saveTranscript(legacy, for: chat.id)
        let url = root.appendingPathComponent(
            "transcripts/\(chat.id.rawValue).json")
        let before = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(try schema(at: url), ChatStore.transcriptSchema)

        let migrated = try store.loadEvents(chat.id)
        let stillLegacy = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(stillLegacy, before, "reading must remain lazy")
        try store.saveEvents(migrated, for: chat.id)

        XCTAssertEqual(try schema(at: url), ChatStore.eventSchema)
        XCTAssertEqual(try store.loadTranscript(chat.id).rows.map(\.text),
                       ["Old question", "Old answer"])
    }

    func testLegacyMigrationPreservesToolPlumbingWithoutDuplicateRows() throws {
        let store = try ChatStore(root: try root())
        let chat = try store.createChat(title: "Legacy tool")
        let call = ChatToolCall(
            id: "call-1", name: "screen.capture", argumentsJSON: "{}")
        let image = Data([0x89, 0x50, 0x4e, 0x47])
        let turns: [ChatTurn] = [
            .user("What is visible?"),
            ChatTurn(role: .assistant, content: [.toolCall(call)]),
            ChatTurn(role: .tool, content: [.toolResult(
                id: call.id, text: "captured", imagePNG: image,
                isError: false)]),
            ChatTurn(role: .assistant, content: [.text("A Finder window.")]),
        ]
        let legacy = StoredChatTranscript(rows: [
            StoredChatRow(kind: .person, text: "What is visible?"),
            StoredChatRow(kind: .tool, text: "screen.capture",
                          toolName: "screen.capture", toolOK: true),
            StoredChatRow(kind: .model, text: "A Finder window."),
        ], turns: turns)
        let legacySummary = try store.saveTranscript(legacy, for: chat.id)
        XCTAssertEqual(legacySummary.turnCount, turns.count)

        let migrated = try store.loadEvents(chat.id)
        let projection = ChatSessionProjection(events: migrated)
        XCTAssertEqual(projection.providerTurns, turns)
        XCTAssertEqual(projection.settledRows.map(\.text),
                       legacy.rows.map(\.text),
                       "tool start and finish must remain one display row")

        let eventSummary = try store.saveEvents(migrated, for: chat.id)
        XCTAssertEqual(eventSummary.turnCount, legacySummary.turnCount,
                       "sidebar turn count retains its provider-turn meaning")
        XCTAssertEqual(try store.loadTranscript(chat.id).turns, turns)
    }

    private func schema(at url: URL) throws -> String? {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return (object as? [String: Any])?["schema"] as? String
    }
}
