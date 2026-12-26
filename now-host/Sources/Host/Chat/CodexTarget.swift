import Foundation

struct CodexTarget: Equatable, Sendable {
    let id: String
    let cwd: String
    var title: String? = nil
    // A local draft has no Codex ID until the first submitted turn.
    var newProject: String? = nil
    var projectlessDraft = false
    var isDraft: Bool { projectlessDraft || newProject != nil }
    var project: String { URL(fileURLWithPath: cwd).lastPathComponent }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.cwd == rhs.cwd && lhs.newProject == rhs.newProject && lhs.projectlessDraft == rhs.projectlessDraft
    }

    // thread/list and thread/read can use different spellings of the same
    // directory (notably /var and /private/var). Only resolve aliases at
    // the app-server boundary. UI equality must stay cheap and stable.
    func matchesDirectory(_ path: String?) -> Bool {
        guard let path, path.hasPrefix("/"), cwd.hasPrefix("/") else { return false }
        if path == cwd { return true }
        guard let left = realpath(path, nil) else { return false }
        defer { free(left) }
        guard let right = realpath(cwd, nil) else { return false }
        defer { free(right) }
        return strcmp(left, right) == 0
    }

    static func displayTitle(_ thread: [String: Any]) -> String? {
        for field in ["name", "preview"] {
            if let text = thread[field] as? String,
               let line = text.split(whereSeparator: \.isNewline).first {
                let title = line.trimmingCharacters(in: .whitespaces)
                if !title.isEmpty { return ChatWireText.label(title) }
            }
        }
        return nil
    }

    static let unavailable = ChatFault.refuse(
        code: "provider-error", reason: "Check the thread and permissions on the host")

    static func workspaceArguments(servers: [String]) throws -> [String] {
        var args = ["app-server", "--stdio", "-c", "web_search=\"disabled\""]
        for feature in ["plugins", "apps", "hooks", "multi_agent", "browser_use",
                        "in_app_browser", "image_generation", "computer_use",
                        "skill_mcp_dependency_install", "skill_search"] {
            args += ["--disable", feature]
        }
        // TOML tables merge. An empty mcp_servers table leaves inherited
        // servers enabled, independently of the shell's network sandbox.
        for name in servers {
            guard name.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression)
                    != nil else { throw unavailable }
            args += ["-c", "mcp_servers.\(name).enabled=false"]
        }
        return args
    }

    static func recent(_ data: Data, activity: Bool = false) throws -> [ChatTranscriptRow] {
        guard let turns = try CodexJSON.object(data)["data"] as? [[String: Any]]
        else { throw unavailable }
        var rows: [ChatTranscriptRow] = []
        for turn in turns.reversed() {
            for item in turn["items"] as? [[String: Any]] ?? [] {
                let person = item["type"] as? String == "userMessage"
                let text: String
                if person {
                    let content = item["content"] as? [[String: Any]] ?? []
                    text = content.compactMap {
                        $0["type"] as? String == "text" ? $0["text"] as? String : nil
                    }.joined(separator: " ")
                } else if item["type"] as? String == "agentMessage",
                          (item["phase"] as? String == "final_answer" ||
                           (activity && (item["phase"] == nil || item["phase"] as? String == "commentary"))) {
                    text = item["text"] as? String ?? ""
                } else {
                    if activity, let step = CodexStep.project(item) {
                        if item["status"] as? String == "inProgress" {
                            rows.append(ChatTranscriptRow(kind: "note", text: step.activeLabel))
                        } else {
                            rows.append(step.row)
                        }
                    } else if activity, let summary = WorkbenchHistory.activity(item) {
                        rows += lines(summary, kind: "note")
                    }
                    continue
                }
                rows += lines(text, kind: person ? "person" : "model")
            }
            if activity, let elapsed = ChatStep.elapsed(turn) { rows.append(elapsed.row) }
        }
        return rows
    }

    static func lines(_ text: String, kind: String) -> [ChatTranscriptRow] {
        var rows: [ChatTranscriptRow] = []
        let lines = CloudText.displayable(text).split(
            omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for line in lines {
            var rest = line
            repeat {
                var piece = rest.prefix(78)
                if piece.endIndex != rest.endIndex,
                   let space = piece.lastIndex(of: " "), space != piece.startIndex {
                    piece = rest[...space]
                }
                rows.append(ChatTranscriptRow(kind: kind,
                                              text: String(piece),
                                              continuation: rest.startIndex == line.startIndex ? nil : true))
                rest = rest[piece.endIndex...]
            } while !rest.isEmpty
        }
        return rows
    }

    @MainActor static func outputPage(_ rows: [ChatTranscriptRow], request: ChatHistory) -> ChatTranscript {
        let offset = max(0, request.cursor ?? 0)
        var page = ChatTranscript(id: request.id, rows: [], more: false)
        for row in rows.dropFirst(offset).prefix(ChatWireService.historyRows) {
            page.rows.append(row)
            guard let bytes = try? ControlMessageCodec.encode(.chatTranscript(page)),
                  bytes.count < ChatDeltaChunking.controlCap else {
                page.rows.removeLast()
                break
            }
        }
        page.more = offset < rows.count - page.rows.count
        return page
    }

    @MainActor static func page(_ rows: [ChatTranscriptRow], request: ChatHistory) -> ChatTranscript {
        let end = rows.count - min(rows.count, max(0, request.cursor ?? 0))
        var page = ChatTranscript(id: request.id, rows: [], more: end > 0)
        for row in rows[..<end].suffix(ChatWireService.historyRows).reversed() {
            page.rows.insert(row, at: 0)
            guard let bytes = try? ControlMessageCodec.encode(.chatTranscript(page)),
                  bytes.count + (request.since == nil ? 0 : 160) < ChatDeltaChunking.controlCap else {
                page.rows.removeFirst()
                break
            }
        }
        page.more = page.rows.count < end
        return page
    }
}

