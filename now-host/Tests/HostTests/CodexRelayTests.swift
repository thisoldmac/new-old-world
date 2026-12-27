import Foundation
import XCTest
@testable import Host

@MainActor
final class CodexRelayTests: XCTestCase {
    func testPairedDesktopReadOnly() async throws {
        guard ProcessInfo.processInfo.environment["NOW_TEST_PAIRED_READ"] == "1" else {
            throw XCTSkip("Requires a paired Desktop")
        }
        let reader = CodexAppServerClient(projectsEnabled: true)
        defer { Task { await reader.stopServer() } }
        do {
            let connection = try await CodexRelayConnection.connect(reader: reader, expected: nil)
            let client = CodexAppServerClient(transport: CodexRelayTransport(connection), projectsEnabled: true)
            defer { Task { await client.stopServer() } }
            let reply = try await client.request(method: "thread/loaded/list", params: ["limit": 1])
            XCTAssertNotNil(try CodexJSON.object(reply)["data"] as? [String])
        } catch let fault as CodexController.Fault {
            XCTFail(fault.rawValue)
        } catch { XCTFail("Paired read failed: \(type(of: error))") }
    }
}
