import Foundation
import OSLog

/// Only static check names, local RPC method names and numeric error codes
/// belong in these diagnostics. Provider payloads can contain user content.
enum CodexDiagnostics {
    private static let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "Codex")

    static func trace(_ stage: StaticString) {
        log.notice("Workspace stage: \(stage.description, privacy: .public)")
    }

    static func notSent(_ reason: StaticString) -> CodexNotSubmitted {
        log.error("Prompt not sent. \(reason.description, privacy: .public)")
        return CodexNotSubmitted(reason: "Not sent. \(reason)")
    }

    static func failure(_ reason: StaticString) -> ChatFault {
        log.error("\(reason.description, privacy: .public)")
        return .refuse(code: "provider-error", reason: reason.description)
    }

    static func rpc(_ method: String, code: Int? = nil) -> ChatFault {
        let reason = code.map { "Codex \(method) failed (\($0))" } ?? "Codex \(method) timed out"
        log.error("\(reason, privacy: .public)")
        return .refuse(code: code == nil ? "unreachable" : "provider-error", reason: reason)
    }

    static func validateConfig(_ config: [String: Any]) throws {
        guard config["web_search"] as? String == "disabled" else {
            throw notSent("Codex did not confirm web search is disabled.")
        }
        guard let features = config["features"] as? [String: Any] else {
            throw notSent("Codex config omitted feature settings.")
        }
        guard features["plugins"] as? Bool == false else {
            throw notSent("Codex did not confirm plugins are disabled.")
        }
        guard features["hooks"] as? Bool == false else {
            throw notSent("Codex did not confirm hooks are disabled.")
        }
        guard features["apps"] as? Bool == false else {
            throw notSent("Codex did not confirm apps are disabled.")
        }
        guard let servers = config["mcp_servers"] as? [String: [String: Any]] else {
            throw notSent("Codex returned no usable MCP server settings.")
        }
        let unverified = servers.values.filter { $0["enabled"] as? Bool != false }.count
        if unverified > 0 {
            log.error("Unverified MCP server count \(unverified, privacy: .public)")
            throw notSent("Codex did not confirm all MCP servers are disabled.")
        }
    }

    static func validateWorkspace(_ result: [String: Any], target: CodexTarget, mode: CodexMode) throws -> String {
        guard let thread = result["thread"] as? [String: Any],
              let id = thread["id"] as? String, !id.isEmpty else {
            throw notSent("Codex returned no thread ID.")
        }
        if target.isDraft {
            guard thread["projectId"] as? String == target.newProject else {
                throw notSent("Codex opened a different project.")
            }
        } else if id != target.id {
            throw notSent("Codex returned a different thread ID.")
        }
        guard target.matchesDirectory(result["cwd"] as? String) else {
            throw notSent("Codex did not confirm the workspace folder.")
        }
        guard result["approvalPolicy"] as? String == mode.policy else {
            throw notSent("Codex did not confirm the selected approval policy.")
        }
        guard result["approvalsReviewer"] as? String == mode.reviewer else {
            throw notSent("Codex did not confirm the selected reviewer.")
        }
        guard let sandbox = result["sandbox"] as? [String: Any],
              sandbox["type"] as? String == mode.sandbox else {
            throw notSent("Codex did not confirm the selected sandbox type.")
        }
        if mode != .bypass {
            guard sandbox["networkAccess"] as? Bool == false else {
                throw notSent("Codex did not confirm network access is off.")
            }
            guard let roots = sandbox["writableRoots"] as? [String] else {
                throw notSent("Codex omitted the list of writable roots.")
            }
            // Resume reports thread context. turn/start independently supplies
            // the selected policy, so inherited paths are never copied as grants.
            guard roots.allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else {
                throw notSent("Codex returned invalid writable roots.")
            }
            if !roots.isEmpty {
                guard !target.isDraft else {
                    throw notSent("Codex requested additional writable roots for a new thread.")
                }
                log.notice("Resumed with \(roots.count, privacy: .public) listed roots. Applying per-turn policy.")
            }
        }
        return id
    }
}
