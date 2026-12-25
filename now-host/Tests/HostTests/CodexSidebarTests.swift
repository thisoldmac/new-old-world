import XCTest
@testable import Host

final class CodexSidebarTests: XCTestCase {
    @MainActor func testLiveSidebarInventory() async throws {
        guard ProcessInfo.processInfo.environment["NOW_CODEX_DIRECTORY_QA"] == "1"
        else { throw XCTSkip("Reads the installed local Codex directory") }
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        func read(_ toggle: String? = nil) async throws -> [ChatRosterRow] {
            var rows = [ChatRosterRow]()
            while true {
                let ask = ChatChats(id: 1, navigator: "codex", toggle: toggle, cursor: rows.count)
                let page = try await library.sidebar.page(ask, library: library, reader: reader,
                                                          defaults: nil) { _ in nil }
                XCTAssertLessThan(try ControlMessageCodec.encode(.chatRoster(page)).count, ChatDeltaChunking.controlCap)
                rows += page.chats
                if !page.more || page.chats.isEmpty { return rows }
            }
        }
        let rows = try await read()
        let projects = rows.filter { $0.role == "project" }
        let threads = rows.filter { $0.role == "thread" }
        XCTAssertFalse(projects.isEmpty)
        let thread = try XCTUnwrap(threads.first { $0.project != nil })
        let project = try XCTUnwrap(projects.first { $0.ref == thread.project })
        let expanded = try await read(project.ref)
        XCTAssertTrue(expanded.contains { $0.ref == thread.ref && $0.parent == project.ref })
        print("Sidebar directory: \(projects.count) folders, \(threads.count) recent rows, linked project verified")
        if rows.contains(where: { $0.ref == "pinned" }) {
            let pins = try await read("pinned")
            XCTAssertTrue(pins.filter { $0.parent == "pinned" && $0.role == "thread" }.allSatisfy { $0.pinned == true })
        }
    }

    func testLegacyProjectIdentityRequiresAnUnambiguousRootOrAssignment() {
        let folders = ["one","two"].map { CodexProject(id: $0, name: "Library", roots: [.init(path: "/repo")]) }
        let records: [String: Any] = [
            "app-server-project-id-by-legacy-project-id-by-host": ["local:test": ["old":"two"]],
            "thread-project-assignments": ["known":["projectKind":"local","projectId":"old"]],
            "projectless-thread-ids": ["other"]
        ]
        let membership = CodexMembership.decode(records, host: "local:test")
        func thread(_ id: String, _ project: String? = nil) -> CodexDirectory.Thread {
            .init(id: id, cwd: "/repo", updatedAt: 1, projectId: project, name: nil, preview: nil)
        }
        XCTAssertNil(membership.project(thread("unknown"), in: folders))
        XCTAssertNil(membership.project(thread("other"), in: [folders[0]]))
        XCTAssertEqual(membership.project(thread("known"), in: folders), "two")
        XCTAssertEqual(membership.project(thread("known", "one"), in: folders), "one")
        XCTAssertEqual(membership.project(thread("unknown"), in: [folders[0]]), "one")
    }

    @MainActor func testSidebarGroupsSearchActionsAndOpaqueDraftSelection() async throws {
        let key = GuestKey(machine: try XCTUnwrap(GuestID("test")), session: UUID())
        let library = CodexLibrary(key: key)
        let projects = ["one","two"].map { ["id":$0,"name":"Same","roots":[["path":"/fixture"]]] as [String:Any] }
        let thread: [String:Any] = ["id":"sample","name":"Sample","updatedAt":1,"projectId":"one","cwd":"/fixture"]
        let transport = ScriptedCodexTransport(responses: [
            "project/list":Array(repeating:["data":projects],count:4),
            "threadSection/list":Array(repeating:["data":[["id":"p","name":"Pinned"]]],count:4),
            "thread/list":Array(repeating:["data":[thread]],count:12)
        ])
        let reader = CodexAppServerClient(transport: transport, projectsEnabled: true)
        func list(_ query: String? = nil, toggle: String? = nil) async throws -> [ChatRosterRow] {
            try await library.sidebar.page(ChatChats(id: 1, navigator: "codex", query: query, toggle: toggle),
                library: library, reader: reader, defaults: nil) { _ in "running" }.chats
        }
        let first = try await list()
        let folders = first.filter { $0.role == "project" }
        XCTAssertEqual(Set(folders.map(\.label)).count, 2)
        let folder = try XCTUnwrap(folders.first)
        XCTAssertEqual(library.resolve(try XCTUnwrap(folder.draft))?.newProject, "one")
        let opened = try await list(toggle: folder.ref)
        let row = try XCTUnwrap(opened.first { $0.parent == folder.ref })
        XCTAssertEqual(row.activity, "running")
        XCTAssertEqual(row.ref, first.first { $0.parent == "recent" }?.ref)
        XCTAssertTrue(library.select(row.ref))
        let found = try await list("Sample")
        XCTAssertEqual(found.last?.detail, folder.label)
        XCTAssertEqual(found.last?.ref, row.ref)
        XCTAssertTrue(transport.snapshot().contains { ($0["params"] as? [String:Any])?["searchTerm"] as? String == "Sample" })
        XCTAssertFalse(library.sidebar.canManage(ChatOpen(id: 3, action: "archive", ref: folder.ref)))
        let target = try XCTUnwrap(library.resolve(row.ref))
        for action in ["rename", "pin", "archive"] {
            try await library.sidebar.manage(ChatOpen(id: 2, action: action, name: "Changed", ref: row.ref),
                                             target: target, reader: reader)
        }
        XCTAssertEqual(transport.snapshot().suffix(3).compactMap { $0["method"] as? String },
                       ["thread/name/set","thread/section/move","thread/archive"])
        XCTAssertEqual(library.selection, target)
        await reader.stopServer()
    }
}
