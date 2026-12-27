import Foundation

/// One socket per guest-started turn. A failed write has an unknown
/// disposition, so the writer never reconnects or retries a command.
final class CodexRelayTransport: CodexAppServerTransport, @unchecked Sendable {
    private let connection: CodexRelayConnection
    private let lock = NSLock()
    private var writer: Task<Void, Never>?
    private var reader: Task<Void, Never>?
    private var termination: (@Sendable () -> Void)?
    private var closed = false
    private let queue = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(32))

    init(_ connection: CodexRelayConnection) { self.connection = connection }

    func start(receive: @escaping @Sendable (String) -> Void,
               terminated: @escaping @Sendable () -> Void) throws {
        try lock.withLock {
            guard !closed, writer == nil else { throw CodexController.Fault.relay }
            termination = terminated
            let frames = CodexRelayFrames(client: connection.client, host: connection.host)
            let socket = connection.socket
            writer = Task { [weak self, stream = queue.stream] in
                var outbound = frames
                do {
                    for await message in stream {
                        try Task.checkCancellation()
                        for frame in try outbound.send(message) { try await socket.send(.string(frame)) }
                    }
                    try await socket.send(.string(outbound.close()))
                } catch {}
                self?.finish()
            }
            reader = Task { [weak self] in
                var inbound = frames
                do {
                    while !Task.isCancelled {
                        let data = try await socket.readFrame()
                        if let line = try inbound.receive(data) { receive(line) }
                    }
                } catch {}
                self?.finish()
            }
        }
    }

    func send(_ data: Data) throws {
        guard data.count <= CodexRPC.maxRecordBytes,
              case .enqueued = queue.continuation.yield(data) else {
            finish()
            throw CodexController.Fault.relay
        }
    }

    func stop() {
        queue.continuation.finish()
        if lock.withLock({ writer == nil }) { finish() }
        else {
            Task { [self] in
                try? await Task.sleep(for: .seconds(2))
                finish()
            }
        }
    }

    private func finish() {
        let callback = lock.withLock { () -> (@Sendable () -> Void)? in
            guard !closed else { return nil }
            closed = true
            writer?.cancel()
            reader?.cancel()
            defer { termination = nil }
            return termination
        }
        queue.continuation.finish()
        connection.socket.cancel(with: .normalClosure, reason: nil)
        connection.session.invalidateAndCancel()
        callback?()
    }
}
