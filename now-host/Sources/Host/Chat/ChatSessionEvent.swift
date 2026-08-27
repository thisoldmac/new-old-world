import Foundation

/* The durable vocabulary below belongs to NOW, not to any provider.
   Providers can fragment text and tool calls however they need to; the
   adapter gives this layer stable identity and this reducer gives every
   consumer the same answer after a live run or a replay. */

protocol ChatStableID: RawRepresentable, Codable, Hashable, Sendable
where RawValue == String {
    init(_ rawValue: String)
}

extension ChatStableID {
    init(rawValue: String) { self.init(rawValue) }

    init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct ChatTurnID: ChatStableID {
    let rawValue: String
    init(_ rawValue: String) { self.rawValue = rawValue }
}

struct ChatEventID: ChatStableID {
    let rawValue: String
    init(_ rawValue: String) { self.rawValue = rawValue }
}

struct ChatCallID: ChatStableID {
    let rawValue: String
    init(_ rawValue: String) { self.rawValue = rawValue }
}

struct ChatPromptID: ChatStableID {
    let rawValue: String
    init(_ rawValue: String) { self.rawValue = rawValue }
}

struct ChatSessionEvent: Codable, Equatable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case userSubmitted(text: String)
        case promptQueued(promptID: ChatPromptID, text: String,
                          settings: ChatQueuedSettings? = nil)
        case promptEdited(promptID: ChatPromptID, text: String)
        case promptCancelled(promptID: ChatPromptID)
        case assistantDelta(text: String)
        case assistantFinal(text: String)
        case toolStarted(callID: ChatCallID, name: String,
                         argumentsJSON: String)
        case toolFinished(callID: ChatCallID, text: String,
                          imagePNG: Data?, isError: Bool)
        case providerActivity(text: String)
        case skillLoaded(name: String)
        case stopRequested
        case interrupted(reason: String?)
        case failed(message: String)
        case note(text: String)
        case turnFinished
    }

    let sessionID: ChatID
    let turnID: ChatTurnID
    let id: ChatEventID
    let sequence: UInt64
    let kind: Kind
}

enum ChatSessionState: Equatable, Sendable {
    case idle
    case queued
    case starting
    case streaming
    case runningTool
    case stopping
    case failed
    case interrupted
}

enum ChatActivityState: Equatable, Sendable {
    case pending
    case running
    case completed
    case failed
    case denied
    case interrupted
}

struct ChatProjectedRow: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case person
        case model
        case tool(name: String)
        case note
    }

    let id: String
    var kind: Kind
    var text: String
    var activityState: ChatActivityState?
    var providerReported = false
}

struct ChatQueuedPrompt: Equatable, Sendable {
    let id: ChatPromptID
    var text: String
    var settings: ChatQueuedSettings? = nil
}

/// Host identities stamped when a prompt enters the queue. Wire refs are
/// connection-scoped, so they are resolved before this value is persisted.
struct ChatQueuedSettings: Codable, Equatable, Sendable {
    var modelWireID: String
    var modelLabel: String?
    var mode: ChatMode
    var projectID: ChatProjectID?
    var projectLabel: String?
    var skills: [String]
}

/// A value projection: constructing it has no I/O and replaying the same
/// events always produces the same result. Sequence is the delivery
/// identity. Once a sequence has been reduced, a duplicate is ignored even
/// when a faulty sender gives it a different event id.
struct ChatSessionProjection: Equatable, Sendable {
    private(set) var settledRows: [ChatProjectedRow] = []
    private(set) var liveTail: String?
    private(set) var liveTailID: String?
    private(set) var state: ChatSessionState = .idle
    private(set) var queuedPrompts: [ChatQueuedPrompt] = []
    private(set) var providerTurns: [ChatTurn] = []
    private(set) var loadedSkills: [String] = []

