import Foundation

extension CodexAppServerClient {
    struct SidebarPage: Decodable {
        struct Receipt: Decodable {
            let unread: Bool
            private enum CodingKeys: CodingKey { case firstUnread }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                unread = fields.contains(.firstUnread) && (try? fields.decodeNil(forKey: .firstUnread)) == false
            }
        }
        var data: [CodexDirectory.Thread]
        var readStates: [String: Receipt]?
        var nextCursor: String?
    }

    func sidebarProjects() async throws -> [CodexProject] {
        var result = [CodexProject]()
        var cursor: String?
        repeat {
            let page = try await directoryProjects(cursor)
            guard page.nextCursor == nil || page.nextCursor != cursor else { throw CodexTarget.unavailable }
            result += page.data
            cursor = page.nextCursor
        } while cursor != nil && result.count < 500
        return result
    }

    func pinnedSection() async throws -> String? {
        struct Section: Decodable { let id, name: String }
        let data = try await request(method: "threadSection/list", params: [:])
        return try JSONDecoder().decode(CodexDirectory.Page<Section>.self, from: data)
            .data.first { $0.name == "Pinned" }?.id
    }

    func sidebarPage(limit: Int, cursor: String? = nil, section: String? = nil,
                     query: String? = nil, project: String? = nil, paths: [String]? = nil,
                     ids: [String]? = nil) async throws -> SidebarPage {
        var params: [String: Any] = ["limit": min(limit, 100), "archived": false,
            "sortKey": section == nil ? "updated_at" : "section_position",
            "sortDirection": section == nil ? "desc" : "asc"]
        params["cursor"] = cursor
        params["sectionId"] = section
        params["searchTerm"] = query
        params["projectId"] = project
        params["includedThreadIds"] = ids
        if let paths { params["cwd"] = paths; params["projectId"] = NSNull() }
        let data = try await request(method: "thread/list", params: params)
        return try JSONDecoder().decode(SidebarPage.self, from: data)
    }

    func changeThread(_ id: String, action: String, name: String?, pinned: String?) async throws {
        var params: [String: Any] = ["threadId": id]
        let method: String
        switch action {
        case "pin", "unpin":
            guard let pinned else { throw CodexTarget.unavailable }
            method = "thread/section/move"
            if action == "pin" { params["sectionId"] = pinned } else { params["sectionId"] = NSNull() }
        case "rename":
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.count <= 80 else { throw CodexTarget.unavailable }
            params["name"] = name
            method = "thread/name/set"
        case "archive": method = "thread/archive"
        default: throw CodexTarget.unavailable
        }
        _ = try await request(method: method, params: params)
    }
}
