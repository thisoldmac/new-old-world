import Foundation

/// Filter before slicing into wire rows. Never dump arbitrary app-server items,
/// reasoning, raw tool arguments or environment variables into chat history.
enum WorkbenchHistory {
    static func setup(target: CodexTarget?, machine: String, project: ChatProjectRecord?,
                      status: ProjectStatus?, pin: String?, tools: [String]) -> [ChatTranscriptRow] {
        var lines = ["Target: " + machine]
        if let target {
            lines += ["Codex workspace", target.cwd,
                      target.isDraft ? "New thread. Tools negotiated at start."
                        : "Existing thread. Confirm tools with its owner."]
        } else {
            lines.append("NOW Chat: " + (project?.name ?? "No project"))
            if let status {
                lines += ["Home: " + status.home.rawValue + "   Revision: " + String(status.revision),
                          "Guest copy: " + status.guestState.rawValue,
                          "Toolchain: " + (pin ?? "unverified")]
            } else { lines.append("No linked code project") }
        }
        let compiler = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").contains {
            FileManager.default.isExecutableFile(atPath: String($0) + "/powerpc-apple-macos-gcc")
        } == true
        lines.append(compiler ? "Retro68 compiler on host PATH" : "Retro68 not on host PATH. Check workspace.")
        let actions = [("now_projects", "Projects"), ("now_development", "Build"),
                       ("now_guest_files_upload_file", "Transfer"), ("now_launch_software", "Launch"),
                       ("now_capture_screen", "Capture")]
        let names = actions.compactMap { tools.contains($0.0) ? $0.1 : nil }
        lines.append("Build catalog (subject to access)")
        lines.append(names.isEmpty ? "No development tools advertised" : names.joined(separator: " / "))
        return lines.flatMap { CodexTarget.lines($0, kind: "model") }
    }

    private static func matches(_ text: String, query: String) -> String {
        text.components(separatedBy: .newlines)
            .filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }

    // Only human-facing events belong in scrollback. Tool arguments,
    // raw results and hidden reasoning never enter this projection.
    static func activity(_ item: [String: Any]) -> String? {
        if let summary = CodexAppServerClient.workSummary(item) {
            return (summary.failed ? "Failed · " : "") + summary.text
        }
        switch item["type"] as? String {
        case "agentMessage" where item["phase"] as? String == "commentary":
            return item["text"] as? String
        case "dynamicToolCall", "mcpToolCall":
            return ChatToolSession.toolLabel(item["tool"] as? String ?? "Tool")
                + " · " + (item["status"] as? String ?? "unknown")
        case "webSearch": return "Web search"
        case "enteredReviewMode": return "Review started"
        case "exitedReviewMode": return "Review finished"
        default: return nil
        }
    }

    static func codex(_ data: Data, view: ChatHistory.View, query: String?) throws -> [ChatTranscriptRow] {
        guard let turns = try CodexJSON.object(data)["data"] as? [[String: Any]] else {
            throw CodexTarget.unavailable
        }
        var rows = [ChatTranscriptRow]()
        for turn in turns.reversed() {
            for item in turn["items"] as? [[String: Any]] ?? [] {
                let type = item["type"] as? String
                func add(_ value: String, kind: String = "note") {
                    guard !value.isEmpty else { return }
                    rows += CodexTarget.lines(value, kind: kind)
                }
                if view == .search {
                    var text: String?
                    if type == "userMessage" {
                        text = (item["content"] as? [[String: Any]])?.compactMap {
                            $0["type"] as? String == "text" ? $0["text"] as? String : nil
                        }.joined(separator: " ")
                    } else if type == "agentMessage", item["phase"] as? String == "final_answer" {
                        text = item["text"] as? String
                    }
                    if let text, let query, text.localizedCaseInsensitiveContains(query) {
                        add(matches(text, query: query), kind: type == "userMessage" ? "person" : "model")
                    }
                    continue
                }
                let summary = CodexAppServerClient.workSummary(item)
                if view == .work {
                    if let event = activity(item) { add(event) }
                    if type == "plan" { add(item["text"] as? String ?? "") }
                } else if view == .changes, type == "fileChange" {
                    for change in item["changes"] as? [[String: Any]] ?? [] {
                        add(change["path"] as? String ?? "File change")
                        add(change["diff"] as? String ?? "No patch recorded", kind: "model")
                    }
                } else if view == .output, type == "commandExecution" {
                    if let query, !query.isEmpty {
                        guard summary?.call == query else { continue }
                        add("$ " + (item["command"] as? String ?? "Command unavailable"), kind: "model")
                        add(item["aggregatedOutput"] as? String ?? "No output recorded", kind: "model")
                        if let ms = item["durationMs"] as? Int { add("Duration: \(ms) ms") }
                        return rows
                    }
                    add(item["cwd"] as? String ?? "")
                    if let ms = item["durationMs"] as? Int { add("Duration: \(ms) ms") }
                    add(item["command"] as? String ?? "Command unavailable")
                    add(item["aggregatedOutput"] as? String ?? "No output recorded", kind: "model")
                    if let summary { add(summary.text) }
                }
            }
            if view == .work { rows += CodexTurnFailure.rows(turn) }
        }
        return rows
    }

    static func saved(_ transcript: StoredChatTranscript, view: ChatHistory.View,
                      query: String?) -> [ChatTranscriptRow] {
        transcript.rows.flatMap { row -> [ChatTranscriptRow] in
            if view == .search, let query, row.text.localizedCaseInsensitiveContains(query) {
                return CodexTarget.lines(matches(row.text, query: query), kind: row.kind.rawValue)
            }
            if view == .output && query?.isEmpty == false { return [] }
            guard row.kind == .tool, view == .work || view == .output else { return [] }
            let label = row.toolName ?? "Tool"
            let title = row.toolOK == false ? "Failed · " + label : label
            return CodexTarget.lines(title + "\n" + row.text, kind: "note")
        }
    }
}