    init(events: [ChatSessionEvent], recoveringAfterRestart: Bool = false) {
        var seenSequences = Set<UInt64>()
        for event in events.sorted(by: Self.ordered) {
            guard seenSequences.insert(event.sequence).inserted else { continue }
            reduce(event)
        }
        if recoveringAfterRestart {
            let lastID = events.max(by: { $0.sequence < $1.sequence })?.id
                .rawValue ?? "empty"
            settleInterruptedWork(
                interruptionID: ChatEventID("restart-\(lastID)-interrupted"))
        }
    }

    static func ordered(_ left: ChatSessionEvent,
                        _ right: ChatSessionEvent) -> Bool {
        if left.sequence != right.sequence {
            return left.sequence < right.sequence
        }
        return left.id.rawValue < right.id.rawValue
    }

    private mutating func reduce(_ event: ChatSessionEvent) {
        switch event.kind {
        case .userSubmitted(let text):
            settledRows.append(ChatProjectedRow(
                id: event.id.rawValue, kind: .person, text: text,
                activityState: nil))
            providerTurns.append(.user(text))
            state = .starting

        case .promptQueued(let id, let text, let settings):
            if let index = queuedPrompts.firstIndex(where: { $0.id == id }) {
                queuedPrompts[index].text = text
                queuedPrompts[index].settings = settings
            } else {
                queuedPrompts.append(ChatQueuedPrompt(
                    id: id, text: text, settings: settings))
            }
            if state == .idle || state == .queued { state = .queued }

        case .promptEdited(let id, let text):
            guard let index = queuedPrompts.firstIndex(where: { $0.id == id })
            else { break }
            queuedPrompts[index].text = text

        case .promptCancelled(let id):
            queuedPrompts.removeAll { $0.id == id }
            if queuedPrompts.isEmpty, state == .queued { state = .idle }

        case .assistantDelta(let text):
            if liveTail == nil { liveTail = "" }
            liveTail?.append(contentsOf: text)
            liveTailID = event.turnID.rawValue
            state = .streaming

        case .assistantFinal(let text):
            liveTail = nil
            liveTailID = nil
            settledRows.append(ChatProjectedRow(
                id: event.id.rawValue, kind: .model, text: text,
                activityState: nil))
            appendAssistantContent(.text(text))
            state = .streaming

        case .toolStarted(let callID, let name, let argumentsJSON):
            liveTail = nil
            if let index = settledRows.lastIndex(where: {
                $0.id == callID.rawValue
            }) {
                settledRows[index].kind = .tool(name: name)
                settledRows[index].text = name
                settledRows[index].activityState = .running
            } else {
                settledRows.append(ChatProjectedRow(
                    id: callID.rawValue, kind: .tool(name: name), text: name,
                    activityState: .running))
                appendAssistantContent(.toolCall(ChatToolCall(
                    id: callID.rawValue, name: name,
                    argumentsJSON: argumentsJSON)))
            }
            state = .runningTool

        case .toolFinished(let callID, let text, let imagePNG, let isError):
            if let index = settledRows.lastIndex(where: {
                $0.id == callID.rawValue
            }) {
                settledRows[index].activityState = isError ? .failed : .completed
            }
            providerTurns.append(ChatTurn(
                role: .tool,
                content: [.toolResult(id: callID.rawValue, text: text,
                                      imagePNG: imagePNG, isError: isError)]))
            state = isError ? .failed : .starting

        case .providerActivity(let text):
            settledRows.append(ChatProjectedRow(
                id: event.id.rawValue, kind: .tool(name: text), text: text,
                activityState: .pending, providerReported: true))

        case .skillLoaded(let name):
            if !loadedSkills.contains(name) { loadedSkills.append(name) }
            settledRows.append(ChatProjectedRow(
                id: event.id.rawValue, kind: .note,
                text: "Loaded skill \(name)", activityState: .completed))

        case .stopRequested:
            state = .stopping

        case .interrupted(let reason):
            settleInterruptedWork(interruptionID: event.id, reason: reason)

        case .failed(let message):
            settleLiveTail(
                eventID: ChatEventID("\(event.id.rawValue)-tail"),
                activityState: .failed)
            settledRows.append(ChatProjectedRow(
                id: event.id.rawValue, kind: .note, text: message,
                activityState: .failed))
            state = .failed

        case .note(let text):
            settledRows.append(ChatProjectedRow(
                id: event.id.rawValue, kind: .note, text: text,
                activityState: nil))

        case .turnFinished:
            liveTail = nil
            liveTailID = nil
            state = queuedPrompts.isEmpty ? .idle : .queued
        }
    }

