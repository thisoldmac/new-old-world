import CryptoKit
import XCTest
@testable import Host

/// Dedicated, opt-in test. The caller supplies the already installed
/// guest's exact build, a guest-root-relative test folder, and payload.
@MainActor
final class MetalOutboundFlowTests: XCTestCase {
    func testRepeatedStagedRoundTrips() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["NOW_METAL"] != nil && env["NOW_FLOW_FILE"] != nil)
        let port = try XCTUnwrap(env["NOW_METAL_PORT"].flatMap(UInt16.init))
        let address = try XCTUnwrap(env["NOW_METAL_MACHINE"])
        let build = try XCTUnwrap(env["NOW_FLOW_BUILD"])
        let folder = try XCTUnwrap(env["NOW_FLOW_FOLDER"])
        let payload = try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(env["NOW_FLOW_FILE"])))
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        let url = staging.appendingPathComponent("payload")
        try payload.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        var status = stat()
        guard stat(url.path, &status) == 0 else { return XCTFail("staging failed") }
        let source = OutboundFileSource(
            url: url, byteCount: payload.count, crc32: TransferIdentity.crc32(payload),
            sha256: SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined(),
            identity: .init(device: status.st_dev, inode: status.st_ino, size: status.st_size),
            expectedUID: getuid())
        try MetalMachineGuard.preflight(port: port)
        let listener = GuestListener(identity: .init(version: "flow", name: "NOW Transfer QA"), maxGuests: 1)
        defer { listener.stop() }
        let logs = listener.$log.sink { entries in
            guard let line = entries.last?.text,
                  line.contains("send id=") || line.contains("after drain") else { return }
            print("FLOW", line)
        }
        defer { logs.cancel() }
        listener.start(port: port)
        let deadline = Date().addingTimeInterval(240)
        while listener.guests.isEmpty && Date() < deadline {
            try MetalMachineGuard.requireItIsListening(listener.state, port: port)
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        let guest = try XCTUnwrap(listener.guests.first)
        guard [address, "::ffff:" + address].contains(guest.address.text), guest.build == build else {
            return XCTFail("wrong machine or build")
        }
        print("NOWBASE", guest.name, build, port, "socket", guest.address.port ?? 0)
        for i in 1...6 {
            guard listener.activeKey == guest.key else { return XCTFail("session changed") }
            let name = "Flow-" + UUID().uuidString.prefix(12)
            let path = folder + ":" + name
            if i == 1 {
                var interrupted = false
                listener.putStagedFileWithReceipt(name: String(name), into: folder,
                    container: "data", source: source, fileType: "BINA", creator: "NOWo") { _ in
                    interrupted = true
                }
                let until = Date().addingTimeInterval(25)
                while !interrupted && (listener.captureProgress?.received ?? 0) < payload.count / 4
                    && Date() < until {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                guard !interrupted else { return XCTFail("unable to interrupt transfer") }
                listener.cancelFile()
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
            var put: Result<GuestListener.PutReceipt, GuestListener.FileFailure>?
            listener.putStagedFileWithReceipt(name: String(name), into: folder,
                container: "data", source: source, fileType: "BINA", creator: "NOWo") { put = $0 }
            let limit = Date().addingTimeInterval(110)
            while put == nil && Date() < limit {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if put == nil { listener.cancelFile() }
            let receipt = try XCTUnwrap(put).get()
            XCTAssertEqual(receipt.receiverConfirmedBytes, payload.count)
            XCTAssertEqual(receipt.integrity, "guest-crc32-confirmed")
            if i == 1 {
                XCTAssertGreaterThan(receipt.acceptedOffset, 0)
                let rate = Double(payload.count - receipt.acceptedOffset) * 1000 / Double(receipt.elapsedMs)
                XCTAssertEqual(Double(receipt.averageBytesPerSecond), rate, accuracy: rate * 0.01)
            }
            print("FLOW PUT", i, receipt.elapsedMs, receipt.acceptedOffset,
                  receipt.averageBytesPerSecond, receipt.maximumProgressGapMs ?? -1)
            var get: Result<GuestListener.FileDelivery, GuestListener.FileFailure>?
            listener.getFile(path: path, container: "data", stagingDirectory: staging) { get = $0 }
            let end = Date().addingTimeInterval(50)
            while get == nil && Date() < end { try await Task.sleep(nanoseconds: 100_000_000) }
            let delivery = try XCTUnwrap(get).get()
            guard try Data(contentsOf: delivery.staged.url) == payload else {
                return XCTFail("readback differs")
            }
            print("FLOW GET", i, delivery.transferMs)
            guard listener.activeKey == guest.key else { return XCTFail("session changed") }
            var trash: Result<FileResult, GuestListener.FileFailure>?
            listener.trashFile(path: path) { trash = $0 }
            let cleanup = Date().addingTimeInterval(15)
            while trash == nil && Date() < cleanup { try await Task.sleep(nanoseconds: 100_000_000) }
            _ = try XCTUnwrap(trash).get()
        }
    }
}
