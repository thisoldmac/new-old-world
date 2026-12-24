import Foundation

/// One connection's directory. The Mac gets opaque navigation and thread
/// refs. Codex cursors, paths and thread identifiers stay on the host.
@MainActor
final class CodexLibrary {
    let key: GuestKey
    let target: CodexTarget
    let ref = mint()
    let browse: Bool
    let resumeAll: Bool
    private(set) var selection: CodexTarget?
    private var directory: [ChatRosterRow]?
    private var archives: [String: CodexTarget] = [:]
    private var tokens: [String: String] = [:]
    private var stack: [String?] = []
    private var next: String?
    private var history: [ChatTranscriptRow] = []
    private var older: String?
    private var generation = 0
    private static func mint() -> String { "x" + UUID().uuidString.prefix(7) }

    init(key: GuestKey, target: CodexTarget, browse: Bool, resumeAll: Bool) {
        self.key = key
        self.target = target
        self.browse = browse
        self.resumeAll = browse && resumeAll
        if self.resumeAll { tokens[target.id] = ref }
    }

    var pinned: [ChatRosterRow] {
        var rows = [ChatRosterRow(ref: ref, label: target.title ?? ChatWireText.label(target.project),
            origin: "codex", detail: ChatWireText.label(target.project), current: writableRef == ref ? true : nil)]
        if browse { rows.append(ChatRosterRow(ref: "browse", label: "All Codex threads...", origin: "browse")) }
        return rows
    }

    var listing: [ChatRosterRow]? {
        directory?.map { row in
            var copy = row
            if let selected = selection, archives[row.ref] == selected { copy.current = true }
            return copy
        }
    }

    func navigate(_ action: String, reader: CodexAppServerClient) async throws {
        guard browse else { throw CodexTarget.unavailable }
        var path = stack
        switch action {
        case "home":
            directory = nil
            archives = [:]
            stack = []
            next = nil
            return
        case "browse": path = [nil]
        case "back" where path.count > 1: path.removeLast()
        case "next" where next != nil: path.append(next)
        default: throw CodexTarget.unavailable
        }
        let data = try await reader.threadList(cursor: path.last ?? nil)
        let result = try CodexJSON.object(data)
        guard let threads = result["data"] as? [[String: Any]] else { throw CodexTarget.unavailable }
        var rows = [ChatRosterRow(ref: "home", label: "Back to Chats", origin: "browse")]
        if path.count > 1 { rows.append(ChatRosterRow(ref: "back", label: "Newer threads", origin: "browse")) }
        archives = [:]
        for thread in threads {
            guard let id = thread["id"] as? String, let cwd = thread["cwd"] as? String else { continue }
            if id == target.id && cwd != target.cwd { continue }
            let token = tokens[id] ?? Self.mint()
            tokens[id] = token
            let title = CodexTarget.displayTitle(thread) ?? "Untitled"
            let project = URL(fileURLWithPath: cwd).lastPathComponent
            guard cwd.hasPrefix("/"), URL(fileURLWithPath: cwd).standardizedFileURL.path != "/" else { continue }
            archives[token] = CodexTarget(id: id, cwd: cwd, title: title)
            rows.append(ChatRosterRow(ref: token, label: title, origin: resumeAll ? "codex" : "archive", detail: ChatWireText.label(project)))
        }
        next = result["nextCursor"] as? String
        if next != nil { rows.append(ChatRosterRow(ref: "next", label: "Older threads", origin: "browse")) }
        stack = path
        directory = rows
    }

    private(set) var writableRef: String?
    func resolve(_ token: String) -> CodexTarget? {
        token == ref ? target : archives[token]
    }

    func select(_ token: String?) -> Bool {
        let selected = token.flatMap { resolve($0) }
        guard token == nil || selected != nil else { return false }
        generation += 1
        selection = selected
        writableRef = token == ref || resumeAll ? token : nil
        history = []
        older = nil
        return true
    }

    func page(_ request: ChatHistory, reader: CodexAppServerClient) async throws -> ChatTranscript {
        guard let selection else { throw CodexTarget.unavailable }
        let stamp = generation
        let taken = max(0, request.cursor ?? 0)
        if taken == 0 { history = []; older = nil }
        if taken == 0 || (taken >= history.count && older != nil) {
            repeat {
                let data = try await reader.historyData(selection, cursor: older)
                guard stamp == generation else { throw CodexTarget.unavailable }
                history.insert(contentsOf: try CodexTarget.recent(data), at: 0)
                let cursor = try CodexJSON.object(data)["nextCursor"] as? String
                guard cursor == nil || cursor != older else { throw CodexTarget.unavailable }
                older = cursor
            } while history.count <= taken && older != nil
        }
        var result = CodexTarget.page(history, request: request)
        result.more = result.more || older != nil
        return result
    }
}

extension CodexAppServerClient {
    func threadList(cursor: String?) async throws -> Data {
        var params: [String: Any] = ["limit": 9, "archived": false, "sortKey": "updated_at"]
        params["cursor"] = cursor
        return try await request(method: "thread/list", params: params)
    }

    func historyData(_ target: CodexTarget, cursor: String?) async throws -> Data {
        var params: [String: Any] = ["threadId": target.id, "limit": 6,
                                     "sortDirection": "desc", "itemsView": "summary"]
        params["cursor"] = cursor
        return try await request(method: "thread/turns/list", params: params)
    }
}
