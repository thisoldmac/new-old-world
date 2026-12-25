import Foundation

/// Codex owns its thread lifecycle, permission modes and Desktop fallback.
/// The guest only has to consume a stream and supply tools for this turn.
@MainActor
enum CodexWorkspace {
    typealias Open = @MainActor (
        CodexAppServerClient, CodexTarget, AgentTurnInput, CodexMode, CodexReview
    ) async throws -> AgentTurnStream

    static func open(
        reader: CodexAppServerClient, target: CodexTarget, input: AgentTurnInput,
        mode: CodexMode, review: CodexReview
    ) async throws -> AgentTurnStream {
        if target.newProject == nil {
            try await reader.validateWorkspace(target)
        } else {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.cwd, isDirectory: &directory),
                  directory.boolValue,
                  URL(fileURLWithPath: target.cwd).resolvingSymlinksInPath().path != "/" else {
                throw CodexNotSubmitted(reason: "Project folder unavailable")
            }
        }
        let client = try await reader.workspaceClient(target, mode: mode, review: review)
        do {
            try Task.checkCancellation()
            let ready = try await client.prepareWorkspace(target, selectedModel: input.model,
                                                          effort: input.effort, tools: input.tools)
            let stream = try await client.runWorkspaceTurn(ready, prompt: input.prompt,
                                                           effort: input.effort, tools: input.tools)
            return AgentTurnStream(events: stream, stop: { await client.stopServer() },
                                   createdThreadID: target.newProject == nil ? nil : ready.id)
        } catch is CodexWriterBusy {
            await client.stopServer()
            guard await review.ask("Use Desktop model and permissions instead?") else {
                throw CodexNotSubmitted()
            }
            try Task.checkCancellation()
            try await reader.validateWorkspace(target)
            return AgentTurnStream(events: await reader.ownerStream(target, prompt: input.prompt), stop: {})
        } catch {
            await client.stopServer()
            throw error
        }
    }
}
