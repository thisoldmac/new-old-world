import Foundation

final class CodexChatProvider: ChatProvider, @unchecked Sendable {
    let id = "codex"
    let label = "Codex (ChatGPT)"
    // NOW owns the chat, mode and guest. Codex can request a tool
    // mid-completion through the same session used by other providers.
    let toolReach = ChatToolReach.harness
    let client: CodexAppServerClient

    init(client: CodexAppServerClient = CodexAppServerClient(projectsEnabled: true)) {
        self.client = client
    }

    func entry() async -> ChatProviderEntry {
        do {
            guard let account = try await client.account() else {
                return ChatProviderEntry(
                    id: id, label: label, state: "unavailable",
                    detail: "Sign in with ChatGPT")
            }
            guard account.isChatGPT else {
                return ChatProviderEntry(
                    id: id, label: label, state: "unavailable",
                    detail: "Codex is using API-key authentication")
            }
            let plan = account.planType?.capitalized ?? "ChatGPT"
            return ChatProviderEntry(
                id: id, label: label, state: "serving",
                detail: "\(plan) plan")
        } catch {
            return ChatProviderEntry(
                id: id, label: label, state: "unavailable",
                detail: ChatFault.from(error).reason)
        }
    }

    func listModels() async throws -> [ChatModel] {
        guard try await client.account()?.isChatGPT == true else {
            throw ChatFault.refuse(
                code: "no-credentials", reason: "Sign in with ChatGPT")
        }
        return try await client.models()
    }

    func stream(_ request: ChatCompletionRequest)
        -> AsyncThrowingStream<ChatStreamEvent, Error> {
        client.stream(request)
    }
}
