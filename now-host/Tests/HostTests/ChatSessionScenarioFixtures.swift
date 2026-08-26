@testable import Host

/// Provider-free, clock-free replay inputs. These are shared fixtures rather
/// than harness mocks so later transcript and restart tests can replay the
/// exact same lifecycle without inventing another event history.
enum ChatSessionScenarioFixtures {
    static let session = ChatID(
        rawValue: "0123456789abcdef0123456789abcdef")!
    static let turn = ChatTurnID("turn-1")

    static func event(_ sequence: UInt64, _ kind: ChatSessionEvent.Kind,
                      id: String? = nil) -> ChatSessionEvent {
        ChatSessionEvent(
            sessionID: session, turnID: turn,
            id: ChatEventID(id ?? "event-\(sequence)"),
            sequence: sequence, kind: kind)
    }

    static let happyPath: [ChatSessionEvent] = {
        let call = ChatCallID("call-1")
        let prompt = ChatPromptID("prompt-1")
        return [
            event(1, .userSubmitted(text: "Inspect the Mac")),
            event(2, .toolStarted(callID: call, name: "screen.capture",
                                  argumentsJSON: "{}")),
            event(3, .toolFinished(callID: call, text: "captured",
                                   imagePNG: nil, isError: false)),
            event(4, .assistantDelta(text: "I will ")),
            event(5, .assistantDelta(text: "look.")),
            event(6, .assistantFinal(text: "I looked.")),
            event(7, .promptQueued(promptID: prompt, text: "Then summarize")),
            event(8, .turnFinished),
        ]
    }()

    static let duplicateDeltaAndFinal: [ChatSessionEvent] = [
        event(1, .userSubmitted(text: "Hello")),
        event(2, .assistantDelta(text: "par")),
        event(2, .userSubmitted(text: "duplicate"), id: "zz-duplicate-id"),
        event(3, .assistantDelta(text: "tial")),
        event(4, .assistantFinal(text: "complete")),
        event(5, .turnFinished),
    ]

    static let interruptedTool: [ChatSessionEvent] = [
        event(1, .userSubmitted(text: "Run it")),
        event(2, .toolStarted(callID: ChatCallID("call-1"),
                              name: "command.run", argumentsJSON: "{}")),
    ]
}
