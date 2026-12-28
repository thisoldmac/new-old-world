import Foundation

enum CodexRequestID: Hashable, Sendable {
    case number(Int), string(String)
    init?(_ raw: Any?) {
        if let number = raw as? Int { self = .number(number) }
        else if let text = raw as? String { self = .string(text) }
        else { return nil }
    }

    var value: Any {
        switch self {
        case .number(let id): return id
        case .string(let id): return id
        }
    }
}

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
    private let parts: Bool
    private var desktopWait: String?
    private var occupied = false
    private var currentRequest: CodexRequestID?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func available() async -> Bool {
        if occupied {
            await withCheckedContinuation { waiting.append($0) }
        } else { occupied = true }
        guard !stopped, !Task.isCancelled else {
            advance()
            return false
        }
        return true
    }

    private func advance() {
        if waiting.isEmpty { occupied = false }
        else { waiting.removeFirst().resume() }
    }
    private var reply: CheckedContinuation<Bool, Never>?
    private var expiry: Task<Void, Never>?
    private var stopped = false
    private var question: CodexQuestion?
    private var response: CheckedContinuation<String?, Never>?

    func ask(_ item: CodexQuestion, source: CodexRequestID? = nil, index: Int = 1, count: Int = 1) async -> String? {
        guard fits(item.prompt), await available() else { return nil }
        guard !stopped, !Task.isCancelled else { advance(); return nil }
        return await withCheckedContinuation { continuation in
            currentRequest = source
            question = item
            response = continuation
            // Keep the numbered prompt usable by older clients. Omit the
            // optional menu if escaping its labels would crowd the frame.
            let labels = item.choices.map { CloudText.displayable($0) }
            let fits = !labels.isEmpty && ((try? JSONEncoder().encode(labels).count) ?? Int.max) <= 1024
            pending = ChatStatus(id: request, text: "Waiting for your answer", question: item.prompt,
                questionIndex: count > 1 ? index : nil, questionCount: count > 1 ? count : nil,
                choiceLabels: fits ? labels : nil, freeText: item.freeText,
                allowRef: "q" + UUID().uuidString.prefix(7), denyRef: "d" + UUID().uuidString.prefix(7))
            scheduleExpiry()
            present()
        }
    }

    init(request: Int, parts: Bool = false, hasLibraryGrant: @escaping () -> Bool = { false },
         deliver: @escaping (ChatStatus) -> Void) {
        self.hasLibraryGrant = hasLibraryGrant
        self.parts = parts
        self.request = request
        self.deliver = deliver
    }

    // The library grant covers the writer handoff only. A parked turn
    // keeps its original grant, even if the same machine reconnects.
    var desktopID: String?
    var desktopSession: CodexRelaySession?
    var canAttachToDesktop: Bool { !stopped && hasLibraryGrant() }

    func ask(_ detail: String, source: CodexRequestID? = nil) async -> Bool {
        guard fits(detail), detail.utf8.allSatisfy({ (32...126).contains($0) }),
              await available() else { return false }
        guard !stopped, !Task.isCancelled else { advance(); return false }
        return await withCheckedContinuation { continuation in
            currentRequest = source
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

    private func fits(_ text: String) -> Bool {
        guard !stopped else { return false }
        guard text.utf8.count <= (parts ? 8192 : 768) else {
            let reason = "Request too long for this guest. Skipped without approval."
            deliver(ChatStatus(id: request, text: reason, phase: .failed, verb: "Review", outcome: reason))
            return false
        }
        return true
    }

    func desktopWaiting(_ state: String?) {
        guard !stopped, desktopWait != state else { return }
        desktopWait = state
        if pending == nil { sendDesktopWait() }
    }

    private func sendDesktopWait() {
        let text = desktopWait == "approval" ? "Desktop needs approval"
            : desktopWait == "question" ? "Desktop needs an answer" : "Working in Codex"
        deliver(ChatStatus(id: request, text: text, desktopWait: desktopWait ?? "clear"))
    }

    func present() {
        guard var frame = pending else {
            if desktopWait != nil { sendDesktopWait() }
            return
        }
        let text = frame.question ?? frame.approval ?? ""
        if text.utf8.count <= 768 {
            deliver(frame)
            return
        }
        frame.reviewKind = frame.question == nil ? "approval" : "question"
        frame.question = nil
        frame.approval = nil
        let scalars = text.unicodeScalars
        var pieces = [String]()
        var piece = ""
        for scalar in scalars {
            if piece.unicodeScalars.count == 512 {
                pieces.append(piece)
                piece = ""
            }
            piece.unicodeScalars.append(scalar)
        }
        pieces.append(piece)
        frame.reviewCount = pieces.count
        let labels = frame.choiceLabels
        for (index, part) in pieces.enumerated() {
            frame.choiceLabels = index == pieces.count - 1 ? labels : nil
            frame.reviewIndex = index
            frame.reviewPart = part
            deliver(frame)
        }
    }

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

    func resolved(_ id: CodexRequestID, questionID: String? = nil) {
        // A Desktop answer can reach the main actor after the guest has
        // advanced to another question under the same batch identity.
        if let questionID, question?.id != questionID { return }
        guard currentRequest == id, let ref = pending?.allowRef else { return }
        finish(false)
        deliver(ChatStatus(id: request, text: "Request closed", expiredRef: ref))
    }

    private func finish(_ allowed: Bool, value: String? = nil) {
        currentRequest = nil
        expiry?.cancel()
        expiry = nil
        question = nil
        response?.resume(returning: value)
        response = nil
        pending = nil
        reply?.resume(returning: allowed)
        reply = nil
        advance()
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
            action = params["networkApprovalContext"] is [String: Any] ? "Allow network access" : "Run command"
            for name in ["command", "cwd", "networkApprovalContext", "additionalPermissions"] {
                if let value = params[name], !(value is NSNull) { fields[name] = value }
            }
            guard fields["command"] != nil || fields["networkApprovalContext"] != nil else { return nil }
        case "item/fileChange/requestApproval":
            action = "Allow file changes"
            if let root = params["grantRoot"] as? String { fields["grantRoot"] = root }
            if fields.isEmpty { fields["scope"] = "Proposed file changes" }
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
