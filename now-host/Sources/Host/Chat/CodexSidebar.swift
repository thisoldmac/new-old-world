import Foundation

/// Freeze one projection across wire frames. Expansion belongs to the machine,
/// while all navigation and draft references expire with its library grant.
@MainActor
final class CodexSidebar {
    typealias Thread = CodexDirectory.Thread
    private var projects: [CodexProject] = []
    private var membership = CodexMembership()
    private var section: String?
    private var groups = [String: String]()
    private var offsets = [String: Int]()
    private var expanded = Set(["projects", "recent"])
    private var snapshot = [ChatRosterRow]()
    private var unread = Set<String>()
    private var search = ""
    private var refreshed: Date?
    private var loading = false
    var failed = Set<String>()

    func canManage(_ request: ChatOpen) -> Bool {
        guard let row = snapshot.first(where: { $0.role == "thread" && $0.ref == request.ref })
        else { return false }
        switch request.action {
        case "pin": return row.pinned == false
        case "unpin": return row.pinned == true
        case "rename", "archive": return true
        default: return false
        }
    }

    func manage(_ request: ChatOpen, target: CodexTarget, reader: CodexAppServerClient) async throws {
        guard let action = request.action, canManage(request) else { throw CodexTarget.unavailable }
        try await reader.changeThread(target.id, action: action, name: request.name, pinned: section)
    }

    func page(_ ask: ChatChats, library: CodexLibrary, reader: CodexAppServerClient,
              defaults: UserDefaults?, activity: (String) -> String?) async throws -> ChatRoster {
        guard !loading else { throw CodexTarget.unavailable }
        loading = true
        defer { loading = false }
        let start = max(0, ask.cursor ?? 0)
        if start == 0 {
            let key = "Chat.expanded." + library.key.machine.slug
            if let saved = defaults?.stringArray(forKey: key) { expanded = Set(saved) }
            if let token = ask.toggle, let group = groups[token] {
                if token.hasPrefix("m") {
                    offsets[group] = (offsets[group] ?? 0) + limit(group)
                } else if token.hasPrefix("b") {
                    offsets[group] = max(0, (offsets[group] ?? 0) - limit(group))
                } else {
                    if !expanded.insert(group).inserted { expanded.remove(group) }
                    defaults?.set(Array(expanded), forKey: key)
                }
            }
            let query = String((ask.query ?? "").prefix(80))
            if query != search { offsets["results"] = 0; search = query }
            try await refreshProjects(reader, allowRefresh: ask.toggle?.isEmpty != false)
            unread.removeAll()
            groups.removeAll(keepingCapacity: true)
            let rows = try await build(library, reader: reader)
            snapshot = rows.map { value in
                var row = value
                if row.role == "thread", let target = library.resolve(row.ref) {
                    row.current = library.selection == target ? true : nil
                    row.activity = activity(target.id) ?? (failed.contains(target.id) ? "failed" : row.activity)
                }
                return row
            }
        }
        var answer = ChatRoster(id: ask.id, chats: [], more: false, navigator: "codex")
        for row in snapshot.dropFirst(start).prefix(ChatWireService.rosterRows) {
            answer.chats.append(row)
            guard try ControlMessageCodec.encode(.chatRoster(answer)).count < ChatDeltaChunking.controlCap - 96
            else { answer.chats.removeLast(); break }
        }
        answer.more = start + answer.chats.count < snapshot.count
        return answer
    }

    private func limit(_ key: String) -> Int {
        switch key {
        case "results": return 24
        case "projects": return 20
        case "recent": return 10
        default: return 5
        }
    }

    private func group(_ id: String, _ name: String) -> ChatRosterRow {
        groups[id] = id
        return ChatRosterRow(ref: id, label: name, origin: "browse", role: "section",
                             expanded: expanded.contains(id) || id == "results")
    }

    private func slice(_ rows: [ChatRosterRow], id: String, parent: String) -> [ChatRosterRow] {
        let size = limit(id)
        let start = min(offsets[id] ?? 0, max(0, (rows.count - 1) / size * size))
        offsets[id] = start
        var page = Array(rows.dropFirst(start).prefix(size))
        func action(_ prefix: String, _ title: String) -> ChatRosterRow {
            let ref = prefix + String(parent.suffix(7))
            groups[ref] = id
            return ChatRosterRow(ref: ref, label: title, origin: "browse", role: "more")
        }
        if start > 0 { page.insert(action("b", "Previous..."), at: 0) }
        if rows.count > start + size { page.append(action("m", "Show more...")) }
        if page.isEmpty {
            let message = id == "results" ? "No matches" : id == "projects" ? "No projects" : "No threads"
            page = [ChatRosterRow(ref: "empty", label: message, origin: "browse", role: "empty")]
        }
        return page.map { var item = $0; item.parent = parent; return item }
    }

