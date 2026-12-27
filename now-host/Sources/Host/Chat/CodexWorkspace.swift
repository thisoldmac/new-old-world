import Foundation

/// Codex owns its thread lifecycle, permission modes and Desktop fallback.
/// The guest only has to consume a stream and supply tools for this turn.
@MainActor
enum CodexWorkspace {
    typealias Open = @MainActor (
        CodexAppServerClient, CodexTarget, AgentTurnInput, CodexMode, CodexReview
    ) async throws -> AgentTurnStream

    static func validateDesktopAttachment(reader: CodexAppServerClient, target: CodexTarget,
                                          review: CodexReview) async throws {
        try Task.checkCancellation()
        try await reader.validateWorkspace(target)
        // The connection may have closed or been revoked during thread/read.
        try Task.checkCancellation()
        guard review.canAttachToDesktop else {
            throw CodexNotSubmitted(reason: "Codex access changed. Reconnect before sending.")
        }
    }

    static func open(
        reader: CodexAppServerClient, target: CodexTarget, input: AgentTurnInput,
        mode: CodexMode, review: CodexReview
    ) async throws -> AgentTurnStream {
        CodexDiagnostics.trace("check workspace")
        if !target.isDraft {
            try await reader.validateWorkspace(target)
        } else {
            if target.projectlessDraft {
                try FileManager.default.createDirectory(atPath: target.cwd, withIntermediateDirectories: true)
            }
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.cwd, isDirectory: &directory),
                  directory.boolValue,
                  URL(fileURLWithPath: target.cwd).resolvingSymlinksInPath().path != "/" else {
                throw CodexNotSubmitted(reason: "Project folder unavailable")
            }
        }
        CodexDiagnostics.trace("read workspace configuration")
        let client = try await reader.workspaceClient(target, mode: mode, review: review)
        do {
            try Task.checkCancellation()
            CodexDiagnostics.trace("check isolated configuration and model")
            let ready = try await client.prepareWorkspace(target, selectedModel: input.model,
                                                          effort: input.effort, tools: input.tools)
            CodexDiagnostics.trace("request turn")
            let stream = try await client.runWorkspaceTurn(ready, prompt: input.prompt,
                                                           effort: input.effort, tools: input.tools)
            return AgentTurnStream(events: stream, stop: { await client.stopServer() },
                                   createdThreadID: target.isDraft ? ready.id : nil,
                                   followUp: AgentFollowUp(action: .steer) { text in
                                       try await client.steer(threadID: ready.id, text: text)
                                   })
        } catch is CodexWriterBusy {
            CodexDiagnostics.trace("verify Desktop handoff")
            await client.stopServer()
            try await validateDesktopAttachment(reader: reader, target: target, review: review)
            if let desktop = review.desktopID {
                let remote: CodexAppServerClient
                do {
                    let connection = try await CodexRelayConnection.connect(reader: reader, expected: desktop)
                    remote = CodexAppServerClient(transport: CodexRelayTransport(connection),
                                                  projectsEnabled: true, review: review, desktop: true)
                } catch {
                    let fault = (error as? CodexController.Fault) ?? .relay
                    throw CodexNotSubmitted(reason: fault.rawValue)
                }
                return try await openDesktop(remote, target: target, prompt: input.prompt, review: review)
            }
            let events = await reader.ownerStream(target, prompt: input.prompt, review: review)
            return AgentTurnStream(events: events, stop: {}, followUp: AgentFollowUp(action: .queue) { text in
                try await validateDesktopAttachment(reader: reader, target: target, review: review)
                _ = try await reader.enqueue(target, prompt: text)
            })
        } catch {
            await client.stopServer()
            throw error
        }
    }

    static func openDesktop(_ remote: CodexAppServerClient, target: CodexTarget,
                            prompt: String, review: CodexReview) async throws -> AgentTurnStream {
        do {
            try await validateDesktopAttachment(reader: remote, target: target, review: review)
            try await remote.attachDesktop(target)
            try Task.checkCancellation()
            guard review.canAttachToDesktop else { throw CodexTarget.unavailable }
        } catch {
            await remote.stopServer()
            throw CodexNotSubmitted(reason: "Not sent. Check Desktop is connected and the thread is idle.")
        }
        do {
            let events = try await remote.runWorkspaceTurn(target, prompt: prompt, effort: nil, tools: nil)
            return AgentTurnStream(events: events, stop: { await remote.stopServer() },
                                   followUp: AgentFollowUp(action: .steer) { text in
                try await remote.steer(threadID: target.id, text: text)
            })
        } catch {
            await remote.stopServer()
            throw error
        }
    }
}

extension CodexAppServerClient {
    func attachDesktop(_ target: CodexTarget) async throws {
        // Subscribe through the existing writer without changing its settings.
        let data = try await request(method: "thread/resume", params: ["threadId": target.id])
        guard let thread = try CodexJSON.object(data)["thread"] as? [String: Any],
              thread["id"] as? String == target.id, target.matchesDirectory(thread["cwd"] as? String),
              let status = thread["status"] as? [String: Any], status["type"] as? String == "idle"
        else { throw CodexTarget.unavailable }
    }
}
