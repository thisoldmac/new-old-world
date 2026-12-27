import Foundation

/// A relay stream has its own sequence space. Never replay a command when
/// the connection fails after a send.
struct CodexRelayFrames {
    static let frameLimit = 150 * 1024
    private static let segmentBytes = 96 * 1024
    private static let segmentLimit = 1024
    private let client: String
    private let host: String
    private let stream: String
    private var outgoing = 1
    private var received: Int?
    private var partial: [Int: Assembly] = [:]
    private var buffered = 0

    private struct Assembly {
        let count: Int
        let size: Int
        var parts: [Int: Data] = [:]
        var length = 0
    }

    init(client: String, host: String, stream: String = UUID().uuidString.lowercased()) {
        self.client = client
        self.host = host
        self.stream = stream
    }

    mutating func send(_ message: Data) throws -> [String] {
        guard message.count <= CodexRPC.maxRecordBytes else { throw Fault.frame }
        let object = try CodexJSON.object(message)
        var frame: [String: Any] = [
            "type": "client_message", "client_id": client, "env_id": host,
            "stream_id": stream, "seq_id": outgoing, "message": object,
        ]
        let data = try CodexJSON.data(frame)
        outgoing += 1
        if data.count <= Self.frameLimit { return [String(decoding: data, as: UTF8.self)] }
        frame["type"] = "client_message_chunk"
        frame["message"] = nil
        frame["message_size_bytes"] = message.count
        let count = (message.count + Self.segmentBytes - 1) / Self.segmentBytes
        frame["segment_count"] = count
        return try (0..<count).map { index in
            let start = index * Self.segmentBytes
            frame["segment_id"] = index
            frame["message_chunk_base64"] = message.subdata(in: start..<min(start + Self.segmentBytes, message.count))
                .base64EncodedString()
            let encoded = try CodexJSON.data(frame)
            guard encoded.count <= Self.frameLimit else { throw Fault.frame }
            return String(decoding: encoded, as: UTF8.self)
        }
    }

    func close() throws -> String {
        String(decoding: try CodexJSON.data([
            "type": "client_closed", "client_id": client, "env_id": host,
            "stream_id": stream, "seq_id": outgoing,
        ]), as: UTF8.self)
    }

    mutating func receive(_ bytes: Data) throws -> String? {
        guard bytes.count <= Self.frameLimit else { throw Fault.frame }
        let frame = try CodexJSON.object(bytes)
        let type = frame["type"] as? String
        guard type == "server_message" || type == "server_message_chunk" else { return nil }
        guard frame["client_id"] as? String == client, frame["env_id"] as? String == host else { throw Fault.route }
        guard let id = frame["stream_id"] as? String else { throw Fault.route }
        guard id == stream else { return nil }
        guard let seq = frame["seq_id"] as? Int, seq > 0, seq < Int.max else { throw Fault.sequence }
        if let received, seq <= received { return nil }
        let message: Data
        if type == "server_message_chunk" {
            guard let data = try assemble(frame, seq: seq) else { return nil }
            message = data
        } else {
            guard partial[seq] == nil, let payload = frame["message"] as? [String: Any] else { throw Fault.frame }
            message = try CodexJSON.data(payload)
        }
        if let received, seq != received + 1 { throw Fault.sequence }
        received = seq
        return String(decoding: message, as: UTF8.self)
    }

    private mutating func assemble(_ frame: [String: Any], seq: Int) throws -> Data? {
        guard let count = frame["segment_count"] as? Int, (2...Self.segmentLimit).contains(count),
              let index = frame["segment_id"] as? Int, (0..<count).contains(index),
              let size = frame["message_size_bytes"] as? Int, (1...CodexRPC.maxRecordBytes).contains(size),
              let value = frame["message_chunk_base64"] as? String,
              let data = Data(base64Encoded: value), !data.isEmpty,
              partial[seq] != nil || partial.count < 8
        else { throw Fault.frame }
        var assembly = partial.removeValue(forKey: seq) ?? Assembly(count: count, size: size)
        guard assembly.count == count, assembly.size == size else { throw Fault.frame }
        if let existing = assembly.parts[index] {
            guard existing == data else { throw Fault.frame }
        } else {
            guard data.count <= size - assembly.length,
                  data.count <= CodexRPC.maxRecordBytes - buffered else { throw Fault.frame }
            buffered += data.count
            assembly.length += data.count
            assembly.parts[index] = data
        }
        guard assembly.parts.count == count else {
            partial[seq] = assembly
            return nil
        }
        guard assembly.length == size else { throw Fault.frame }
        buffered -= size
        var complete = Data(capacity: size)
        for index in 0..<count {
            guard let part = assembly.parts[index] else { throw Fault.frame }
            complete.append(part)
        }
        _ = try CodexJSON.object(complete)
        return complete
    }

    enum Fault: Error { case frame, route, sequence }
}