    /// Apply one locally minted event. Runtime events are already monotonic
    /// and unique; replay/import retains the sorting and de-duplication path.
    mutating func appendOrdered(_ event: ChatSessionEvent) {
        reduce(event)
    }

    private mutating func settleInterruptedWork(
        interruptionID: ChatEventID, reason: String? = nil
    ) {
        guard state != .idle && state != .queued && state != .failed &&
                state != .interrupted else { return }
        let priorRowCount = settledRows.count
        settleLiveTail(eventID: ChatEventID(
            "\(interruptionID.rawValue)-tail"),
                       activityState: .interrupted)
        var markedActivity = false
        for index in settledRows.indices where
            settledRows[index].activityState == .running {
            settledRows[index].activityState = .interrupted
            markedActivity = true
        }
        if let reason, !reason.isEmpty {
            settledRows.append(ChatProjectedRow(
                id: interruptionID.rawValue, kind: .note, text: reason,
                activityState: .interrupted))
        } else if settledRows.count == priorRowCount && !markedActivity {
            settledRows.append(ChatProjectedRow(
                id: interruptionID.rawValue, kind: .note,
                text: "Turn interrupted",
                activityState: .interrupted))
        }
        state = .interrupted
    }

    private mutating func appendAssistantContent(_ content: ChatContent) {
        if let last = providerTurns.last, last.role == .assistant {
            providerTurns[providerTurns.count - 1] = ChatTurn(
                role: .assistant, content: last.content + [content])
        } else {
            providerTurns.append(ChatTurn(
                role: .assistant, content: [content]))
        }
    }

    private mutating func settleLiveTail(eventID: ChatEventID,
                                         activityState: ChatActivityState) {
        guard let text = liveTail, !text.isEmpty else {
            liveTail = nil
            return
        }
        settledRows.append(ChatProjectedRow(
            id: eventID.rawValue, kind: .model, text: text,
            activityState: activityState))
        providerTurns.append(ChatTurn(role: .assistant, content: [.text(text)]))
        liveTail = nil
        liveTailID = nil
    }

    var storedTranscript: StoredChatTranscript {
        StoredChatTranscript(
            rows: settledRows.map { row in
                switch row.kind {
                case .person:
                    return StoredChatRow(kind: .person, text: row.text)
                case .model:
                    return StoredChatRow(kind: .model, text: row.text)
                case .note:
                    return StoredChatRow(kind: .note, text: row.text)
                case .tool(let name):
                    let ok: Bool?
                    switch row.activityState {
                    case .completed: ok = true
                    case .failed, .denied, .interrupted: ok = false
                    default: ok = nil
                    }
                    return StoredChatRow(kind: .tool, text: row.text,
                                         toolName: name, toolOK: ok)
                }
            },
            turns: providerTurns)
    }
}

struct ChatDequeuedPrompt: Equatable, Sendable {
    let id: ChatPromptID
    let turnID: ChatTurnID
    let text: String
    let settings: ChatQueuedSettings?
}

/// The host pane's session authority. It owns the event log and derives every
/// other piece of lifecycle state from that log. Deltas join the in-memory log
/// immediately so the pane stays live, but disk writes happen only at semantic
/// boundaries: submit, queue mutation, tool transition, and turn completion.
final class ChatSessionRuntime {
    private let store: ChatStore?
    private let defaults: UserDefaults
    private(set) var sessionID: ChatID?
    private(set) var events: [ChatSessionEvent] = []
    private(set) var projection = ChatSessionProjection(events: [])
    private var activeTurnID: ChatTurnID?
    private var nextSequence: UInt64 = 1

