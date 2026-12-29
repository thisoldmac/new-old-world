import Foundation

/// One connection's directory. The Mac gets opaque navigation and thread
/// refs. Codex cursors, paths and thread identifiers stay on the host.
@MainActor
final class CodexLibrary {
    let key: GuestKey
    let sidebar = CodexSidebar()
    private weak var desktopObserver: Session?
    private var lastMode: ChatDesktopMode?

    func observeDesktop(on session: Session, current: ChatDesktopMode) {
        guard session.guestKey == key else { return }
        desktopObserver = session
        lastMode = current
    }

    func desktopChanged(_ mode: ChatDesktopMode) {
        guard let observer = desktopObserver, observer.guestKey == key, lastMode != mode else { return }
        lastMode = mode
        observer.send(.chatDesktop(ChatDesktop(desktopMode: mode)))
    }

    func sidebarToken(_ identity: String) -> String {
        if let token = tokens[identity] { return token }
        let token = mint()
        tokens[identity] = token
        return token
    }

    func sidebarRow(_ project: CodexProject) -> ChatRosterRow {
        let ref = sidebarToken("project:" + project.id)
        var row = ChatRosterRow(ref: ref, label: ChatWireText.label(project.name), origin: "browse", role: "project")
        if let root = project.draftRoot {
            let draft = sidebarToken("draft:" + project.id)
            if archives[draft]?.newProject != project.id {
                archives[draft] = CodexTarget(id: UUID().uuidString, cwd: root, newProject: project.id)
            }
            row.draft = draft
        }
        return row
    }

    func destinations(_ project: CodexProject, row: ChatRosterRow) -> [ChatProjectRow] {
        guard project.roots.count > 1 else {
            return [ChatProjectRow(ref: row.ref, label: row.label, draft: row.draft)]
        }
        return project.roots.enumerated().compactMap { index, root in
            let single = CodexProject(id: project.id, name: project.name, roots: [root])
            guard let path = single.draftRoot else { return nil }
            let ref = sidebarToken("root:" + project.id + ":" + path)
            if archives[ref] == nil {
                archives[ref] = CodexTarget(id: UUID().uuidString, cwd: path, newProject: project.id)
            }
            let label = String(row.label.prefix(12)) + " " + String(index + 1) + " " +
                URL(fileURLWithPath: path).lastPathComponent
            return ChatProjectRow(ref: ref, label: ChatWireText.label(label), draft: ref)
        }
    }

    func projectlessRow() -> ChatProjectRow {
        let ref = sidebarToken("projectless")
        if archives[ref] == nil {
            let id = UUID().uuidString
            let folder = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Lab/NOW/Chats").appendingPathComponent(id)
            archives[ref] = CodexTarget(id: id, cwd: folder.path, projectlessDraft: true)
        }
        return ChatProjectRow(ref: "none", label: "No project", draft: ref)
    }

    func register(_ target: CodexTarget) -> String {
        let ref = sidebarToken(target.id)
        archives[ref] = target
        return ref
    }
    private(set) var selection: CodexTarget?
    private var directory: [ChatRosterRow]?
    private var archives: [String: CodexTarget] = [:]
    private var tokens: [String: String] = [:]
    private var projects: [String: CodexProject] = [:]
    private var pages: [CodexDirectory] = []
    private var following: CodexDirectory?
    private var navigating = false
    private struct Snapshot {
        var rows = [ChatTranscriptRow]()
        var older: String?
        var revision = UUID().uuidString
        var observation: CodexTurnObservation?
        var state: String? { observation?.state }
        var headCount = 0
        var headCursor: String?
        var commandPages: [String: String] = [:]
        var query: String?
    }
    private var snapshots: [ChatHistory.View: Snapshot] = [:]
    private var previousConversation: Snapshot?
    private var reading = false
    private var lastTurn: [ChatTranscriptRow]?
    var recentRows: [ChatTranscriptRow] {
        lastTurn ?? Array((snapshots[.conversation]?.rows ?? []).suffix(ChatWireService.historyRows))
    }

    func remember(_ rows: [ChatTranscriptRow], for target: CodexTarget) {
        guard selection == target else { return }
        lastTurn = rows
    }
    private var generation = 0
    private var serial = Int.random(in: 1...1_000_000_000)
    private func mint() -> String {
        serial += 1
        return "x" + String(serial, radix: 36)
    }

