import Foundation

/// The host pane's narrow road into the harness. Keeping the request beside
/// the event sink lets the pane route a callback by the conversation that
/// originated it, even when the person has selected another saved chat.
struct ChatHostTurnRequest: Sendable {
    let conversationID: String
    let wireModelID: String
    let mode: ChatMode
    let transcript: [ChatTurn]
    let loadedSkills: [String]
    let project: ChatProjectContext?
}

protocol ChatHostTurnDriving: Sendable {
    func run(
        _ request: ChatHostTurnRequest,
        events: @escaping @Sendable (ChatHarnessEvent) -> Void
    ) async -> Bool

    func cancel(conversation: String) async -> Bool
}

struct ChatHarnessTurnDriver: ChatHostTurnDriving {
    let harness: ChatHarness

    func run(
        _ request: ChatHostTurnRequest,
        events: @escaping @Sendable (ChatHarnessEvent) -> Void
    ) async -> Bool {
        await harness.run(
            conversation: request.conversationID,
            wireModelID: request.wireModelID,
            transcript: request.transcript,
            addressing: nil,
            origin: .hostPane,
            mode: request.mode,
            loadedSkills: request.loadedSkills,
            project: request.project,
            events: events)
    }

    func cancel(conversation: String) async -> Bool {
        await harness.cancel(conversation: conversation)
    }
}