    init(store: ChatStore?, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
    }

    var draft: String {
        get {
            guard let sessionID else { return "" }
            return defaults.string(forKey: draftKey(sessionID)) ?? ""
        }
        set {
            guard let sessionID else { return }
            if newValue.isEmpty {
                defaults.removeObject(forKey: draftKey(sessionID))
            } else {
                defaults.set(newValue, forKey: draftKey(sessionID))
            }
        }
    }

    func restore(_ id: ChatID,
                 recoveringAfterRestart: Bool = false) throws {
        sessionID = id
        events = try store?.loadEvents(id) ?? []
        projection = ChatSessionProjection(events: events)
        nextSequence = (events.map(\.sequence).max() ?? 0) + 1
        activeTurnID = unfinishedTurnID()
        guard recoveringAfterRestart, activeTurnID != nil,
              projection.state != .idle,
              projection.state != .queued, projection.state != .failed,
              projection.state != .interrupted else { return }
        append(.interrupted(reason: nil))
        try persist()
        activeTurnID = nil
    }

    @discardableResult
    func beginTurn(prompt: String,
                   turnID supplied: ChatTurnID? = nil) throws -> ChatTurnID {
        let turnID = supplied ?? ChatTurnID("turn-\(UUID().uuidString.lowercased())")
        activeTurnID = turnID
        append(.userSubmitted(text: prompt), turnID: turnID)
        try persist()
        return turnID
    }

    func receiveDelta(_ text: String) {
        guard !text.isEmpty, activeTurnID != nil else { return }
        append(.assistantDelta(text: text))
    }

    func beginTool(callID: ChatCallID, name: String,
                   argumentsJSON: String) throws {
        flushAssistantFinal()
        append(.toolStarted(callID: callID, name: name,
                            argumentsJSON: argumentsJSON))
        try persist()
    }

    func finishTool(callID: ChatCallID, text: String, imagePNG: Data?,
                    isError: Bool) throws {
        append(.toolFinished(callID: callID, text: text, imagePNG: imagePNG,
                             isError: isError))
        try persist()
    }

    func loadSkill(_ name: String) throws {
        append(.skillLoaded(name: name))
        try persist()
    }

    func reportProviderActivity(_ text: String) throws {
        append(.providerActivity(text: text))
        try persist()
    }

    func requestStop() throws {
        append(.stopRequested)
        try persist()
    }

    func finish(ok: Bool, code: String?, message: String?) throws {
        flushAssistantFinal()
        if ok {
            append(.turnFinished)
        } else if code == "cancelled" {
            append(.interrupted(reason: message))
        } else {
            let detail = [code, message].compactMap { $0 }
                .joined(separator: " - ")
            append(.failed(message: detail.isEmpty ? "provider-error" : detail))
        }
        try persist()
        activeTurnID = nil
    }

    @discardableResult
    func queue(_ text: String, settings: ChatQueuedSettings? = nil) throws
        -> ChatQueuedPrompt {
        let prompt = ChatQueuedPrompt(
            id: ChatPromptID("prompt-\(UUID().uuidString.lowercased())"),
            text: text, settings: settings)
        append(.promptQueued(promptID: prompt.id, text: text,
                             settings: settings),
               turnID: ChatTurnID("queued-\(prompt.id.rawValue)"))
        try persist()
        return prompt
    }

    func editQueuedPrompt(_ id: ChatPromptID, text: String) throws {
        guard projection.queuedPrompts.contains(where: { $0.id == id })
        else { return }
        append(.promptEdited(promptID: id, text: text),
               turnID: ChatTurnID("queued-\(id.rawValue)"))
        try persist()
    }

