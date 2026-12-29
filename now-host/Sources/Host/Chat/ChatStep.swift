import Foundation
import CryptoKit

/// The same bounded operation travels through streaming, replay and history.
/// Arguments and output are resolved only by an explicit inspection request.
struct ChatStep: Sendable, Equatable {
    let text: String
    let action: ChatStepAction
    let call: String?
    let failed: Bool

    init(_ label: String, action: ChatStepAction, id: String? = nil, failed: Bool = false) {
        text = String(CloudText.displayable(label).prefix(78)).replacingOccurrences(of: "\n", with: " ")
        self.action = action
        self.failed = failed
        call = id.flatMap { source in
            guard !source.isEmpty else { return nil }
            return SHA256.hash(data: Data(source.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    static func localTool(_ name: String, failed: Bool) -> ChatStep {
        let label = name == ChatQuestionTool.descriptor.name
            ? "Asked for your input" : ChatToolSession.toolLabel(name)
        return ChatStep((failed ? "Failed - " : "") + label, action: .tool, failed: failed)
    }

    var activeLabel: String {
        for (past, present) in [("Ran ", "Running "), ("Read ", "Reading "),
                                ("Listed ", "Listing "), ("Searched ", "Searching ")] {
            if text.hasPrefix(past) { return present + text.dropFirst(past.count) }
        }
        return text == "Shell command" ? "Running command" : text
    }

    var row: ChatTranscriptRow {
        ChatTranscriptRow(kind: "tool", text: text, call: call, action: action,
                          failed: failed ? true : nil)
    }

    static func elapsed(_ turn: [String: Any]) -> ChatStep? {
        guard turn["status"] as? String == "completed",
              let ms = turn["durationMs"] as? Int, ms >= 1000 else { return nil }
        let seconds = ms / 1000
        let time = seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
        return ChatStep("Worked for " + time, action: .elapsed)
    }
}

enum CodexStep {
    static func project(_ item: [String: Any]) -> ChatStep? {
        let status = item["status"] as? String
        let exit = item["exitCode"] as? Int
        let failed = ["failed", "declined", "cancelled"].contains(status ?? "")
            || (exit ?? 0) != 0 || item["success"] as? Bool == false
        let id = item["id"] as? String
        switch item["type"] as? String {
        case "commandExecution":
            if status == "declined" {
                return ChatStep("Command denied", action: .run, id: id, failed: true)
            }
            let (action, name) = command(item)
            let suffix = failed ? (exit.map { " (exit \($0))" } ?? " (failed)") : ""
            return ChatStep(String(name.prefix(60)) + suffix, action: action, id: id, failed: failed)
        case "fileChange":
            let names = (item["changes"] as? [[String: Any]] ?? []).compactMap {
                ($0["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
            }
            let verb = failed ? "Edit failed" : status == "completed" ? "Edited" : "Editing"
            let target = names.isEmpty ? "files" : names.prefix(3).joined(separator: ", ")
            return ChatStep(verb + " " + target, action: .edit, id: id, failed: failed)
        case "mcpToolCall", "dynamicToolCall":
            let tool = item["tool"] as? String ?? "Tool"
            return ChatStep((failed ? "Failed - " : "") + ChatToolSession.toolLabel(tool),
                            action: .tool, id: id, failed: failed)
        case "webSearch": return ChatStep("Web search", action: .tool, id: id, failed: failed)
        case "plan": return ChatStep("Updated plan", action: .plan, id: id, failed: failed)
        case "imageView": return ChatStep("Viewed image", action: .tool, id: id, failed: failed)
        default: return nil
        }
    }

    private static func command(_ item: [String: Any]) -> (ChatStepAction, String) {
        let actions = item["commandActions"] as? [[String: Any]] ?? []
        for action in actions {
            let name = (action["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
            switch action["type"] as? String {
            case "search": return (.search, name.map { "Searched " + $0 } ?? "Searched files")
            case "listFiles": return (.read, name.map { "Listed " + $0 } ?? "Listed files")
            case "read": return (.read, name.map { "Read " + $0 } ?? "Read file")
            default: if let name { return (.read, "Read " + name) }
            }
        }
        // Unknown shell actions are common. Recognize only known operations
        // at command boundaries. Never echo shell arguments or assignments.
        let source = String((item["command"] as? String ?? "").prefix(4096))
        let segments = source.components(separatedBy: CharacterSet(charactersIn: ";&|\n"))
        for segment in segments {
            var words = segment.split(whereSeparator: { $0.isWhitespace }).prefix(12).map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            }
            if let shell = words.first, ["zsh","sh","bash","fish"].contains((shell as NSString).lastPathComponent),
               words.count > 2, ["-lc","-c"].contains(words[1]) { words.removeFirst(2) }
            while words.first?.contains("=") == true { words.removeFirst() }
            guard let executable = words.first else { continue }
            let name = (executable as NSString).lastPathComponent
            let arg = words.dropFirst().first ?? ""
            switch name {
            case "rg", "grep", "find", "ag": return (.search, "Searched files with " + name)
            case "cat", "head", "tail", "less": return (.read, "Read files with " + name)
            case "ls", "tree": return (.read, "Listed files")
            case "git":
                let verbs = ["status","log","diff","show","branch","rev-parse","commit","add","restore","worktree","switch","merge","fetch","push","pull"]
                let verb = words.first(where: { verbs.contains($0) })
                return (.run, "Ran git" + (verb.map { " " + $0 } ?? ""))
            case "swift", "npm", "cargo", "go", "cmake", "make":
                let verbs = ["test","build","check","run","install","lint","clean"]
                return (.run, "Ran " + name + (verbs.contains(arg) ? " " + arg : ""))
            case "python", "python3", "node", "xcodebuild", "pytest", "sed", "awk", "curl", "codesign", "gh", "diff", "cp", "mv", "mkdir", "rm", "touch":
                return (.run, "Ran " + name)
            default:
                if executable.hasPrefix("scripts/") || executable.hasPrefix("tools/"),
                   name.range(of: "^[A-Za-z0-9_.-]{1,44}$", options: .regularExpression) != nil {
                    return (.run, "Ran " + name)
                }
            }
        }
        return (.run, "Shell command")
    }
}
