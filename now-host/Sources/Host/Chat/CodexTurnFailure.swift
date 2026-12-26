import Foundation

/// Only the user-facing message belongs in the transcript. The provider's
/// diagnostic fields can include request details and are never projected.
enum CodexTurnFailure {
    static func message(_ turn: [String: Any]) -> String? {
        guard turn["status"] as? String == "failed" else { return nil }
        let error = turn["error"] as? [String: Any]
        let text = (error?["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "Codex: Turn failed. No details provided." }
        let clean = text.unicodeScalars.map { scalar -> String in
            if CharacterSet.controlCharacters.contains(scalar) {
                return CharacterSet.newlines.contains(scalar) ? "\n" : " "
            }
            return String(scalar)
        }.joined()
        return "Codex: " + CloudText.displayable(clean)
    }

    static func rows(_ turn: [String: Any]) -> [ChatTranscriptRow] {
        guard let text = message(turn) else { return [] }
        return CodexTarget.lines(text, kind: "note").map { row in
            var failure = row
            failure.failed = true
            return failure
        }
    }
}