    @discardableResult
    func replaceQueuedPrompt(_ text: String,
                             settings: ChatQueuedSettings) throws
        -> ChatQueuedPrompt {
        for prompt in projection.queuedPrompts {
            append(.promptCancelled(promptID: prompt.id),
                   turnID: ChatTurnID("queued-\(prompt.id.rawValue)"))
        }
        return try queue(text, settings: settings)
    }

    func cancelQueuedPrompt(_ id: ChatPromptID) throws {
        guard projection.queuedPrompts.contains(where: { $0.id == id })
        else { return }
        append(.promptCancelled(promptID: id),
               turnID: ChatTurnID("queued-\(id.rawValue)"))
        try persist()
    }

    func takeNextQueuedPrompt() throws -> ChatDequeuedPrompt? {
        guard let prompt = projection.queuedPrompts.first else { return nil }
        let turnID = ChatTurnID("queued-\(prompt.id.rawValue)")
        append(.promptCancelled(promptID: prompt.id), turnID: turnID)
        activeTurnID = turnID
        append(.userSubmitted(text: prompt.text), turnID: turnID)
        try persist()
        return ChatDequeuedPrompt(id: prompt.id, turnID: turnID,
                                  text: prompt.text,
                                  settings: prompt.settings)
    }

    func persistBoundary() throws {
        try persist()
    }

    func addNote(_ text: String) throws {
        append(.note(text: text))
        try persist()
    }

    /// Remove one submitted prompt and everything it caused while retaining
    /// the exact durable prefix. Reconstructing that prefix from display rows
    /// loses event-only state such as loaded skills.
    func rewindToLastPrompt() throws -> String? {
        guard let result = ChatRewind.toLastPrompt(events: events)
        else { return nil }
        try installRewind(result)
        return result.prompt
    }

    func rewind(toPromptID id: String) throws -> String? {
        guard let result = ChatRewind.toPrompt(id: id, events: events)
        else { return nil }
        try installRewind(result)
        return result.prompt
    }

    func replace(with transcript: StoredChatTranscript) throws {
        guard let sessionID else { return }
        events = ChatSessionEvent.migrating(transcript, sessionID: sessionID)
        projection = ChatSessionProjection(events: events)
        nextSequence = (events.map(\.sequence).max() ?? 0) + 1
        activeTurnID = nil
        try persist()
    }

    /// Replace the transcript projection after a provider turn without
    /// dropping work somebody queued while that turn was running.
    func replaceTranscriptPreservingQueue(
        _ transcript: StoredChatTranscript
    ) throws {
        guard let sessionID else { return }
        let pending = projection.queuedPrompts
        events = ChatSessionEvent.migrating(transcript, sessionID: sessionID)
        nextSequence = (events.map(\.sequence).max() ?? 0) + 1
        for prompt in pending {
            append(.promptQueued(promptID: prompt.id, text: prompt.text,
                                 settings: prompt.settings),
                   turnID: ChatTurnID("queued-\(prompt.id.rawValue)"))
        }
        projection = ChatSessionProjection(events: events)
        activeTurnID = nil
        try persist()
    }

    private func append(_ kind: ChatSessionEvent.Kind,
                        turnID explicitTurnID: ChatTurnID? = nil) {
        guard let sessionID else { return }
        let turnID = explicitTurnID ?? activeTurnID
            ?? ChatTurnID("session-\(sessionID.rawValue)")
        let event = ChatSessionEvent(
            sessionID: sessionID, turnID: turnID,
            id: ChatEventID("event-\(UUID().uuidString.lowercased())"),
            sequence: nextSequence, kind: kind)
        nextSequence += 1
        events.append(event)
        projection.appendOrdered(event)
    }

    private func installRewind(_ result: ChatRewind.EventResult) throws {
        events = result.events
        projection = ChatSessionProjection(events: events)
        nextSequence = (events.map(\.sequence).max() ?? 0) + 1
        activeTurnID = nil
        try persist()
    }

    private func persist() throws {
        guard let store, let sessionID else { return }
        try store.saveEvents(events, for: sessionID)
    }

