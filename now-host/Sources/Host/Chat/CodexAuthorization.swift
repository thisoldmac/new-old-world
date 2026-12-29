import AppKit
import CryptoKit
import Network

/// The registered redirect is HTTP on localhost. Bind before opening the
/// browser and keep this listener alive only for one explicit setup attempt.
struct CodexAuthorization: Sendable {
    static let client = "app_EMoamEEZ73f0CkXaXp7hrann"
    static let callback = "http://localhost:1457/auth/callback"
    static let scope = "codex.remote_control.enroll"
    let state = random()
    let verifier = random()

    private static func random() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { CodexController.digest(Data($0)) }
    }

    func url(account: String) -> URL {
        var url = URLComponents(string: "https://auth.openai.com/oauth/authorize")!
        url.queryItems = [
            "response_type": "code", "client_id": Self.client, "redirect_uri": Self.callback,
            "scope": Self.scope, "code_challenge": CodexController.digest(Data(verifier.utf8)),
            "code_challenge_method": "S256", "state": state, "originator": "new_old_world",
            "reauth": "remote_control", "max_age": "0", "codex_cli_simplified_flow": "true",
            "allowed_workspace_id": account, "current_workspace_id": account
        ].map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }

    func callbackResult(_ request: String) -> Result<String, Error>? {
        let lines = request.components(separatedBy: "\r\n")
        let headers = lines.dropFirst().prefix { !$0.isEmpty }.filter { $0.lowercased().hasPrefix("host:") }
        let parts = lines[0].split(separator: " ")
        guard headers.map({ $0.lowercased() }) == ["host: localhost:1457"],
              parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/auth/callback?"),
              let items = URLComponents(string: String(parts[1]))?.queryItems,
              items.filter({ $0.name == "state" }) == [URLQueryItem(name: "state", value: state)] else { return nil }
        if items.contains(where: { $0.name == "error" }) { return .failure(CodexController.Fault.browser) }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let value = codes.first?.value, !value.isEmpty else { return nil }
        return .success(value)
    }
}

@MainActor
final class CodexBrowserSignIn {
    private var pending: CheckedContinuation<String, Error>?
    private var clients: [NWConnection] = []

    func start(_ flow: CodexAuthorization, account: String) async throws -> String {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 1457)
        let listener: NWListener
        do { listener = try NWListener(using: options) } catch { throw CodexController.Fault.callback }
        let timer = Task {
            try await Task.sleep(for: .seconds(300))
            finish(.failure(CodexController.Fault.browser))
        }
        defer {
            timer.cancel()
            listener.cancel()
            clients.forEach { $0.cancel() }
            clients.removeAll()
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self, self.pending != nil else { return }
                        switch state {
                        case .ready:
                            if !NSWorkspace.shared.open(flow.url(account: account)) {
                                self.finish(.failure(CodexController.Fault.browser))
                            }
                        case .failed, .waiting: self.finish(.failure(CodexController.Fault.callback))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.pending != nil, self.clients.count < 8 else {
                            connection.cancel()
                            return
                        }
                        self.clients.append(connection)
                        connection.start(queue: .main)
                        self.receive(connection, flow, Data())
                    }
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        pending?.resume(with: result)
        pending = nil
    }

    private func receive(_ client: NWConnection, _ flow: CodexAuthorization, _ partial: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, end, error in
            Task { @MainActor in
                guard let self, self.pending != nil else { client.cancel(); return }
                let bytes = partial + (data ?? Data())
                let request = String(decoding: bytes, as: UTF8.self)
                if !end, error == nil, bytes.count < 8192, !request.contains("\r\n\r\n") {
                    self.receive(client, flow, bytes)
                    return
                }
                self.clients.removeAll { $0 === client }
                guard bytes.count <= 8192, request.contains("\r\n\r\n"), let result = flow.callbackResult(request)
                else { client.cancel(); return }
                let response = "HTTP/1.1 200 OK\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Type: text/plain\r\n\r\nReturn to New Old World to finish setup."
                client.send(content: Data(response.utf8), completion: .contentProcessed { _ in client.cancel() })
                self.finish(result)
            }
        }
    }
}
