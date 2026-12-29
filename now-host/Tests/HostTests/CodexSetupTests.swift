import Foundation
import XCTest
@testable import Host

final class CodexSetupTests: XCTestCase {
    func testControllerRecordsFollowTheHostProfile() {
        let base = ProductIdentity.basePreferencesSuite
        let normal = CodexController.directory(for: base)
        let isolated = CodexController.directory(for: base + ".qa")
        XCTAssertEqual(normal.lastPathComponent, "New Old World")
        XCTAssertNotEqual(normal, isolated)
        XCTAssertNotEqual(isolated, CodexController.directory(for: base + ".other"))
        XCTAssertEqual(isolated.deletingLastPathComponent().path, normal.path)
        XCTAssertEqual(CodexController.directory(for: base + "./../test").deletingLastPathComponent().path, normal.path)
    }

    func testLocalBrowserReturnBindsStateHostAndPath() throws {
        let flow = CodexAuthorization()
        let items = try XCTUnwrap(URLComponents(url: flow.url(account: "test"), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "code_challenge" }?.value, CodexController.digest(Data(flow.verifier.utf8)))
        XCTAssertFalse(flow.url(account: "test").absoluteString.contains(flow.verifier))
        let request = "GET /auth/callback?state=\(flow.state)&code=ok HTTP/1.1\r\nHost: localhost:1457\r\n\r\n"
        XCTAssertEqual(try flow.callbackResult(request)?.get(), "ok")
        XCTAssertThrowsError(try flow.callbackResult(request.replacingOccurrences(of: "code=ok", with: "error=denied"))?.get())
        XCTAssertNil(CodexAuthorization().callbackResult(request))
        for bad in ["code=ok&code=no", "code=ok&error=no", "code=", "code=ok&state=no"] {
            XCTAssertNil(try? flow.callbackResult(request.replacingOccurrences(of: "code=ok", with: bad))?.get())
        }
        XCTAssertNil(try? flow.callbackResult(request.replacingOccurrences(of: "localhost", with: "example.org"))?.get())
        XCTAssertNil(try? flow.callbackResult(request.replacingOccurrences(of: "/callback", with: "/other"))?.get())
    }

    func testEnrollmentProofAndLocalRecord() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let device = CodexController(client_id: "local", identity: .init(key_id: "now-" + UUID().uuidString,
            algorithm: "ecdsa_p256_sha256", protection_class: "os_protected_nonextractable",
            public_key_spki_der_base64: "fixture"))
        var challenge: [String: Any] = [
            "purpose": "remote_control_client_enrollment", "audience": "remote_control_client_enrollment",
            "target_origin": "https://chatgpt.com", "target_path": CodexController.path + "/enroll/finish",
            "nonce": String(repeating: "a", count: 43), "challenge_id": "one", "client_id": "local",
            "account_user_id": "user", "challenge_expires_at": Int(Date().timeIntervalSince1970) + 120
        ]
        XCTAssertThrowsError(try device.payload(challenge, user: "user"))
        XCTAssertNoThrow(try device.payload(challenge, user: "user", enrolling: true))
        challenge["device_identity_hash"] = NSNull()
        XCTAssertNoThrow(try device.payload(challenge, user: "user", enrolling: true))
        challenge["target_path"] = CodexController.path + "/refresh/finish"
        XCTAssertThrowsError(try device.payload(challenge, user: "user"))
        challenge["target_path"] = CodexController.path + "/enroll/finish"
        challenge["device_identity_hash"] = 123
        XCTAssertThrowsError(try device.payload(challenge, user: "user", enrolling: true))
        challenge["device_identity_hash"] = "other"
        XCTAssertThrowsError(try device.payload(challenge, user: "user", enrolling: true))
        try device.save(in: folder)
        XCTAssertEqual(try CodexController.load(in: folder).client_id, "local")
        XCTAssertThrowsError(try device.save(in: folder))
        try FileManager.default.moveItem(at: XCTUnwrap(CodexController.record(in: folder)),
            to: folder.appendingPathComponent("Remote Control Probe.json"))
        XCTAssertThrowsError(try device.save(in: folder))
        XCTAssertEqual(try CodexController.load(in: folder).identity.key_id, device.identity.key_id)
        XCTAssertEqual(try ControllerAPI.pairingCode("abcd 12-34"), "ABCD-1234")
        XCTAssertThrowsError(try ControllerAPI.pairingCode("abc"))
    }

    func testEnrollmentChecksAccountFreshnessAndScope() throws {
        func token(_ user: String, age: Double = 0, scope: String = CodexAuthorization.scope) throws -> String {
            let now = Date().timeIntervalSince1970 - age
            let claims: [String: Any] = ["https://api.openai.com/auth": [
                "chatgpt_account_id": "test", "chatgpt_account_user_id": user],
                "iat": now, "pwd_auth_time": now * 1000, "scp": [scope]]
            return "local." + (try CodexJSON.data(claims)).base64EncodedString() + ".test"
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let api = try ControllerAPI(auth: CodexJSON.data(["authMethod": "chatgpt", "authToken": token("one")]), network: session)
        XCTAssertNoThrow(try api.validateAuthorization(token("one")))
        XCTAssertThrowsError(try api.validateAuthorization(token("other")))
        XCTAssertThrowsError(try api.validateAuthorization(token("one", age: 3600)))
        XCTAssertThrowsError(try api.validateAuthorization(token("one", scope: "other")))
    }
}

