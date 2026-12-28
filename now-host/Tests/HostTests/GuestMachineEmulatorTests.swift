import XCTest
@testable import Host

@MainActor
final class GuestMachineEmulatorTests: XCTestCase {
    func testIdentitySurvivesRedial() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let ports = env["NOW_UUID_QEMU_PORTS"], let build = env["NOW_UUID_PPC_BUILD"] else {
            throw XCTSkip("Requires isolated PowerPC and 68K emulator listeners")
        }
        let numbers = ports.split(separator: ",").compactMap { UInt16($0) }
        guard numbers.count == 2, numbers[0] != numbers[1], !numbers.contains(0) else {
            return XCTFail("Supply separate PPC and 68K ports")
        }
        let book = GuestRegistry()
        var ids = Set<UUID>()
        for port in numbers {
            let listener = GuestListener(identity: .init(version: "test", name: "Identity QA"),
                                         timing: .init(idleTimeout: 60), registry: book)
            defer { listener.stop() }
            listener.start(port: port)
            func next(_ previous: GuestKey? = nil) async throws -> ConnectedGuest {
                for _ in 0..<400 {
                    if let guest = listener.guests.first, guest.key != previous { return guest }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                throw NSError(domain: "No guest on \(port)", code: 1)
            }
            let first = try await next()
            if port == numbers.first {
                XCTAssertEqual(first.build, build)
            } else {
                XCTAssertEqual(first.name, "now-68k")
                XCTAssertEqual(first.version, "0.22")
            }
            let uuid = try XCTUnwrap(first.key.machineUUID)
            XCTAssertTrue(ids.insert(uuid).inserted)
            XCTAssertTrue(listener.disconnect(first.key))
            let second = try await next(first.key)
            XCTAssertEqual(second.key.machineUUID, uuid)
            XCTAssertEqual(second.id, first.id)
            XCTAssertFalse(listener.disconnect(first.key))
            XCTAssertEqual(book.known.count, ids.count)
            print("Verified \(first.name) on \(port) with a new session and the same machine UUID")
        }
    }
}
