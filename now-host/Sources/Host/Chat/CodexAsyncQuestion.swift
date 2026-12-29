import Foundation

/// Unlike a blocking server request, Desktop's asynchronous questions belong
/// to an assistant message. The reply is a user input on the same live turn.
struct CodexAsyncQuestion: Sendable {
    let title: String
    let prompt: CodexQuestion

    static func questions(in item: [String: Any]) -> [Self] {
        guard item["type"] as? String == "agentMessage",
              let id = item["id"] as? String, !id.isEmpty,
              let fields = item["questions"] as? [[String: Any]] else { return [] }
        return fields.enumerated().compactMap { index, field in
            guard let title = field["title"] as? String, field["isSecret"] as? Bool != true,
                  let key = try? JSONSerialization.data(
                    withJSONObject: ["request_user_input_async", id, index], options: .withoutEscapingSlashes)
            else { return nil }
            let options = field["options"]
            guard options == nil || options is NSNull || options is [String] else { return nil }
            let labels = options as? [String] ?? []
            guard let prompt = CodexQuestion([
                "id": String(decoding: key, as: UTF8.self), "question": title, "isOther": true,
                "options": labels.map { ["label": $0] }
            ]) else { return nil }
            return Self(title: title, prompt: prompt)
        }
    }

    struct Reply: Codable, Sendable {
        let questionItemId: String
        let question: String
        let answer: String

        private static let start = "<send_user_message_question_reply>"
        private static let end = "</send_user_message_question_reply>"

        static func message(_ replies: [Self]) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let json = String(decoding: try encoder.encode(replies), as: UTF8.self)
            return start + "\n" + json + "\n" + end
        }

        static func parse(_ text: String) -> [Self]? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix(start), trimmed.hasSuffix(end) else { return nil }
            let data = Data(trimmed.dropFirst(start.count).dropLast(end.count).utf8)
            let decoder = JSONDecoder()
            if let replies = try? decoder.decode([Self].self, from: data), !replies.isEmpty { return replies }
            return (try? decoder.decode(Self.self, from: data)).map { [$0] }
        }
    }
}
