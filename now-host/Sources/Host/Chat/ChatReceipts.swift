import Foundation

/// Reserve before crossing the provider boundary. A receipt says only that
/// NOW saw the submission, never that an external edit succeeded.
@MainActor
final class ChatReceipts {
    private let defaults: UserDefaults?
    private var recent: [String: [String]] = [:]

    init(defaults: UserDefaults?) { self.defaults = defaults }

    func reserve(_ token: String, machine: String) -> Bool {
        guard (1...64).contains(token.utf8.count),
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
        else { return false }
        let key = "Chat.submissions." + machine
        var ids = defaults?.stringArray(forKey: key) ?? recent[key] ?? []
        guard !ids.contains(token) else { return false }
        ids = Array((ids + [token]).suffix(64))
        recent[key] = ids
        defaults?.set(ids, forKey: key)
        return true
    }
}