struct CodexThreadSettings: Sendable {
    let model: String
    let effort: String?
    let desktop: Bool

    // A separate reader reports notLoaded even for a busy thread. Inspect
    // the existing lock without taking it. Resume remains authoritative.
    static func writerPresent(_ id: String) -> Bool {
        guard UUID(uuidString: id) != nil else { return false }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"]
            ?? NSHomeDirectory() + "/.codex"
        let fd = open(home + "/thread-writer-locks/" + id + ".lock", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var query = flock()
        query.l_type = Int16(F_WRLCK)
        query.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &query) == 0 && query.l_type != F_UNLCK
    }
}

extension CodexAppServerClient {
    func settings(_ target: CodexTarget) async throws -> CodexThreadSettings? {
        let thread = try await metadata(target.id)
        guard target.matchesDirectory(thread["cwd"] as? String),
              let model = thread["model"] as? String else { return nil }
        return CodexThreadSettings(model: model, effort: thread["reasoningEffort"] as? String,
                                   desktop: CodexThreadSettings.writerPresent(target.id))
    }

    private func metadata(_ id: String) async throws -> [String: Any] {
        let data = try await request(method: "thread/read", params: [
            "threadId": id, "includeTurns": false,
        ])
        guard let thread = try CodexJSON.object(data)["thread"] as? [String: Any],
              thread["id"] as? String == id else { throw CodexTarget.unavailable }
        return thread
    }

    func lookup(_ id: String) async throws -> CodexTarget {
        let thread = try await metadata(id)
        guard let cwd = thread["cwd"] as? String,
              cwd.hasPrefix("/"), cwd != "/" else { throw CodexTarget.unavailable }
        return CodexTarget(id: id, cwd: cwd, title: CodexTarget.displayTitle(thread))
    }

    func validateWorkspace(_ target: CodexTarget) async throws {
        let current = try await lookup(target.id)
        guard target.matchesDirectory(current.cwd) else {
            throw CodexNotSubmitted(reason: "Workspace changed. Reopen the thread.")
        }
    }

