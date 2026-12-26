import Foundation

/// One bounded tail per running thread, including text received while
/// parked. Snapshot and sequence are captured together on the main actor.
@MainActor
final class ChatTurnReplay {
    private var history: [ChatTranscriptRow]
    private var partial = ""

    init(history: [ChatTranscriptRow], prompt: String) {
        self.history = history
        add(prompt, kind: "person")
    }

    var rows: [ChatTranscriptRow] {
        let live = partial.isEmpty ? [] : CodexTarget.lines(partial, kind: "model")
        return Array((history + live).suffix(ChatWireService.historyRows))
    }

    func add(_ text: String, kind: String) {
        history = Array((rows + CodexTarget.lines(text, kind: kind)).suffix(ChatWireService.historyRows))
        partial = ""
    }

    func record(_ event: ChatStreamEvent) {
        switch event {
        case .textDelta(let delta):
            partial += delta
            if partial.utf8.count > ChatDeltaChunking.controlCap {
                partial = String(decoding: partial.utf8.suffix(ChatDeltaChunking.controlCap), as: UTF8.self)
            }
        case .workSummary(let step):
            history = Array((rows + [step.row]).suffix(ChatWireService.historyRows))
            partial = ""
        case .activity, .finished: break
        }
    }

    func attach(to result: inout ChatResult) {
        result.rows = []
        for row in rows.reversed() {
            result.rows?.insert(row, at: 0)
            guard let frame = try? ControlMessageCodec.encode(.chatResult(result)),
                  frame.count < ChatDeltaChunking.controlCap else {
                result.rows?.removeFirst()
                break
            }
        }
    }
}