    init(key: GuestKey) { self.key = key }

    var home: [ChatRosterRow] { [
        ChatRosterRow(ref: "browse", label: "Codex threads...", origin: "browse"),
        ChatRosterRow(ref: "projects", label: "Codex projects...", origin: "browse")
    ] }

    var listing: [ChatRosterRow]? {
        directory?.map { row in
            var copy = row
            if let selected = selection, archives[row.ref] == selected { copy.current = true }
            return copy
        }
    }

    func canNavigate(_ action: String) -> Bool {
        (directory ?? home).contains { $0.origin == "browse" && $0.ref == action }
    }

    private func leaveDirectory() {
        directory = nil
        archives = [:]
        projects = [:]
        pages = []
        following = nil
    }

    func resetToChats() {
        _ = select(nil)
        leaveDirectory()
    }

    private func draftRow(_ project: CodexProject, label: String) -> ChatRosterRow? {
        guard let root = project.draftRoot else { return nil }
        let token = mint()
        archives[token] = CodexTarget(id: UUID().uuidString, cwd: root, newProject: project.id)
        return ChatRosterRow(ref: token, label: ChatWireText.label(label), origin: "codex",
                             detail: ChatWireText.label(project.name))
    }

    func navigate(_ action: String, reader: CodexAppServerClient) async throws {
        guard !navigating, canNavigate(action) else { throw CodexTarget.unavailable }
        navigating = true
        defer { navigating = false }
        var path = pages
        switch action {
        case "home":
            leaveDirectory()
            return
        case "new":
            var picker = CodexDirectory.projects(nil)
            picker.choosingRoot = true
            path.append(picker)
        case "browse": path = [.threads(nil)]
        case "projects": path = [.projects(nil)]
        case "back", "parent": path.removeLast()
        case "next":
            guard let following else { throw CodexTarget.unavailable }
            path.append(following)
        default:
            guard let project = projects[action] else { throw CodexTarget.unavailable }
            path.append(.threads(project))
        }
        guard var page = path.last else { throw CodexTarget.unavailable }
        let revision = generation
        let entries = try await page.read(reader)
        guard generation == revision else { throw CodexTarget.unavailable }
        let parent = path.dropLast().last
        let nested = page.project != nil
        var rows = [ChatRosterRow(ref: "home", label: "Back to Chats", origin: "browse")]
        if let parent {
            if page.choosingRoot && !parent.choosingRoot {
                rows.append(ChatRosterRow(ref: "back", label: parent.isProjects ? "Back to projects" : "Back to threads", origin: "browse"))
            } else if nested && parent.isProjects {
                rows.append(ChatRosterRow(ref: "parent", label: "Back to projects", origin: "browse"))
            } else {
                rows.append(ChatRosterRow(ref: "back", label: page.isProjects ? "Previous projects" : "Newer threads", origin: "browse"))
            }
        }
        archives = [:]
        projects = [:]
        if let project = page.project {
            if let draft = draftRow(project, label: "New Codex thread") { rows.append(draft) }
        } else if !page.choosingRoot {
            rows.append(ChatRosterRow(ref: "new", label: "New Codex thread...", origin: "browse"))
        }
        let firstEntry = rows.count
        for entry in entries {
            switch entry {
            case .project(let project) where page.choosingRoot:
                if let draft = draftRow(project, label: "New in " + project.name) { rows.append(draft) }
            case .project(let project):
                let token = mint()
                projects[token] = project
                rows.append(ChatRosterRow(ref: token, label: ChatWireText.label(project.name), origin: "browse"))
            case .thread(let target):
                let token = tokens[target.id] ?? mint()
                tokens[target.id] = token
                archives[token] = target
                rows.append(ChatRosterRow(ref: token, label: target.title ?? "Untitled",
                    origin: "codex", detail: ChatWireText.label(page.project?.name ?? target.project)))
            }
        }
        following = page.hasMore ? page : nil
        if page.hasMore {
            rows.append(ChatRosterRow(ref: "next", label: page.isProjects ? "More projects" : "Older threads", origin: "browse"))
        } else if rows.count == firstEntry && page.choosingRoot {
            rows[rows.count - 1].label = "No eligible projects - Back"
        } else if entries.isEmpty && page.project != nil && page.project?.draftRoot == nil {
            rows[rows.count - 1].label = "No threads - Back"
        }
        pages = path
        directory = rows
    }

