import Foundation
import Security

private final class RelayOrigin: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

protocol CodexRelayChannel: Sendable {
    var client: String { get }
    var host: String { get }
    var name: String { get }
    func sendFrame(_ text: String) async throws
    func readFrame() async throws -> Data
    func ping() async throws
    func close()
}

struct CodexRelayConnection: CodexRelayChannel {
    typealias Fault = CodexController.Fault
    let session: URLSession
    let socket: URLSessionWebSocketTask
    let client: String
    let host: String
    let name: String

    func readFrame() async throws -> Data { try await socket.readFrame() }
    func sendFrame(_ text: String) async throws { try await socket.send(.string(text)) }

    func ping() async throws {
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            socket.sendPing { error in
                if let error { reply.resume(throwing: error) }
                else { reply.resume() }
            }
        }
    }

    func close() {
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }

    static func connect(reader: CodexAppServerClient, expected: String?) async throws -> Self {
        let device = try CodexController.load()
        let api = try await ControllerAPI.authorized(reader)
        let network = api.network
        do {
            let host = try await api.destination(expected, device: device)
            let (user, ticket, key) = try await api.refresh(device)
            let socket = try await api.open(device, key: key, user: user, ticket: ticket)
            return Self(session: network, socket: socket, client: device.client_id, host: host.id, name: host.name)
        } catch {
            network.invalidateAndCancel()
            throw error
        }
    }
}

struct ControllerAPI {
    typealias Fault = CodexController.Fault
    typealias Object = [String: Any]
    let network: URLSession
    let account: String
    let users: [String]
    private let authorization: String

    static func authorized(_ reader: CodexAppServerClient) async throws -> Self {
        let auth = try await reader.request(method: "getAuthStatus", params: [
            "includeToken": true, "refreshToken": false])
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return try Self(auth: auth, network: URLSession(configuration: config, delegate: RelayOrigin(), delegateQueue: nil))
    }

    init(auth: Data, network: URLSession) throws {
        let status = try CodexJSON.object(auth)
        guard status["authMethod"] as? String == "chatgpt", let token = status["authToken"] as? String,
              token.split(separator: ".").count == 3 else { throw Fault.account }
        guard let claims = try Self.claims(token)["https://api.openai.com/auth"] as? Object,
              let account = claims["chatgpt_account_id"] as? String, !account.isEmpty else { throw Fault.account }
        self.account = account
        users = ["chatgpt_account_user_id", "account_user_id", "user_id"].compactMap { claims[$0] as? String }
        authorization = "Bearer " + token
        self.network = network
    }

    static func claims(_ token: String) throws -> Object {
        guard token.split(separator: ".").count == 3 else { throw Fault.account }
        var part = String(token.split(separator: ".")[1]).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        part += String(repeating: "=", count: (4 - part.count % 4) % 4)
        guard let bytes = Data(base64Encoded: part) else { throw Fault.account }
        return try CodexJSON.object(bytes)
    }

    private func request(_ endpoint: String) throws -> URLRequest {
        guard let url = URL(string: endpoint), url.host == "chatgpt.com" else { throw Fault.relay }
        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("NewOldWorld/0.2", forHTTPHeaderField: "User-Agent")
        return request
    }

