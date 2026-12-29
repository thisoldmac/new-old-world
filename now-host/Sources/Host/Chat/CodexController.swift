import CryptoKit
import Foundation
import Security

/// Only NOW's public enrollment record is stored on disk. The private key
/// remains in the Secure Enclave, scoped to the original enrollment tag.
struct CodexController: Codable, Sendable {
    enum Fault: String, Error {
        case enrollment = "Set up NOW Remote Control on the host."
        case callback = "Close any other sign-in window using port 1457 and try again."
        case browser = "Sign-in stopped. Try again in your browser."
        case record = "Check the saved NOW controller in Application Support."
        case code = "Enter a new eight-character pairing code from Desktop."
        case key = "Unlock this Mac and allow NOW to use its controller key."
        case account = "Sign in to Codex with the paired account."
        case pairing = "Check the paired computer in Codex Desktop."
        case offline = "Open Codex Desktop on the paired Mac."
        case challenge = "Check the controller identity and the host clock."
        case relay = "Check the host connection to Codex."
    }

    struct Identity: Codable, Sendable {
        let key_id, algorithm, protection_class, public_key_spki_der_base64: String
    }
    let client_id: String
    let identity: Identity
    static let path = "/backend-api/codex/remote/control/client"
    static let scope = ["remote_control_controller_websocket"]

    static let directory = directory(for: ProductIdentity.preferencesSuite)

    static func directory(for suite: String) -> URL {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/New Old World")
        guard suite != ProductIdentity.basePreferencesSuite else { return base }
        // A test host must never inherit the regular host's controller.
        // Keep arbitrary suite suffixes out of filesystem paths.
        return base.appendingPathComponent("Controllers-" + digest(Data(suite.utf8)), isDirectory: true)
    }

    static func record(in folder: URL = directory) -> URL? {
        ["Remote Control.json", "Remote Control Probe.json"].map { folder.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func save(in folder: URL = directory) throws {
        guard Self.record(in: folder) == nil else { throw Fault.record }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(UUID().uuidString)
        try JSONEncoder().encode(self).write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.linkItem(at: temporary, to: folder.appendingPathComponent("Remote Control.json"))
    }

    static func load(in folder: URL = directory) throws -> Self {
        guard let file = record(in: folder) else { throw Fault.enrollment }
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: file)),
              !value.client_id.isEmpty, value.client_id.utf8.count <= 160,
              value.client_id.utf8.allSatisfy({ (33...126).contains($0) }),
              value.identity.key_id.hasPrefix("now-"),
              UUID(uuidString: String(value.identity.key_id.dropFirst(4))) != nil,
              value.identity.algorithm == "ecdsa_p256_sha256",
              value.identity.protection_class == "os_protected_nonextractable" else { throw Fault.record }
        return value
    }

    static func digest(_ data: Data) -> String {
        Data(SHA256.hash(data: data)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func canonical(_ value: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    func payload(_ c: [String: Any], user: String, session: Session? = nil, enrolling: Bool = false) throws -> Data {
        let purpose = session == nil ? "remote_control_client_enrollment" : "remote_control_client_websocket"
        let path = Self.path + (session == nil ? (enrolling ? "/enroll/finish" : "/refresh/finish") : "")
        guard c["purpose"] as? String == purpose, c["audience"] as? String == purpose,
              c[session == nil ? "target_origin" : "targetOrigin"] as? String == "https://chatgpt.com", c[session == nil ? "target_path" : "targetPath"] as? String == path,
              c[session == nil ? "client_id" : "clientId"] as? String == client_id, c[session == nil ? "account_user_id" : "accountUserId"] as? String == user,
              let nonce = c["nonce"] as? String, nonce.utf8.count >= 43,
              nonce.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { throw Fault.challenge }
        var fields: [String: Any] = ["accountUserId": user, "clientId": client_id, "audience": purpose,
                                     "nonce": nonce, "targetOrigin": "https://chatgpt.com", "targetPath": path]
        if let session {
            let digest = Self.digest(Data(session.token.utf8))
            guard c["type"] as? String == "device_key_challenge",
                  c["scopes"] as? [String] == Self.scope,
                  c["tokenExpiresAt"] as? Int == session.expiry, Double(session.expiry) > Date().timeIntervalSince1970,
                  c["tokenSha256Base64url"] as? String == digest,
                  let id = c["sessionId"] as? String, !id.isEmpty else { throw Fault.challenge }
            fields["type"] = "remoteControlClientConnection"
            fields["sessionId"] = id
            fields["tokenExpiresAt"] = session.expiry
            fields["tokenSha256Base64url"] = digest
            fields["scopes"] = Self.scope
        } else {
            let hash = Self.digest(try canonical(["algorithm": identity.algorithm, "keyId": identity.key_id,
                "protectionClass": identity.protection_class, "publicKeySpkiDerBase64": identity.public_key_spki_der_base64]))
            // A first enrollment challenge precedes key creation. The relay
            // may omit the binding or send JSON null. Refresh requires it.
            let binding = c["device_identity_hash"]
            let unbound = binding == nil || binding is NSNull
            guard (enrolling && unbound) || binding as? String == hash,
                  let expiry = c["challenge_expires_at"] as? Int, Double(expiry) > Date().timeIntervalSince1970,
                  let id = c["challenge_id"] as? String, !id.isEmpty else { throw Fault.challenge }
            fields["type"] = "remoteControlClientEnrollment"
            fields["challengeExpiresAt"] = expiry
            fields["challengeId"] = id
            fields["deviceIdentitySha256Base64url"] = hash
        }
        return try canonical(["domain": "codex-device-key-sign-payload/v1", "payload": fields])
    }

    struct Session: Sendable {
        let token: String
        let expiry: Int
    }

    func signingKey() throws -> SecKey {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey, kSecAttrApplicationTag: Data(identity.key_id.utf8),
            kSecAttrKeyClass: kSecAttrKeyClassPrivate, kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecUseDataProtectionKeychain: false, kSecReturnRef: true
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let result, CFGetTypeID(result) == SecKeyGetTypeID() else { throw Fault.key }
        let key = result as! SecKey
        guard let pub = SecKeyCopyPublicKey(key),
              let bytes = SecKeyCopyExternalRepresentation(pub, nil) as Data?,
              let expected = Data(base64Encoded: identity.public_key_spki_der_base64),
              bytes.count == 65, expected.suffix(65) == bytes else { throw Fault.key }
        return key
    }

    static func sign(_ data: Data, with key: SecKey) throws -> String {
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, data as CFData, nil)
        else { throw Fault.key }
        return (signature as Data).base64EncodedString()
    }
}