    private(set) var writableRef: String?
    func resolve(_ token: String) -> CodexTarget? {
        archives[token]
    }

    func select(_ token: String?) -> Bool {
        let selected = token.flatMap { resolve($0) }
        guard token == nil || selected != nil else { return false }
        generation += 1
        selection = selected
        writableRef = token
        lastTurn = nil
        snapshots.removeAll()
        previousConversation = nil
        return true
    }

    /// Preserve the editor's opaque ref when a first send creates the
    /// durable thread. Opening the project again offers a fresh draft.
    func materialize(_ draft: CodexTarget, as thread: CodexTarget, ref: String, prompt: String) {
        guard draft.isDraft, draft.cwd == thread.cwd else { return }
        tokens[thread.id] = ref
        if draft.projectlessDraft { tokens["projectless"] = nil }
        if let project = draft.newProject { tokens["draft:" + project] = nil }
        if selection == draft { selection = thread }
        guard archives[ref] == draft else { return }
        archives[ref] = thread
        if let row = directory?.firstIndex(where: { $0.ref == ref }), var fresh = directory?[row] {
            directory?[row].label = ChatWireText.label(prompt)
            fresh.ref = mint()
            archives[fresh.ref] = CodexTarget(id: UUID().uuidString, cwd: draft.cwd, newProject: draft.newProject)
            directory?.insert(fresh, at: row)
        }
    }

    func page(_ request: ChatHistory, reader: CodexAppServerClient) async throws -> ChatTranscript {
        guard let selection else { throw CodexTarget.unavailable }
        if selection.isDraft {
            return ChatTranscript(id: request.id, rows: [], more: false)
        }
        guard !reading else { throw CodexTarget.unavailable }
        reading = true
        defer { reading = false }
        let stamp = generation
        let taken = max(0, request.cursor ?? 0)
        let view = request.view ?? .conversation
        let live = view == .conversation && request.since != nil
        // The guest may scroll while the replacement is in flight, or
        // lose the reply. Keep its last acknowledged window until the
        // next request tells us which revision it actually displayed.
        var previous = snapshots[view]
        if live, let revision = request.since, !revision.isEmpty, revision != previous?.revision {
            if revision == previousConversation?.revision { previous = previousConversation }
            else if taken > 0 { throw CodexTarget.unavailable }
        }
        // Build privately. A failed probe must leave older pages usable.
        var page = Snapshot()
        if taken > 0, let previous, previous.query == request.query {
            page = previous
        } else {
            page.query = request.query
        }
        var seen = Set<String>()
        if view == .output, let call = request.query, !call.isEmpty {
            if taken == 0 || previous?.query != request.query {
                let cursor = snapshots[.conversation]?.commandPages[call]
                let data = try await reader.historyData(selection, cursor: cursor, full: true)
                guard stamp == generation, self.selection == selection else { throw CodexTarget.unavailable }
                page.rows = try WorkbenchHistory.codex(data, view: view, query: call)
                if page.rows.isEmpty {
                    page.rows = CodexTarget.lines("Output unavailable for this command.", kind: "note")
                }
                snapshots[view] = page
            }
            return CodexTarget.outputPage(page.rows, request: request)
        }
        while page.rows.count <= taken && (page.older != nil || page.rows.isEmpty) {
            let data: Data
            if live && page.older == nil {
                // Desktop summary pages omit commentary and commands, sometimes
                // the entire active turn. Use its own cursor to page backwards.
                do {
                    data = try await reader.latestOwnerHistory(selection.id)
                } catch {
                    try Task.checkCancellation()
                    // Never downgrade an already visible turn to a bare prompt.
                    guard previous == nil else { throw error }
                    data = try await reader.historyData(selection, cursor: nil)
                }
            } else {
                data = try await reader.historyData(selection, cursor: page.older,
                    full: live || (view != .conversation && view != .search))
            }
            guard stamp == generation, self.selection == selection else { throw CodexTarget.unavailable }
            let rows = try view == .conversation ? CodexTarget.recent(data, activity: live)
                : WorkbenchHistory.codex(data, view: view, query: request.query)
            if live, let origin = page.older {
                for row in rows {
                    if let call = row.call { page.commandPages[call] = origin }
                }
            }
            let object = try CodexJSON.object(data)
            let cursor = object["nextCursor"] as? String
            if let cursor {
                guard cursor != page.older, seen.insert(cursor).inserted else { throw CodexTarget.unavailable }
            }
            if page.older == nil && live {
                let newest = (object["data"] as? [[String: Any]])?.first
                page.observation = newest.map {
                    CodexTurnObservation(turn: $0, previous: snapshots[view]?.observation,
                                         now: Date().timeIntervalSince1970)
                }
                page.headCount = rows.count
                page.headCursor = cursor
            }
            page.rows.insert(contentsOf: rows, at: 0)
            page.older = cursor
            if cursor == nil { break }
        }
        if live, taken == 0, let previous {
            if previous.revision == request.since, previous.observation?.id == page.observation?.id,
               previous.headCursor == page.headCursor, previous.headCount == page.headCount,
               previous.rows.suffix(page.headCount).elementsEqual(page.rows.suffix(page.headCount)) {
                // Items without display rows can advance between polls. Retain
                // their watermark so identical reads cannot renew activity.
                if snapshots[view]?.revision == previous.revision {
                    snapshots[view]?.observation = page.observation
                }
                return ChatTranscript(revision: previous.revision, unchanged: true, state: page.state,
                                      id: request.id, rows: [], more: false)
            }
            if page.rows.isEmpty && !previous.rows.isEmpty { throw CodexTarget.unavailable }
        }
        if live && taken == 0 { previousConversation = previous }
        snapshots[view] = page
        if view == .conversation && taken == 0 { lastTurn = nil }
        var result = CodexTarget.page(page.rows, request: request)
        result.more = result.more || page.older != nil
        if live {
            result.revision = page.revision
            result.state = page.state
        }
        return result
    }
}