    private func fetch(_ reader: CodexAppServerClient, key: String,
                       project: CodexProject?) async throws -> [Thread] {
        let wanted = (offsets[key] ?? 0) + limit(key) + 1
        var matches = [String: Thread]()
        func collect(_ page: CodexAppServerClient.SidebarPage) {
            for thread in page.data {
                if let project, membership.project(thread, in: projects) != project.id { continue }
                matches[thread.id] = thread
                if page.readStates?[thread.id]?.unread == true { unread.insert(thread.id) }
            }
        }
        if let project {
            let paths = project.roots.map(\.path)
            for legacy in [false, true] {
                if legacy && paths.isEmpty { continue }
                var cursor: String?
                var count = 0
                repeat {
                    let page = try await reader.sidebarPage(limit: max(32, wanted), cursor: cursor,
                        project: legacy ? nil : project.id, paths: legacy ? paths : nil)
                    let old = matches.count
                    collect(page)
                    count += matches.count - old
                    guard page.nextCursor != cursor else { break }
                    cursor = page.nextCursor
                } while cursor != nil && count < wanted
            }
            let assigned = membership.assigned.filter { $0.value == project.id }.keys.sorted()
            for start in stride(from: 0, to: assigned.count, by: 100) {
                collect(try await reader.sidebarPage(limit: 100, ids: Array(assigned.dropFirst(start).prefix(100))))
            }
            return matches.values.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
        }
        var ordered = [Thread]()
        var cursor: String?
        repeat {
            let page = try await reader.sidebarPage(limit: wanted, cursor: cursor,
                section: key == "pinned" ? section : nil, query: key == "results" ? search : nil)
            collect(page)
            ordered += page.data
            guard cursor != page.nextCursor else { break }
            cursor = page.nextCursor
        } while cursor != nil && ordered.count < wanted
        return ordered
    }

    private func refreshProjects(_ reader: CodexAppServerClient, allowRefresh: Bool) async throws {
        guard refreshed == nil || (allowRefresh && (refreshed?.timeIntervalSinceNow ?? 0) < -15) else { return }
        let directory = try await reader.sidebarProjects()
        membership = await Task.detached { CodexMembership.desktop() }.value
        let order = membership.order
        projects = directory.sorted {
            (order.firstIndex(of: $0.id) ?? Int.max) < (order.firstIndex(of: $1.id) ?? Int.max)
        }
        section = try? await reader.pinnedSection()
        refreshed = Date()
    }

    private func projectRows(_ library: CodexLibrary) -> [ChatRosterRow] {
        let counts = Dictionary(grouping: projects, by: { ChatWireText.label($0.name) })
        var seen = [String: Int]()
        return projects.map { project in
            var row = library.sidebarRow(project)
            row.expanded = expanded.contains(project.id)
            if (counts[row.label]?.count ?? 0) > 1 {
                seen[row.label, default: 0] += 1
                row.label = String(row.label.prefix(24)) + " (" + String(seen[row.label, default: 1]) + ")"
            }
            return row
        }
    }

    private var destinations = [ChatProjectRow]()

    func projectPage(_ request: ChatProjects, library: CodexLibrary,
                     reader: CodexAppServerClient) async throws -> ChatProjectRoster {
        let start = max(0, request.cursor ?? 0)
        if start == 0 {
            try await refreshProjects(reader, allowRefresh: false)
            destinations = [library.projectlessRow()] + projectRows(library).map {
                ChatProjectRow(ref: $0.ref, label: $0.label, draft: $0.draft)
            }
        }
        let page = destinations.dropFirst(start).prefix(ChatWireService.rosterRows)
        return ChatProjectRoster(id: request.id, projects: Array(page), more: start + page.count < destinations.count)
    }

    private func build(_ library: CodexLibrary, reader: CodexAppServerClient) async throws -> [ChatRosterRow] {
        let folders = projectRows(library)
        for (row, project) in zip(folders, projects) { groups[row.ref] = project.id }
        func threads(_ key: String, project: CodexProject? = nil) async throws -> [ChatRosterRow] {
            let matches = try await fetch(reader, key: key, project: project)
            return matches.compactMap { item in
                guard item.cwd.hasPrefix("/"), item.cwd != "/" else { return nil }
                let id = membership.project(item, in: projects)
                let folder = folders.first { groups[$0.ref] == id }
                let title = CodexTarget.displayTitle(["name": item.name ?? "", "preview": item.preview ?? ""]) ?? "Untitled"
                let target = CodexTarget(id: item.id, cwd: item.cwd, title: title)
                let ref = library.register(target)
                var row = ChatRosterRow(ref: ref, label: ChatWireText.label(title), origin: "codex",
                    project: folder?.ref, detail: folder?.label ?? ChatWireText.label(target.project), role: "thread")
                if let section, item.section == nil || item.section?.id == section {
                    row.pinned = item.section?.id == section
                }
                if item.status?.type == "active" { row.activity = "running" }
                else if item.status?.type == "systemError" { row.activity = "failed" }
                else if unread.contains(item.id) { row.activity = "unread" }
                let full = [item.name, item.preview].compactMap { $0?.split(whereSeparator: \.isNewline).first }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? title
                row.title = String(CloudText.displayable(full).prefix(80))
                return row
            }
        }
        var rows = [ChatRosterRow]()
        if search.isEmpty {
            if section != nil {
                rows.append(group("pinned", "Pinned"))
                if expanded.contains("pinned") {
                    rows += slice(try await threads("pinned"), id: "pinned", parent: "pinned")
                }
            }
            rows.append(group("projects", "Projects"))
        } else {
            rows.append(group("results", "Search Results"))
        }
        if expanded.contains("projects") || !search.isEmpty {
            let visible = search.isEmpty ? slice(folders, id: "projects", parent: "projects") :
                folders.filter { $0.label.localizedCaseInsensitiveContains(search) }.prefix(20).map { var row = $0; row.parent = "results"; return row }
            for folder in visible {
                rows.append(folder)
                if folder.expanded == true, let id = groups[folder.ref],
                   let project = projects.first(where: { $0.id == id }) {
                    rows += slice(try await threads(id, project: project), id: id, parent: folder.ref)
                }
            }
        }
        if search.isEmpty { rows.append(group("recent", "Recent")) }
        let key = search.isEmpty ? "recent" : "results"
        if !search.isEmpty || expanded.contains(key) {
            rows += slice(try await threads(key), id: key, parent: key)
        }
        return rows
    }
}
