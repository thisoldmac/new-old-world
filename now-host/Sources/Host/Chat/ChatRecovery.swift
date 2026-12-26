import Foundation
import CryptoKit

/// Bookmarks are hints. Only a current library grant or a current store
/// listing can turn one into a fresh, connection-scoped selection.
@MainActor
struct ChatRecovery {
    let defaults: UserDefaults?
    let machine: String
    private var key: String { "Chat.resume." + machine }

    func select(_ target: CodexTarget?) {
        guard let target, !target.isDraft else {
            defaults?.removeObject(forKey: key + ".codex")
            return
        }
        defaults?.set([target.id, target.cwd], forKey: key + ".codex")
    }

    func resume(using reader: CodexAppServerClient) async -> CodexTarget? {
        let name = key + ".codex"
        guard let saved = defaults?.stringArray(forKey: name), saved.count == 2,
              let fresh = try? await reader.lookup(saved[0]), fresh.matchesDirectory(saved[1]),
              saved == defaults?.stringArray(forKey: name) else { return nil }
        return fresh
    }

    func selectNow(_ id: ChatID) { defaults?.set(id.rawValue, forKey: key + ".now") }
    var savedNow: ChatID? { defaults?.string(forKey: key + ".now").flatMap(ChatID.init(rawValue:)) }

    func anchor(_ identity: String) -> String {
        SHA256.hash(data: Data((key + "/" + identity).utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }
}