private final class LocalEnrollment: URLProtocol, @unchecked Sendable {
    static func login() throws -> String {
        let now = Date().timeIntervalSince1970
        let claims: [String: Any] = ["https://api.openai.com/auth": [
            "chatgpt_account_id": "test", "chatgpt_account_user_id": "local"],
            "iat": now, "pwd_auth_time": now * 1000, "scp": [CodexAuthorization.scope]]
        return "local." + (try CodexJSON.data(claims)).base64EncodedString() + ".test"
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let result: [String: Any]
            switch url.absoluteString {
            case "https://chatgpt.com/backend-api/codex/remote/control/client/enroll/start":
                result = ["client_id": "local", "account_user_id": "local", "device_key_challenge": [
                    "purpose": "remote_control_client_enrollment", "audience": "remote_control_client_enrollment",
                    "target_origin": "https://chatgpt.com", "target_path": CodexController.path + "/enroll/finish",
                    "nonce": String(repeating: "A", count: 43), "challenge_id": "id", "challenge_token": "test", "device_identity_hash": NSNull(),
                    "client_id": "local", "account_user_id": "local", "challenge_expires_at": Int(Date().timeIntervalSince1970) + 60]]
            case "https://auth.openai.com/oauth/token":
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                result = ["access_token": try Self.login()]
            case "https://chatgpt.com/backend-api/codex/remote/control/client/enroll/finish":
                result = ["client_id": "local", "account_user_id": "local", "scopes": CodexController.scope]
            case "https://chatgpt.com/backend-api/wham/remote/control/client/pair":
                result = [:]
            case "https://chatgpt.com/backend-api/codex/remote/control/clients/local/environments?limit=100":
                result = ["items": [["env_id": "desk", "online": true]]]
            default: throw URLError(.unsupportedURL)
            }
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try CodexJSON.data(result))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

extension CodexSetupTests {
    @MainActor
    func testFreshSetupWithoutBrowserNetworkOrPermanentKey() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalEnrollment.self]
        let network = URLSession(configuration: config)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            network.invalidateAndCancel()
            try? FileManager.default.removeItem(at: folder)
        }
        let api = try ControllerAPI(auth: CodexJSON.data(["authMethod": "chatgpt",
            "authToken": LocalEnrollment.login()]), network: network)
        try await api.enroll(in: folder, authorize: { flow, account in
            XCTAssertEqual(account, "test")
            return try XCTUnwrap(flow.callbackResult("GET /auth/callback?state=\(flow.state)&code=test HTTP/1.1\r\nHost: localhost:1457\r\n\r\n")?.get())
        }, create: { _ in
            try XCTUnwrap(SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits: 256, kSecAttrIsPermanent: false] as CFDictionary, nil))
        })
        let record = try Data(contentsOf: XCTUnwrap(CodexController.record(in: folder)))
        XCTAssertEqual(Set(try CodexJSON.object(record).keys), ["client_id", "identity"])
        try await api.pair("ABCD-1234", in: folder)
    }
}