    func call(_ suffix: String, body: Object? = nil) async throws -> Object {
        let pair = suffix == "/pair"
        let path = pair ? "/backend-api/wham/remote/control/client/pair" : CodexController.path + suffix
        var req = try request("https://chatgpt.com" + path)
        if let body {
            req.httpMethod = "POST"
            req.httpBody = try CodexJSON.data(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await network.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw Fault.account }
        if pair { guard (200..<300).contains(code) else { throw Fault.code }; return [:] }
        guard (200..<300).contains(code) else { throw Fault.relay }
        return try CodexJSON.object(data)
    }

    func environments(_ device: CodexController) async throws -> [Object] {
        guard let client = device.client_id.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let items = try await call("s/" + client + "/environments?limit=100")["items"] as? [Object]
        else { throw Fault.pairing }
        return items
    }

    func hasPairing() async throws -> Bool {
        try await !environments(CodexController.load()).isEmpty
    }

    func destination(_ expected: String?, device: CodexController) async throws -> (id: String, name: String) {
        let items = try await environments(device)
        let matches = items.filter { expected == nil || $0["env_id"] as? String == expected }
        guard matches.count == 1, let item = matches.first, let id = item["env_id"] as? String,
              !id.isEmpty else { throw Fault.pairing }
        guard item["online"] as? Bool == true else { throw Fault.offline }
        return (id, item["display_name"] as? String ?? item["name"] as? String ?? "Desktop")
    }

    func refresh(_ device: CodexController) async throws -> (String, CodexController.Session, SecKey) {
        let start = try await call("/refresh/start", body: ["client_id": device.client_id])
        guard start["client_id"] as? String == device.client_id,
              let user = start["account_user_id"] as? String, !user.isEmpty, users.contains(user),
              let c = start["device_key_challenge"] as? Object,
              let challenge = c["challenge_token"] as? String, !challenge.isEmpty else { throw Fault.challenge }
        let message = try device.payload(c, user: user)
        try Task.checkCancellation()
        let key = try device.signingKey()
        let signature = try CodexController.sign(message, with: key)
        // Keychain approval can outlast the challenge. Never send a stale proof.
        guard let expiry = c["challenge_expires_at"] as? Int,
              Double(expiry) > Date().timeIntervalSince1970 else { throw Fault.challenge }
        let proof = ["algorithm": device.identity.algorithm, "key_id": device.identity.key_id,
                     "challenge_token": challenge, "signed_payload_base64": message.base64EncodedString(),
                     "signature_der_base64": signature]
        let finish = try await call("/refresh/finish", body: ["client_id": device.client_id, "device_key_proof": proof])
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard finish["client_id"] as? String == device.client_id, finish["account_user_id"] as? String == user,
              finish["scopes"] as? [String] == CodexController.scope,
              let token = finish["remote_control_token"] as? String, !token.isEmpty,
              token.utf8.allSatisfy({ (33...126).contains($0) }),
              let timestamp = finish["expires_at"] as? String,
              let date = fractional.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp),
              date > Date() else { throw Fault.challenge }
        return (user, .init(token: token, expiry: Int(date.timeIntervalSince1970)), key)
    }

    func open(_ device: CodexController, key: SecKey, user: String, ticket: CodexController.Session) async throws -> URLSessionWebSocketTask {
        var req = try request("wss://chatgpt.com" + CodexController.path)
        req.setValue(device.client_id, forHTTPHeaderField: "x-codex-client-id")
        req.setValue("3", forHTTPHeaderField: "x-codex-protocol-version")
        req.setValue("Bearer " + ticket.token, forHTTPHeaderField: "x-codex-client-session-token")
        let socket = network.webSocketTask(with: req)
        socket.maximumMessageSize = CodexRelayFrames.frameLimit
        socket.resume()
        let timeout = Task {
            try await Task.sleep(for: .seconds(15))
            socket.cancel()
        }
        defer { timeout.cancel() }
        let frame = try await socket.readFrame()
        let payload = try device.payload(CodexJSON.object(frame), user: user, session: ticket)
        let proof = try CodexJSON.data(["type": "device_key_proof", "keyId": device.identity.key_id,
            "algorithm": device.identity.algorithm, "signedPayloadBase64": payload.base64EncodedString(),
            "signatureDerBase64": try CodexController.sign(payload, with: key)])
        try await socket.send(.string(String(decoding: proof, as: UTF8.self)))
        return socket
    }
}

extension URLSessionWebSocketTask {
    func readFrame() async throws -> Data {
        switch try await receive() {
        case .string(let text): return Data(text.utf8)
        case .data(let data): return data
        @unknown default: throw CodexController.Fault.relay
        }
    }
}

extension CodexAppServerClient {
    func checkDesktop() async throws {
        let data = try await request(method: "thread/loaded/list", params: ["limit": 1])
        guard try CodexJSON.object(data)["data"] is [String] else { throw CodexController.Fault.relay }
    }
}
