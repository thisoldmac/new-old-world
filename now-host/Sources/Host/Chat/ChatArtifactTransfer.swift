import Foundation
import NOWAgentIntegration

/// A Codex library grant is not a workspace file grant. Ask about one
/// upload, scoped to the selected root and the session bound to this turn.
/// The existing upload projection owns containment, size, staging and commit.
struct ChatArtifactTransfer: Sendable {
    let directory: String
    let machine: String
    let review: CodexReview

    private struct Destination: Decodable {
        let localPath: String
        let destinationPath: String
        let container: String
    }

    func authorize(_ call: ChatToolCall) async -> HostWorkspaceGrant? {
        guard call.name == GuestFilesUploadFileProjection.capability.rawValue,
              directory.hasPrefix("/"), !Task.isCancelled,
              let target = try? JSONDecoder().decode(Destination.self, from: Data(call.argumentsJSON.utf8)),
              !target.localPath.isEmpty, !target.destinationPath.isEmpty,
              ["data", "macbinary"].contains(target.container) else { return nil }
        let grant = HostWorkspaceGrant(workspaceRoot: URL(fileURLWithPath: directory))
        let root = grant.canonicalRoot
        let file = URL(fileURLWithPath: target.localPath, relativeTo: root)
            .standardizedFileURL.resolvingSymlinksInPath()
        guard root.path != "/", file.path.hasPrefix(root.path + "/") else { return nil }
        let detail = "Transfer " + file.path + " as " + target.container + " to " +
            machine + " at " + target.destinationPath + "?"
        guard await review.ask(detail), !Task.isCancelled else { return nil }
        return grant
    }
}
