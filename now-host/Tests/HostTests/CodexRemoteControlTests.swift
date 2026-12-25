import Foundation
import XCTest
@testable import Host

// A controller asks to pair with a host. The stock remoteControl/pairing/start
// RPC runs on the host and would pair the wrong process if called here.
private enum ProbeError: Error {
    case invalidChallenge, noSession, unexpectedResponse, rejected(Int)
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private func decodeBase64URL(_ input: String) -> Data? {
    var value = input.replacingOccurrences(of: "-", with: "+")
        .replacingOccurrences(of: "_", with: "/")
    value += String(repeating: "=", count: (4 - value.count % 4) % 4)
    guard let bytes = Data(base64Encoded: value),
          bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "") == input else { return nil }
    return bytes
}

private enum Enrollment {
    static let origin = "https://chatgpt.com"
    static let path = "/backend-api/codex/remote/control/client/enroll/"

    static func validate(_ response: [String: Any], user: String, now: TimeInterval) throws {
        guard let client = response["client_id"] as? String, !client.isEmpty,
              response["account_user_id"] as? String == user, !user.isEmpty,
              let fields = response["device_key_challenge"] as? [String: Any],
              fields["client_id"] as? String == client,
              fields["account_user_id"] as? String == user,
              fields["purpose"] as? String == "remote_control_client_enrollment",
              fields["audience"] as? String == "remote_control_client_enrollment",
              fields["target_origin"] as? String == Self.origin,
              fields["target_path"] as? String == Self.path + "finish",
              let expiry = fields["challenge_expires_at"] as? Double, expiry > now,
              let nonce = fields["nonce"] as? String,
              let bytes = decodeBase64URL(nonce), bytes.count >= 32,
              ["challenge_token", "challenge_id"].allSatisfy({
                  (fields[$0] as? String)?.isEmpty == false
              }) else { throw ProbeError.invalidChallenge }
    }
}

final class CodexRemoteControlTests: XCTestCase {
    func testChallengeBinding() throws {
        let fields: [String: Any] = [
            "account_user_id": "user", "client_id": "device",
            "purpose": "remote_control_client_enrollment", "audience": "remote_control_client_enrollment",
            "target_origin": "https://chatgpt.com",
            "target_path": "/backend-api/codex/remote/control/client/enroll/finish",
            "challenge_expires_at": 100.0, "challenge_id": "challenge",
            "nonce": String(repeating: "A", count: 43), "challenge_token": "test"
        ]
        func validate(_ challenge: [String: Any], now: Double = 50) throws {
            try Enrollment.validate(["client_id": "device", "account_user_id": "user",
                                "device_key_challenge": challenge], user: "user", now: now)
        }
        try validate(fields)
        for nonce in ["YQ", String(repeating: "+", count: 44), String(repeating: "A", count: 43) + "="] {
            var invalid = fields
            invalid["nonce"] = nonce
            XCTAssertThrowsError(try validate(invalid), "invalid nonce")
        }
        for key in fields.keys {
            var incomplete = fields
            incomplete.removeValue(forKey: key)
            XCTAssertThrowsError(try validate(incomplete), key)
        }
        XCTAssertThrowsError(try validate(fields, now: 100))
        for key in ["account_user_id", "client_id", "audience", "purpose", "target_origin", "target_path"] {
            var wrong = fields
            wrong[key] = "another"
            XCTAssertThrowsError(try validate(wrong), key)
        }
    }

    func testLiveEnrollmentChallenge() async throws {
        guard ProcessInfo.processInfo.environment["NOW_ENROLLMENT_PROBE"] == "1"
        else { throw XCTSkip("Requires an approved live Remote Control enrollment check") }
        guard let cli = ChatRuntimeLocator.codex(fallback: { nil }) else { throw ProbeError.noSession }
        let reader = CodexAppServerClient(transport: SystemCodexAppServerTransport(executable: cli))
        defer { Task { await reader.stopServer() } }
        guard try await reader.account()?.isChatGPT == true else { throw ProbeError.noSession }
        let reply = try await reader.request(method: "getAuthStatus", params: [
            "includeToken": true, "refreshToken": false
        ])
        guard let token = try CodexJSON.object(reply)["authToken"] as? String,
              let claims = Self.accountClaims(token),
              let account = claims["chatgpt_account_id"] as? String, !account.isEmpty,
              let user = (claims["chatgpt_account_user_id"] ?? claims["account_user_id"]) as? String
        else { throw ProbeError.noSession }

        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: Enrollment.origin + Enrollment.path + "start")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("NewOldWorld/0.2", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-Id")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProbeError.unexpectedResponse }
        guard (200..<300).contains(http.statusCode) else { throw ProbeError.rejected(http.statusCode) }
        let responseBody = try CodexJSON.object(data)
        guard let subject = responseBody["account_user_id"] as? String,
              subject == user || subject == claims["user_id"] as? String else {
            throw ProbeError.noSession
        }
        try Enrollment.validate(responseBody, user: subject, now: Date().timeIntervalSince1970)
        print("NOW remote received a matching controller challenge")
    }

    // Only for matching the account returned over TLS. Never use decoded
    // claims as proof that the user has approved enrollment.
    private static func accountClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        guard let data = decodeBase64URL(String(parts[1])) else { return nil }
        return (try? CodexJSON.object(data))?["https://api.openai.com/auth"] as? [String: Any]
    }
}