    private func flushAssistantFinal() {
        guard let text = projection.liveTail, !text.isEmpty else { return }
        append(.assistantFinal(text: text))
    }

    private func unfinishedTurnID() -> ChatTurnID? {
        var unfinished: ChatTurnID?
        for event in events {
            switch event.kind {
            case .userSubmitted:
                unfinished = event.turnID
            case .turnFinished, .failed, .interrupted:
                if unfinished == event.turnID { unfinished = nil }
            default:
                break
            }
        }
        return unfinished
    }

    private func draftKey(_ id: ChatID) -> String {
        "chat.draft.\(id.rawValue)"
    }
}

/// One in-process event authority per saved chat. The page, classic-wire
/// service, and local automation adapter all resolve through this registry, so
/// none of them can replace a newer complete log with a stale private copy.
@MainActor
final class ChatSessionRuntimeRegistry {
    let store: ChatStore
    let defaults: UserDefaults
    private var runtimes: [ChatID: ChatSessionRuntime] = [:]

    init(store: ChatStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
    }

    func runtime(for id: ChatID,
                 recoveringAfterRestart: Bool = false) throws
        -> ChatSessionRuntime {
        if let runtime = runtimes[id] { return runtime }
        let runtime = ChatSessionRuntime(store: store, defaults: defaults)
        try runtime.restore(
            id, recoveringAfterRestart: recoveringAfterRestart)
        runtimes[id] = runtime
        return runtime
    }

    func loadedRuntime(for id: ChatID) -> ChatSessionRuntime? {
        runtimes[id]
    }

    func remove(_ id: ChatID) {
        runtimes[id] = nil
    }
}

extension ChatSessionEvent {
    /// Deterministic IDs make a legacy file replay identically each time it is
    /// selected. This conversion stays in memory until `saveEvents` is called.
    static func migrating(_ transcript: StoredChatTranscript,
                          sessionID: ChatID) -> [ChatSessionEvent] {
        let turnID = ChatTurnID("legacy-turn-1")
        var sequence: UInt64 = 0
        var events: [ChatSessionEvent] = []

        func append(_ kind: Kind) {
            sequence += 1
            events.append(ChatSessionEvent(
                sessionID: sessionID, turnID: turnID,
                id: ChatEventID("legacy-event-\(sequence)"),
                sequence: sequence, kind: kind))
        }

        if transcript.turns.isEmpty {
            for (index, row) in transcript.rows.enumerated() {
                switch row.kind {
                case .person:
                    append(.userSubmitted(text: row.text))
                case .model:
                    append(.assistantFinal(text: row.text))
                case .note:
                    append(.note(text: row.text))
                case .tool:
                    let callID = ChatCallID("legacy-call-\(index + 1)")
                    append(.toolStarted(
                        callID: callID, name: row.toolName ?? row.text,
                        argumentsJSON: "{}"))
                    if let ok = row.toolOK {
                        append(.toolFinished(
                            callID: callID, text: row.text, imagePNG: nil,
                            isError: !ok))
                    }
                }
            }
        } else {
            for turn in transcript.turns {
                switch turn.role {
                case .user:
                    for case .text(let text) in turn.content {
                        append(.userSubmitted(text: text))
                    }
                case .assistant:
                    for content in turn.content {
                        switch content {
                        case .text(let text):
                            append(.assistantFinal(text: text))
                        case .toolCall(let call):
                            append(.toolStarted(
                                callID: ChatCallID(call.id), name: call.name,
                                argumentsJSON: call.argumentsJSON))
                        case .toolResult:
                            break
                        }
                    }
                case .tool:
                    for case .toolResult(let id, let text, let image,
                                         let isError) in turn.content {
                        append(.toolFinished(
                            callID: ChatCallID(id), text: text,
                            imagePNG: image, isError: isError))
                    }
                }
            }
            for row in transcript.rows where row.kind == .note {
                append(.note(text: row.text))
            }
        }
        if !events.isEmpty { append(.turnFinished) }
        return events
    }
}
