import Foundation

/// Only a refused resume is eligible for handoff. Never retry turn/start,
/// where the writer might have accepted the message before the error.
struct CodexWriterBusy: Error {}
struct CodexNotSubmitted: Error {
    var reason = "Not sent. Another Codex window owns this thread."
}

extension CodexAppServerClient {
    func ownerStream(_ target: CodexTarget, prompt: String, review: CodexReview? = nil,
                     clientID: String = UUID().uuidString.lowercased()) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { sink in
            let task = Task {
                do {
                    try await self.submitToOwner(target, prompt: prompt, clientID: clientID, review: review, sink: sink)
                    sink.yield(.finished(.endTurn))
                    sink.finish()
                } catch {
                    sink.finish(throwing: error)
                }
            }
            sink.onTermination = { _ in task.cancel() }
        }
    }

    func enqueue(_ target: CodexTarget, prompt: String,
                 clientID: String = UUID().uuidString.lowercased()) async throws -> String {
        try Task.checkCancellation()
        // Even on Stop, collect the receipt so cleanup can address only
        // this submission. Never resend a request with an unknown outcome.
        let data = try await Task {
            try await request(method: "thread/queue/add", params: [
                "threadId": target.id, "clientUserMessageId": clientID,
                "input": [["type": "text", "text": prompt]]
            ])
        }.value
        guard let queued = try CodexJSON.object(data)["queuedSubmission"] as? [String: Any],
              queued["clientUserMessageId"] as? String == clientID,
              let submission = queued["id"] as? String, !submission.isEmpty else {
            throw CodexDiagnostics.failure("Missing Desktop queue receipt. Check Codex before retrying.")
        }
        return submission
    }

    private func submitToOwner(_ target: CodexTarget, prompt: String, clientID: String,
                               review: CodexReview?, sink: AsyncThrowingStream<ChatStreamEvent, Error>.Continuation) async throws {
        CodexDiagnostics.trace("request Desktop queue receipt")
        let submission = try await enqueue(target, prompt: prompt, clientID: clientID)
        sink.yield(.activity("Queued in Codex. Approvals appear on the host."))
        var accepted = false
        var detailed = true
        var nextStatus = ContinuousClock.now
        var progress = OwnerProgress()
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(600))
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                if !accepted {
                    let queue = try await request(method: "thread/queue/list", params: ["threadId": target.id])
                    let page = try CodexJSON.object(queue)
                    guard let rows = page["data"] as? [[String: Any]] else {
                        throw CodexDiagnostics.failure("Desktop queue list unreadable. Check Codex before retrying.")
                    }
                    if rows.contains(where: { $0["id"] as? String == submission }) || page["nextCursor"] is String {
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        continue
                    }
                }
                if !accepted {
                    accepted = true
                    sink.yield(.activity("Working in Codex. Stop here ends monitoring."))
                }
                var match: OwnerTurn?
                if detailed {
                    do {
                        match = try Self.ownerTurn(await latestOwnerHistory(target.id), clientID: clientID)
                    } catch {
                        try Task.checkCancellation()
                        detailed = false
                    }
                }
                // A newer Desktop turn may already be ahead of ours.
                if match == nil {
                    match = try Self.ownerTurn(await historyData(target, cursor: nil), clientID: clientID)
                }
                if let match {
                    for event in progress.consume(match.items) { sink.yield(event) }
                    if match.status == "completed" {
                        guard !match.text.isEmpty else { break }
                        sink.yield(.textDelta(match.text))
                        if let elapsed = match.elapsed { sink.yield(.workSummary(elapsed)) }
                        return
                    }
                    if let failure = match.failure {
                        throw ChatFault.refuse(code: "provider-error", reason: failure)
                    }
                    if let review, ContinuousClock.now >= nextStatus {
                        let state = await desktopWait(target.id)
                        try Task.checkCancellation()
                        await review.desktopWaiting(state)
                        nextStatus = .now.advanced(by: .seconds(3))
                    }
                    // Another app-server can report an unfinished rollout as
                    // interrupted until the owner persists its completion.
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        } catch {
            // A dropped guest loses its monitor, not its queued work.
            if !accepted, await review?.disconnected != true { await withdraw(target.id, submission) }
            throw error
        }
        if !accepted { await withdraw(target.id, submission) }
        throw ChatFault.refuse(code: "provider-error", reason: "Check the owning Codex window before retrying.")
    }

    private func withdraw(_ thread: String, _ submission: String) async {
        // Cancellation of the monitor must not cancel this cleanup RPC.
        await Task {
            _ = try? await request(method: "thread/queue/delete", params: [
                "threadId": thread, "queuedSubmissionId": submission])
        }.value
    }

    struct OwnerTurn {
        let status: String
        let text: String
        let items: [[String: Any]]
        let elapsed: ChatStep?
        let failure: String?
    }

    static func ownerTurn(_ data: Data, clientID: String) throws -> OwnerTurn? {
        guard let turns = try CodexJSON.object(data)["data"] as? [[String: Any]] else {
            throw CodexDiagnostics.failure("Desktop turn history unreadable. Check Codex before retrying.")
        }
        for turn in turns {
            guard let items = turn["items"] as? [[String: Any]],
                  items.contains(where: { $0["type"] as? String == "userMessage" &&
                      $0["clientId"] as? String == clientID }),
                  let status = turn["status"] as? String else { continue }
            let text = items.compactMap { item -> String? in
                guard item["type"] as? String == "agentMessage",
                      item["phase"] as? String == "final_answer" else { return nil }
                return item["text"] as? String
            }.joined(separator: "\n")
            return OwnerTurn(status: status, text: text, items: items, elapsed: ChatStep.elapsed(turn),
                             failure: CodexTurnFailure.message(turn))
        }
        return nil
    }
}

// The reader sees repeated snapshots of a persisted turn, not live deltas.
// A tool may first appear as running and then finish under the same ID.
private struct OwnerProgress {
    private var started = Set<String>()
    private var finished = Set<String>()

    mutating func consume(_ items: [[String: Any]]) -> [ChatStreamEvent] {
        var events: [ChatStreamEvent] = []
        for item in items {
            guard let id = item["id"] as? String, !id.isEmpty, !finished.contains(id),
                  let type = item["type"] as? String else { continue }
            if item["status"] as? String == "inProgress" {
                if started.insert(id).inserted { events.append(.activity(CodexStep.project(item)?.activeLabel ?? "Running a tool...")) }
                continue
            }
            finished.insert(id)
            switch type {
            case "reasoning":
                events.append(.activity("Thinking..."))
            case "agentMessage":
                if item["phase"] as? String == "commentary",
                   let text = item["text"] as? String, !text.isEmpty {
                    events.append(.textDelta(text + "\n"))
                }
            default:
                if let step = CodexStep.project(item) { events.append(.workSummary(step)) }
            }
        }
        return events
    }
}
