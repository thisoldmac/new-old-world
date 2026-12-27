import Foundation

/// The wire presents one decision at a time, even when the runtime batches them.
struct CodexQuestion: Sendable {
    let id: String
    let prompt: String
    let choices: [String]
    let freeText: Bool

    init?(_ fields: [String: Any]) {
        guard fields["isSecret"] as? Bool != true,
              let id = fields["id"] as? String, !id.isEmpty,
              let question = fields["question"] as? String, !question.isEmpty else { return nil }
        let options = fields["options"] as? [[String: Any]] ?? []
        let labels = options.compactMap { $0["label"] as? String }
        guard labels.count == options.count, !labels.contains("") else { return nil }
        var lines = [question]
        for (index, option) in options.enumerated() {
            let description = option["description"] as? String ?? ""
            lines.append("\(index + 1). \(labels[index])" + (description.isEmpty ? "" : " - " + description))
        }
        let text = lines.joined(separator: "\n")
        guard text.utf8.count <= 8192 else { return nil }
        self.id = id
        self.prompt = CloudText.displayable(text)
        self.choices = labels
        self.freeText = options.isEmpty || fields["isOther"] as? Bool == true
    }

    func resolve(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 512 else { return nil }
        if let number = Int(value), number > 0, number <= choices.count {
            return choices[number - 1]
        }
        return freeText || choices.contains(value) ? value : nil
    }
}