extension CodexAppServerClient {
    func historyData(_ target: CodexTarget, cursor: String?, full: Bool = false) async throws -> Data {
        var params: [String: Any] = ["threadId": target.id, "limit": 6,
                                     "sortDirection": "desc", "itemsView": "summary"]
        if full { params["limit"] = 1; params["itemsView"] = "full"; params["deferImages"] = true }
        params["cursor"] = cursor
        return try await request(method: "thread/turns/list", params: params)
    }
}

/// An independent app-server reconstructs an open Desktop rollout as
/// interrupted. Observe only item metadata, never acquire the writer or
/// replay a submission. A quiet reader is not proof of a stopped turn.
struct CodexTurnObservation {
    private static let activityWindow: TimeInterval = 90
    let id: String?
    private let itemCount: Int
    private let lastActivity: TimeInterval?
    let state: String?

    init(turn: [String: Any], previous: Self?, now: TimeInterval) {
        let turnID = turn["id"] as? String
        let items = turn["items"] as? [[String: Any]] ?? []
        id = turnID
        itemCount = items.count
        guard turn["status"] as? String == "interrupted" else {
            lastActivity = nil
            switch turn["status"] as? String {
            case "inProgress": state = "running"
            case "completed": state = "completed"
            case "failed": state = "failed"
            default: state = nil
            }
            return
        }
        if turn["completedAt"] is NSNumber {
            lastActivity = nil
            state = "interrupted"
            return
        }
        // A partial final answer is not proof of either execution or success.
        if items.contains(where: { $0["phase"] as? String == "final_answer" }) {
            lastActivity = nil
            state = "unconfirmed"
            return
        }
        var latest: TimeInterval?
        if let previous, let turnID, !turnID.isEmpty, previous.id == turnID {
            latest = previous.lastActivity
            if items.count > previous.itemCount { latest = now }
        }
        // On the first read after restart there is no previous snapshot.
        // Item times are milliseconds, unlike the turn's epoch seconds.
        for item in items where item["type"] as? String != "userMessage" {
            for field in ["completedAtMs", "startedAtMs"] {
                guard let ms = item[field] as? NSNumber else { continue }
                let time = ms.doubleValue / 1000
                if time <= now && time > (latest ?? 0) { latest = time }
            }
        }
        lastActivity = latest
        if let latest, now >= latest, now - latest <= Self.activityWindow {
            state = "running"
        } else {
            state = "unconfirmed"
        }
    }
}