    func recentHistory(_ target: CodexTarget) async throws -> [ChatTranscriptRow] {
        try CodexTarget.recent(await historyData(target, cursor: nil))
    }

    func workspaceClient(_ target: CodexTarget, mode: CodexMode = .ask, review: CodexReview? = nil) async throws -> CodexAppServerClient {
        let config = try await configuration(target.cwd)
        let servers = config["mcp_servers"] as? [String: Any] ?? [:]
        let args = try CodexTarget.workspaceArguments(servers: Array(servers.keys))
        return CodexAppServerClient(transport: SystemCodexAppServerTransport(arguments: args), projectsEnabled: true, mode: mode, review: review)
    }

    private func configuration(_ cwd: String) async throws -> [String: Any] {
        let data = try await request(method: "config/read", params: ["cwd": cwd])
        guard let config = try CodexJSON.object(data)["config"] as? [String: Any]
        else { throw CodexTarget.unavailable }
        return config
    }

    func prepareWorkspace(_ target: CodexTarget, selectedModel: String? = nil, effort: String? = nil,
                          tools: ChatToolSession? = nil) async throws -> CodexTarget {
        let config = try await configuration(target.cwd)
        guard config["web_search"] as? String == "disabled",
              let features = config["features"] as? [String: Any],
              features["plugins"] as? Bool == false, features["hooks"] as? Bool == false,
              features["apps"] as? Bool == false,
              let servers = config["mcp_servers"] as? [String: [String: Any]],
              servers.values.allSatisfy({ $0["enabled"] as? Bool == false })
        else { throw CodexTarget.unavailable }
        let models = try CodexJSON.object(await request(method: "model/list", params: [:]))
        guard let rows = models["data"] as? [[String: Any]],
              let row = rows.first(where: { row in
                  if let selectedModel { return (row["model"] as? String ?? row["id"] as? String) == selectedModel }
                  return row["isDefault"] as? Bool == true
              }), let model = row["id"] as? String
        else { throw CodexTarget.unavailable }
        if let effort, !CodexJSON.efforts(row).contains(effort) {
            throw CodexNotSubmitted(reason: "Not sent. Choose a supported reasoning level.")
        }
        try Task.checkCancellation()
        var params: [String: Any] = [
            "cwd": target.cwd, "model": model,
            "approvalPolicy": mode.policy, "approvalsReviewer": mode.reviewer,
            "sandbox": mode == .bypass ? "danger-full-access" : "workspace-write",
            "config": ["sandbox_workspace_write": [
                "network_access": false, "writable_roots": [String](),
            ] as [String: Any]],
        ]
        if target.isDraft {
            params["projectId"] = target.newProject
            if let tools {
                params["dynamicTools"] = try CodexDynamicTools.definitions(tools)
                params["developerInstructions"] = "Use now_ tools for the requesting classic Mac. "
                    + "Use local shell and file tools for the modern host workspace. "
                    + "Use chat_load_skill to consult NOW skills when available."
            }
        } else {
            params["threadId"] = target.id
            params["excludeTurns"] = true
        }
        let data = try await request(method: target.isDraft ? "thread/start" : "thread/resume", params: params)
        let result = try CodexJSON.object(data)
        guard let thread = result["thread"] as? [String: Any],
              let id = thread["id"] as? String, !id.isEmpty,
              target.isDraft ? thread["projectId"] as? String == target.newProject : id == target.id,
              target.matchesDirectory(result["cwd"] as? String),
              result["approvalPolicy"] as? String == mode.policy,
              result["approvalsReviewer"] as? String == mode.reviewer,
              let sandbox = result["sandbox"] as? [String: Any],
              sandbox["type"] as? String == mode.sandbox,
              mode == .bypass || (sandbox["networkAccess"] as? Bool == false &&
                  sandbox["writableRoots"] as? [String] == [])
        else { throw CodexTarget.unavailable }
        return CodexTarget(id: id, cwd: target.cwd, title: target.title)
    }
}
