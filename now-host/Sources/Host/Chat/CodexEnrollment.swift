import CryptoKit
import Foundation
import Security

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

enum CodexEnrollmentChallenge {
    static let origin = "https://chatgpt.com"
    static let path = CodexController.path + "/enroll/"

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
              }) else { throw CodexController.Fault.challenge }
    }
}

extension ControllerAPI {
    func startEnrollment() async throws -> Object {
        let start = try await call("/enroll/start", body: [:])
        guard let user = start["account_user_id"] as? String, users.contains(user) else { throw Fault.account }
        try CodexEnrollmentChallenge.validate(start, user: user, now: Date().timeIntervalSince1970)
        return start
    }

    static func pairingCode(_ input: String) throws -> String {
        let code = input.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
        guard code.range(of: "^[A-Z0-9]{8}$", options: .regularExpression) != nil else { throw Fault.code }
        return String(code.prefix(4)) + "-" + code.suffix(4)
    }

    func pair(_ code: String, in folder: URL = CodexController.directory) async throws {
        let device = try CodexController.load(in: folder)
        _ = try await call("/pair", body: ["client_id": device.client_id,
                                           "manual_pairing_code": try Self.pairingCode(code)])
        _ = try await destination(nil, device: device)
    }

    private func exchange(_ code: String, flow: CodexAuthorization) async throws -> String {
        let fields = ["grant_type": "authorization_code", "code": code, "redirect_uri": CodexAuthorization.callback,
                      "client_id": CodexAuthorization.client, "code_verifier": flow.verifier]
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var request = URLRequest(url: URL(string: "https://auth.openai.com/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.map { $0.key + "=" + $0.value.addingPercentEncoding(withAllowedCharacters: safe)! }
            .joined(separator: "&").utf8)
        let (data, response) = try await network.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let token = try CodexJSON.object(data)["access_token"] as? String else { throw Fault.browser }
        try validateAuthorization(token)
        return token
    }

    func validateAuthorization(_ token: String) throws {
        let claims = try Self.claims(token)
        let now = Date().timeIntervalSince1970
        let scopes = (claims["scp"] as? [String] ?? []) + (claims["scope"] as? String ?? "").split(separator: " ").map(String.init)
        guard let auth = claims["https://api.openai.com/auth"] as? Object,
              let login = users.first, !login.isEmpty,
              (auth["chatgpt_account_user_id"] ?? auth["account_user_id"]) as? String == login,
              auth["chatgpt_account_id"] == nil || auth["chatgpt_account_id"] as? String == account,
              let issued = claims["iat"] as? Double, (-60...300).contains(now - issued),
              let password = claims["pwd_auth_time"] as? Double, (-60...300).contains(now - password / 1000),
              Set(scopes) == [CodexAuthorization.scope] else { throw Fault.account }
    }

    func enroll(in folder: URL = CodexController.directory,
                authorize: @Sendable (CodexAuthorization, String) async throws -> String = {
                    try await CodexBrowserSignIn().start($0, account: $1)
                },
                create: @Sendable (Data) throws -> SecKey = ControllerAPI.createKey) async throws {
        guard CodexController.record(in: folder) == nil else { throw Fault.record }
        let start = try await startEnrollment()
        guard let user = start["account_user_id"] as? String, !user.isEmpty, users.contains(user),
              let id = start["client_id"] as? String, !id.isEmpty, id.utf8.count <= 160,
              id.utf8.allSatisfy({ (33...126).contains($0) }),
              let challenge = start["device_key_challenge"] as? Object,
              let token = challenge["challenge_token"] as? String, !token.isEmpty else { throw Fault.challenge }
        let flow = CodexAuthorization()
        let code = try await authorize(flow, account)
        let authorization = try await exchange(code, flow: flow)
        try Task.checkCancellation()
        guard CodexController.record(in: folder) == nil else { throw Fault.record }
        let keyID = "now-" + UUID().uuidString.lowercased()
        let tag = Data(keyID.utf8)
        let key = try create(tag)
        var saved = false
        defer {
            if !saved {
                SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag,
                               kSecUseDataProtectionKeychain: false] as CFDictionary)
            }
        }
        guard let publicKey = SecKeyCopyPublicKey(key),
              let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { throw Fault.key }
        let der = try P256.Signing.PublicKey(x963Representation: point).derRepresentation
        let device = CodexController(client_id: id, identity: .init(key_id: keyID,
            algorithm: "ecdsa_p256_sha256", protection_class: "os_protected_nonextractable",
            public_key_spki_der_base64: der.base64EncodedString()))
        let message = try device.payload(challenge, user: user, enrolling: true)
        let proof = ["algorithm": device.identity.algorithm, "key_id": keyID, "challenge_token": token,
                     "signature_der_base64": try CodexController.sign(message, with: key),
                     "signed_payload_base64": message.base64EncodedString()]
        let result = try await call("/enroll/finish", body: ["client_id": id, "step_up_token": authorization,
            "device_identity": try CodexJSON.object(JSONEncoder().encode(device.identity)), "device_key_proof": proof])
        guard result["client_id"] as? String == id, result["account_user_id"] as? String == user,
              result["scopes"] as? [String] == CodexController.scope else { throw Fault.challenge }
        do { try device.save(in: folder) } catch { throw Fault.record }
        saved = true
    }

    private static func createKey(_ tag: Data) throws -> SecKey {
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           .privateKeyUsage, nil) else { throw Fault.key }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            kSecAttrTokenID: kSecAttrTokenIDSecureEnclave, kSecUseDataProtectionKeychain: false,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag,
                                 kSecAttrAccessControl: access, kSecAttrLabel: "New Old World Remote Control"] as [CFString: Any]
        ]
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw Fault.key }
        return key
    }
}
