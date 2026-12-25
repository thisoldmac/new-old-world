import Foundation
import SQLite3

/// Older Desktop builds assigned threads before app-server owned projects.
/// Read just the local ID bridge. Never use a Desktop hint to mint a path,
/// grant access or introduce a thread missing from the authorized server.
struct CodexMembership: Sendable {
    var assigned: [String: String] = [:]
    var excluded: Set<String> = []
    var order: [String] = []

    func project(_ thread: CodexDirectory.Thread, in projects: [CodexProject]) -> String? {
        if let id = thread.projectId { return id }
        if excluded.contains(thread.id) { return nil }
        if let id = assigned[thread.id] { return id }
        let matches = projects.filter { $0.roots.contains { $0.path == thread.cwd } }
        return matches.count == 1 ? matches.first?.id : nil
    }

    static func desktop(home: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex")) -> Self {
        var db: OpaquePointer?
        let path = home.appendingPathComponent(".codex-global-state.sqlite").path
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return Self() }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
        SELECT key,value FROM settings WHERE scope='global' AND key IN
        ('thread-project-assignments','app-server-project-id-by-legacy-project-id-by-host',
         'projectless-thread-ids','project-order','thread-project-membership-host-ids')
        """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return Self() }
        var fields = [String: Any]()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let key = sqlite3_column_text(statement, 0), let value = sqlite3_column_text(statement, 1)
            else { continue }
            fields[String(cString: key)] = try? JSONSerialization.jsonObject(with: Data(String(cString: value).utf8))
        }
        return decode(fields, host: "local:" + home.path)
    }

    static func decode(_ fields: [String: Any], host: String) -> Self {
        let bridge = fields["app-server-project-id-by-legacy-project-id-by-host"] as? [String: [String: String]]
        let ids = bridge?[host] ?? [:]
        let hosts = fields["thread-project-membership-host-ids"] as? [String: String] ?? [:]
        var result = Self()
        result.order = (fields["project-order"] as? [String] ?? []).map { ids[$0] ?? $0 }
        result.excluded = Set(fields["projectless-thread-ids"] as? [String] ?? [])
        for (id, value) in fields["thread-project-assignments"] as? [String: [String: Any]] ?? [:] {
            guard value["projectKind"] as? String == "local", (hosts[id] ?? "local") == "local",
                  let project = value["projectId"] as? String else { result.excluded.insert(id); continue }
            result.assigned[id] = ids[project] ?? project
        }
        return result
    }
}
