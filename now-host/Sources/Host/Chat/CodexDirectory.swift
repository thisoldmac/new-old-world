import Foundation

struct CodexProject: Decodable, Sendable {
    struct Root: Decodable { let path: String }
    let id: String
    let name: String
    let roots: [Root]

    var draftRoot: String? {
        guard roots.count == 1, let path = roots.first?.path, path.hasPrefix("/"),
              URL(fileURLWithPath: path).standardizedFileURL.path != "/" else { return nil }
        return path
    }
}

/// Page checkpoints retain cursors and unconsumed rows from both feeds.
/// Older desktop threads can have a workspace but no project ID.
struct CodexDirectory: Sendable {
    enum Entry { case project(CodexProject), thread(CodexTarget) }
    struct Thread: Decodable, Sendable {
        let id: String
        let cwd: String
        let updatedAt: Int
        let projectId: String?
        let name: String?
        let preview: String?
        struct Section: Decodable { let id: String }
        struct Status: Decodable { let type: String }
        var section: Section?
        var status: Status?
    }
    struct Page<Row: Decodable & Sendable>: Decodable, Sendable {
        let data: [Row]
        let nextCursor: String?
    }
    private struct Feed: Sendable {
        var cursor: String?
        var finished = false
        var rows: ArraySlice<Thread> = []
        var hasMore: Bool { !finished || !rows.isEmpty }

        mutating func fill(_ reader: CodexAppServerClient, project: CodexProject?, legacy: Bool) async throws {
            guard rows.isEmpty, !finished else { return }
            let page = try await reader.directoryThreads(cursor, project: project, legacy: legacy)
            guard page.nextCursor == nil || page.nextCursor != cursor else { throw CodexTarget.unavailable }
            cursor = page.nextCursor
            finished = cursor == nil
            rows = page.data.filter { thread in
                guard let project else { return true }
                if legacy {
                    return thread.projectId == nil && project.roots.contains { $0.path == thread.cwd }
                }
                return project.id == thread.projectId
            }[...]
        }
    }
    static let limit = 9
    var choosingRoot = false
    let isProjects: Bool
    let project: CodexProject?
    private var primary = Feed()
    private var legacy = Feed()
    var hasMore: Bool { primary.hasMore || legacy.hasMore }

    static func projects(_ cursor: String?) -> Self {
        Self(isProjects: true, project: nil, primary: Feed(cursor: cursor), legacy: Feed(finished: true))
    }
    static func threads(_ project: CodexProject?) -> Self {
        Self(isProjects: false, project: project, legacy: Feed(finished: project?.roots.isEmpty != false))
    }

    mutating func read(_ reader: CodexAppServerClient) async throws -> [Entry] {
        if isProjects {
            let page = try await reader.directoryProjects(primary.cursor)
            guard page.nextCursor == nil || page.nextCursor != primary.cursor else { throw CodexTarget.unavailable }
            primary.cursor = page.nextCursor
            primary.finished = primary.cursor == nil
            return page.data.prefix(Self.limit).map(Entry.project)
        }
        var entries: [Entry] = []
        // The project action shares the twelve-row roster with Back,
        // Home and Next. Leave its seat before consuming either feed.
        let capacity = Self.limit - (project?.draftRoot == nil ? 0 : 1)
        for _ in 0..<capacity {
            try await primary.fill(reader, project: project, legacy: false)
            try await legacy.fill(reader, project: project, legacy: true)
            let first = primary.rows.first?.updatedAt ?? Int.min
            let second = legacy.rows.first?.updatedAt ?? Int.min
            guard let thread = first >= second ? primary.rows.popFirst() : legacy.rows.popFirst() else { break }
            guard thread.cwd.hasPrefix("/"), URL(fileURLWithPath: thread.cwd).standardizedFileURL.path != "/" else { continue }
            let title = CodexTarget.displayTitle(["name": thread.name ?? "", "preview": thread.preview ?? ""])
            entries.append(.thread(CodexTarget(id: thread.id, cwd: thread.cwd, title: title)))
        }
        return entries
    }
}

extension CodexAppServerClient {
    func directoryProjects(_ cursor: String?) async throws -> CodexDirectory.Page<CodexProject> {
        var params: [String: Any] = ["limit": CodexDirectory.limit]
        params["cursor"] = cursor
        let data = try await request(method: "project/list", params: params)
        return try JSONDecoder().decode(CodexDirectory.Page<CodexProject>.self, from: data)
    }

    func directoryThreads(_ cursor: String?, project: CodexProject?, legacy: Bool) async throws
        -> CodexDirectory.Page<CodexDirectory.Thread> {
        var params: [String: Any] = ["limit": CodexDirectory.limit, "archived": false, "sortKey": "updated_at"]
        params["cursor"] = cursor
        if let project {
            if legacy {
                params["projectId"] = NSNull()
                params["cwd"] = project.roots.map(\.path)
            } else {
                params["projectId"] = project.id
            }
        }
        let data = try await request(method: "thread/list", params: params)
        return try JSONDecoder().decode(CodexDirectory.Page<CodexDirectory.Thread>.self, from: data)
    }
}
