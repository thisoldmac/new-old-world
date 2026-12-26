import Foundation

enum CodexMode: String, Sendable {
    case ask = "Ask", auto = "Auto", bypass = "Bypass"
    var policy: String { self == .bypass ? "never" : "on-request" }
    var reviewer: String { self == .auto ? "auto_review" : "user" }
    var sandbox: String { self == .bypass ? "dangerFullAccess" : "workspaceWrite" }
    var turnSandbox: [String: Any] {
        if self == .bypass { return ["type": sandbox] }
        return ["type": sandbox, "networkAccess": false, "writableRoots": [String]()]
    }
}

/// Decisions belong to one live turn, including while it is parked.
@MainActor
final class CodexReview {
    private let hasLibraryGrant: () -> Bool
    private let deliver: (ChatStatus) -> Void
    private let request: Int
    var awaitingDecision: Bool { pending != nil }
    private var pending: ChatStatus?
    private var reply: CheckedContinuation<Bool, Never>?
    private var expiry: Task<Void, Never>?
    private var stopped = false
    private var question: CodexQuestion?
    private var response: CheckedContinuation<String?, Never>?

    func ask(_ item: CodexQuestion) async -> String? {
        guard !stopped, pending == nil else { return nil }
        return await withCheckedContinuation { continuation in
            question = item
            response = continuation
            // Keep the numbered prompt usable by older clients. Omit the
            // optional menu if escaping its labels would crowd the frame.
            let labels = item.choices.map { CloudText.displayable($0) }
            let fits = !labels.isEmpty && ((try? JSONEncoder().encode(labels).count) ?? Int.max) <= 1024
            pending = ChatStatus(id: request, text: "Waiting for your answer", question: item.prompt,
                choiceLabels: fits ? labels : nil, freeText: item.freeText,
                allowRef: "q" + UUID().uuidString.prefix(7), denyRef: "d" + UUID().uuidString.prefix(7))
            scheduleExpiry()
            present()
        }
    }

    init(request: Int, hasLibraryGrant: @escaping () -> Bool = { false },
         deliver: @escaping (ChatStatus) -> Void) {
        self.hasLibraryGrant = hasLibraryGrant
        self.request = request
        self.deliver = deliver
    }

    // The library grant covers the writer handoff only. A parked turn
    // keeps its original grant, even if the same machine reconnects.
    var canAttachToDesktop: Bool { !stopped && hasLibraryGrant() }

    func ask(_ detail: String) async -> Bool {
        guard !stopped, pending == nil, detail.utf8.count <= 768,
              detail.utf8.allSatisfy({ (32...126).contains($0) }) else { return false }
        return await withCheckedContinuation { continuation in
            reply = continuation
            pending = ChatStatus(id: request, text: "Codex needs approval", approval: detail,
                allowRef: "a" + UUID().uuidString.prefix(7), denyRef: "d" + UUID().uuidString.prefix(7))
            scheduleExpiry()
            present()
        }
    }

    private func scheduleExpiry() {
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
            guard let self, let ref = pending?.allowRef else { return }
            finish(false)
            deliver(ChatStatus(id: request, text: "Request expired", expiredRef: ref))
        }
    }

    /// Rejoining presents fresh one-use references without restarting
    /// the original timeout or treating a connection as consent.
    func renewReferences() {
        guard pending != nil else { return }
        pending?.allowRef = (question == nil ? "a" : "q") + UUID().uuidString.prefix(7)
        pending?.denyRef = "d" + UUID().uuidString.prefix(7)
    }

    func present() { if let pending { deliver(pending) } }

    func answer(_ ref: String, text: String? = nil) -> Bool {
        guard let pending, ref == pending.allowRef || ref == pending.denyRef else { return false }
        if let question, ref == pending.allowRef {
            guard let text, let value = question.resolve(text) else { return false }
            finish(false, value: value)
            return true
        }
        guard text == nil else { return false }
        finish(ref == pending.allowRef)
        return true
    }

    private(set) var disconnected = false

    func disconnect() {
        if !stopped { disconnected = true }
        stop()
    }

    func stop() { stopped = true; finish(false) }

    private func finish(_ allowed: Bool, value: String? = nil) {
        expiry?.cancel()
        expiry = nil
        question = nil
        response?.resume(returning: value)
        response = nil
        pending = nil
        reply?.resume(returning: allowed)
        reply = nil
    }
}

struct CodexDecision: Sendable {
    let detail: String
    let permissions: Data?

    init?(method: String, params: [String: Any]) {
        var fields: [String: Any] = [:]
        var permissions: Data?
        let action: String
        switch method {
        case "item/commandExecution/requestApproval":
            action = "Run command"
            for name in ["command", "cwd", "networkApprovalContext", "additionalPermissions"] {
                if let value = params[name], !(value is NSNull) { fields[name] = value }
            }
            guard fields["command"] != nil || fields["networkApprovalContext"] != nil else { return nil }
        case "item/fileChange/requestApproval":
            action = "Allow file changes"
            fields["grantRoot"] = params["grantRoot"]
        case "item/permissions/requestApproval":
            action = "Grant for this turn"
            guard let profile = params["permissions"] as? [String: Any],
                  let data = try? CodexJSON.data(profile) else { return nil }
            permissions = data
            fields["permissions"] = profile
            fields["cwd"] = params["cwd"]
        default: return nil
        }
        if let reason = params["reason"] as? String { fields["reason"] = reason }
        guard !fields.isEmpty, let data = try? JSONSerialization.data(withJSONObject: fields,
            options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        self.permissions = permissions
        // Preserve non-Roman paths without substituting lookalike '?' characters.
        let json = String(decoding: data, as: UTF8.self)
        detail = action + " " + json.utf16.map { unit in
            unit < 127 ? String(UnicodeScalar(unit)!) : String(format: "\\u%04X", unit)
        }.joined()
    }

    func result(_ allowed: Bool) -> [String: Any] {
        if let permissions {
            return ["permissions": allowed ? ((try? CodexJSON.object(permissions)) ?? [:]) : [:], "scope": "turn"]
        }
        return ["decision": allowed ? "accept" : "decline"]
    }
}
