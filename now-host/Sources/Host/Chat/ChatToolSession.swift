import Foundation

/// A single turn's catalog and execution context. Adapters never choose a
/// guest or resolve a capability themselves. Enforce the advertised subset
/// even for an invented call or a stale tool saved in an external thread.
struct ChatToolSession: Sendable {
    let descriptors: [ChatToolDescriptor]
    let events: @Sendable (ChatHarnessEvent) -> Void
    private let execute: @Sendable (ChatToolCall) async -> ChatContent

    init(descriptors: [ChatToolDescriptor],
         events: @escaping @Sendable (ChatHarnessEvent) -> Void,
         execute: @escaping @Sendable (ChatToolCall) async -> ChatContent) {
        self.descriptors = descriptors
        self.events = events
        self.execute = execute
    }

    // Keep visible activity useful on a small screen. Raw tool results
    // (often an entire process table or image) belong to the agent.
    static func toolLabel(_ name: String) -> String {
        let title = name.hasPrefix("now_") ? String(name.dropFirst(4)) : name
        let words = title.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    func respond(to call: ChatToolCall) async -> ChatContent {
        events(.toolStarted(callID: call.id, name: call.name, argumentsJSON: call.argumentsJSON))
        let result: ChatContent
        if !Task.isCancelled, descriptors.contains(where: { $0.name == call.name }) {
            result = await execute(call)
        } else {
            result = .toolResult(id: call.id, text: "Unknown tool or unavailable in this mode",
                                 imagePNG: nil, isError: true)
        }
        if case .toolResult(_, let text, let image, let failed) = result {
            events(.toolFinished(callID: call.id, text: text, imagePNG: image, isError: failed))
        }
        return result
    }
}
