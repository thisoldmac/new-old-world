import Foundation

/// Reserve before crossing the provider boundary. A receipt says only that
/// NOW saw the submission, never that an external edit succeeded.
@MainActor
final class ChatReceipts {
    enum Outcome: String, Codable {
        case unknown = "Outcome unknown. Inspect work before retrying."
        case completed = "Turn completed"
        case stopped = "Turn stopped. Inspect partial work."
        case refused = "Not submitted"
    }

    private struct Receipt: Codable {
        var token: String
        var conversation: String
        var outcome: Outcome
    }

    private var records: [String: [Receipt]] = [:]

    private func load(_ machine: String) -> [Receipt] {
        if let cached = records[machine] { return cached }
        guard let data = defaults?.data(forKey: "Chat.outcomes." + machine) else { return [] }
        return (try? JSONDecoder().decode([Receipt].self, from: data)) ?? []
    }

    func mark(_ token: String?, on machine: String, conversation: String?, outcome: Outcome) {
        guard let token, let conversation else { return }
        var list = load(machine)
        if let index = list.firstIndex(where: { $0.token == token }) {
            list[index].conversation = conversation
            list[index].outcome = outcome
        } else {
            list.append(Receipt(token: token, conversation: conversation, outcome: outcome))
        }
        list = Array(list.suffix(64))
        records[machine] = list
        if let data = try? JSONEncoder().encode(list) {
            defaults?.set(data, forKey: "Chat.outcomes." + machine)
        }
    }

    func latest(on machine: String, conversation: String) -> Outcome? {
        load(machine).last { $0.conversation == conversation }?.outcome
    }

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
