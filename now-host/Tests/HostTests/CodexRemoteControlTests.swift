import Foundation
import XCTest
@testable import Host

// A controller asks to pair with a host. The stock remoteControl/pairing/start
// RPC runs on the host and would pair the wrong process if called here.
private enum ProbeError: Error {
    case noSession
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
            try CodexEnrollmentChallenge.validate(["client_id": "device", "account_user_id": "user",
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
        let api = try await ControllerAPI.authorized(reader)
        defer { api.network.invalidateAndCancel() }
        let start = try await api.startEnrollment()
        let challenge = try XCTUnwrap(start["device_key_challenge"] as? ControllerAPI.Object)
        let user = try XCTUnwrap(start["account_user_id"] as? String)
        let client = try XCTUnwrap(start["client_id"] as? String)
        let device = CodexController(client_id: client, identity: .init(key_id: "now-" + UUID().uuidString,
            algorithm: "ecdsa_p256_sha256", protection_class: "os_protected_nonextractable",
            public_key_spki_der_base64: "fixture"))
        _ = try device.payload(challenge, user: user, enrolling: true)
    }
}
