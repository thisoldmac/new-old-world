import Foundation

/// Only a host action opens a socket. The readiness probe and each turn
/// use independent streams, so starting a turn never calls the Keychain.
final class CodexRelaySession: @unchecked Sendable {
    private let connection: any CodexRelayChannel
    private let lock = NSLock()
    private var routes: [String: CodexRelayTransport] = [:]
    private var closed = false
    private var tasks: [Task<Void, Never>] = []
    private let ended: @Sendable () -> Void
    private let outgoing = AsyncStream<[String]>.makeStream(bufferingPolicy: .bufferingOldest(32))

    var host: String { connection.host }
    var name: String { connection.name }
    var connected: Bool { lock.withLock { !closed } }

    init(_ connection: any CodexRelayChannel, ended: @escaping @Sendable () -> Void = {}) {
        self.connection = connection
        self.ended = ended
        let stream = outgoing.stream
        lock.withLock {
            tasks = [
                Task { [weak self] in
                    do {
                        for await batch in stream {
                            for frame in batch {
                                try Task.checkCancellation()
                                try await connection.sendFrame(frame)
                            }
                        }
                    } catch { self?.close() }
                },
                Task { [weak self] in
                    do {
                        while !Task.isCancelled {
                            let data = try await connection.readFrame()
                            try self?.dispatch(data)
                        }
                    } catch { self?.close() }
                },
                Task { [weak self] in
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(30))
                            try await connection.ping()
                        }
                    } catch { self?.close() }
                }
            ]
        }
    }

    deinit { close() }

    func transport() -> CodexRelayTransport {
        CodexRelayTransport(session: self, client: connection.client, host: host)
    }

    fileprivate func attach(_ transport: CodexRelayTransport) throws {
        try lock.withLock {
            guard !closed else { throw CodexController.Fault.relay }
            routes[transport.stream] = transport
        }
    }

    fileprivate func detach(_ stream: String) {
        _ = lock.withLock { routes.removeValue(forKey: stream) }
    }

    fileprivate func submit(_ batch: [String]) throws {
        guard case .enqueued = outgoing.continuation.yield(batch) else {
            throw CodexController.Fault.relay
        }
    }

    func dispatch(_ data: Data) throws {
        let frame = try CodexJSON.object(data)
        guard let id = frame["stream_id"] as? String,
              let route = lock.withLock({ routes[id] }) else { return }
        try route.accept(data)
    }

    func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        let active = routes.values
        routes.removeAll()
        let pending = tasks
        tasks.removeAll()
        lock.unlock()
        outgoing.continuation.finish()
        pending.forEach { $0.cancel() }
        connection.close()
        active.forEach { $0.stop() }
        ended()
    }
}

final class CodexRelayTransport: CodexAppServerTransport, @unchecked Sendable {
    fileprivate let stream = UUID().uuidString.lowercased()
    private weak var session: CodexRelaySession?
    private let lock = NSLock()
    private var codec: CodexRelayFrames
    private var receive: (@Sendable (String) -> Void)?
    private var terminated: (@Sendable () -> Void)?
    private var stopped = false

    fileprivate init(session: CodexRelaySession, client: String, host: String) {
        self.session = session
        codec = CodexRelayFrames(client: client, host: host, stream: stream)
    }

    func start(receive: @escaping @Sendable (String) -> Void,
               terminated: @escaping @Sendable () -> Void) throws {
        try lock.withLock {
            guard !stopped, self.receive == nil, let session else { throw CodexController.Fault.relay }
            try session.attach(self)
            self.receive = receive
            self.terminated = terminated
        }
    }

    fileprivate func accept(_ data: Data) throws {
        try lock.withLock {
            if !stopped, let message = try codec.receive(data) { receive?(message) }
        }
    }

    func send(_ data: Data) throws {
        try lock.withLock {
            guard !stopped, receive != nil, let session else { throw CodexController.Fault.relay }
            try session.submit(codec.send(data))
        }
    }

    func stop() {
        let callback = lock.withLock { () -> (@Sendable () -> Void)? in
            guard !stopped else { return nil }
            stopped = true
            session?.detach(stream)
            if receive != nil { try? session?.submit([codec.close()]) }
            receive = nil
            defer { terminated = nil }
            return terminated
        }
        callback?()
    }
}
