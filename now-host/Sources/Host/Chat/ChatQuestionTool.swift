import Foundation

/// Only offered to a guest that can return an answer. A tool response
/// supplies ordinary conversation context and cannot grant permissions.
enum ChatQuestionTool {
    static let descriptor = ChatToolDescriptor(
        name: "chat_ask_user",
        description: "Ask one non-secret clarification. Never ask for credentials or permission.",
        inputSchemaJSON: Data(#"{"type":"object","properties":{"question":{"type":"string"},"choices":{"type":"array","items":{"type":"string"}}},"required":["question"],"additionalProperties":false}"#.utf8))

    private struct Input: Decodable {
        let question: String
        let choices: [String]?
    }

    static func answer(_ call: ChatToolCall, with review: CodexReview) async -> ChatContent {
        guard let input = try? JSONDecoder().decode(Input.self, from: Data(call.argumentsJSON.utf8)),
              let question = CodexQuestion(["id": call.id, "question": input.question, "isOther": true,
                  "options": (input.choices ?? []).map { ["label": $0] }]),
              let answer = await review.ask(question) else {
            return .toolResult(id: call.id, text: "Question unavailable or skipped.",
                               imagePNG: nil, isError: true)
        }
        return .toolResult(id: call.id, text: answer, imagePNG: nil, isError: false)
    }
}
