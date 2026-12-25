import CryptoKit
import Foundation
import XCTest
@testable import Host

/// Whether the Connections page tells the truth about an installed update.
///
/// Manual and automatic installs both need a new session reporting the
/// offered build. Neither the command ACK nor update.result proves it.
final class ConnectionsModelUpdateTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "now-connections-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private static let oldBuild = String(repeating: "a", count: 64)
    private static let newBuild = String(repeating: "b", count: 64)

    private func applicationProvider() throws -> UpdateProvider {
        let bytes = Data("application".utf8)
        let url = root.appendingPathComponent("New Old World.bin")
        try bytes.write(to: url)
        let manifest: [String: Any] = [
            "schema": 1, "component": "application", "version": "0.2.0",
            "build": Self.newBuild, "sha256": Self.sha256(bytes),
            "bytes": bytes.count, "channel": "development", "signed": false,
            "compatibility": [
                "continuityWire": ContinuityContract.version,
                "continuityTable": ContinuityContract.residentTableVersion,
                "resident": ContinuityContract.residentVersion,
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: url.appendingPathExtension("now-update.json"))
        let asset = OnboardingAsset(kind: .application, fileURL: url,
                                    byteCount: Int64(bytes.count))
        return UpdateProvider(snapshot: .init(
            application: asset, codeKitten: nil, extensionComponent: nil,
            dependencies: []))
    }

    private static func sha256(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    private func waitUntil(_ what: String, timeout: TimeInterval = 5,
                           _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Sets up a listener with a newer application build published, a
    /// FakeGuest connected reporting the old one, and the model driving it —
    /// the shared prefix every test below needs before it can install.
    @MainActor
    private func connectedRig(relaunch: Bool = false, grace: TimeInterval = 30) async throws
        -> (listener: GuestListener, guest: FakeGuest, model: ConnectionsModel) {
        let provider = try applicationProvider()
        let listener = GuestListener(
            identity: .init(version: "test", name: "Test Host"),
            timing: .init(idleTimeout: 60, relaunchGrace: grace), updateProvider: provider)
        listener.start(port: 0)
        try await waitUntil("listening") {
            if case .listening = listener.state { return true }
            return false
        }
        let guest = FakeGuest(port: try XCTUnwrap(listener.boundPort))
        guest.start()
        try guest.send(.hello(.init(
            contract: Contract.revision, side: "guest", version: "0.1.0",
            build: Self.oldBuild, updateRelaunch: relaunch ? true : nil, name: "PowerBook 1400c", os: "9.1",
            chunk: 8192)))
        try await waitUntil("guest connected") { listener.activeKey != nil }

        let model = ConnectionsModel(listener: listener,
                                     resolve: { _ in nil })
        model.refresh()
        return (listener, guest, model)
    }

    @MainActor
    func testAgentRequiresFullAccessAndExactSuccessor() async throws {
        let (listener, guest, model) = try await connectedRig(relaunch: true)
        defer { listener.stop() }
        let row = try XCTUnwrap(model.snapshot.driving)
        try guest.send(.agentAccess(.init(agent: .readOnly)))
        try await waitUntil("read only") { listener.health?.guestAgentAccess == .readOnly }
        guest.onMessage = { message in
            if case .commandRequest = message { XCTFail("read-only install was sent") }
        }
        guard case .refused(let denial) = await model.installAndRelaunchForAgent() else {
            return XCTFail("read-only guest allowed an installation")
        }
        XCTAssertEqual(denial.code, "full-access-required")
        try guest.send(.agentAccess(.init(agent: .fullAccess)))
        try await waitUntil("full access") { listener.health?.guestAgentAccess == .fullAccess }
        guest.onMessage = { message in
            guard case .commandRequest(let command) = message else { return }
            XCTAssertEqual(command.args?["component"], .text("application"))
            XCTAssertEqual(command.args?["relaunch"], .flag(true))
            XCTAssertEqual(command.args?["hostApproved"], .flag(true))
            try? guest.send(.commandResult(.init(id: command.id, ok: true)))
            try? guest.send(.updateResult(.init(id: 1, component: "application",
                ok: true, action: "relaunch", code: nil, reason: nil)))
        }
        let install = Task { await model.installAndRelaunchForAgent() }
        defer { install.cancel() }
        try await waitUntil("waiting for reconnect") {
            model.isAwaitingRelaunch(for: row, component: .application)
                && !model.updateIsPending(for: row, component: .application)
        }
        guard case .refused(let busy) = await model.installAndRelaunchForAgent() else {
            return XCTFail("duplicate update was accepted")
        }
        XCTAssertEqual(busy.code, "update-pending")
        guest.connection.cancel()
        try await waitUntil("old session gone") { listener.activeKey == nil }
        for build in [String(Self.newBuild.prefix(12)) + String(repeating: "c", count: 52),
                      Self.newBuild] {
            let next = FakeGuest(port: try XCTUnwrap(listener.boundPort))
            next.start()
            try next.send(.hello(.init(contract: Contract.revision, side: "guest",
                version: "0.2.0", build: build, name: "PowerBook 1400c",
                os: "9.1", chunk: 8192)))
            try await waitUntil("connected") { listener.activeKey != nil }
            if build == Self.newBuild {
                guard case .completed(let receipt) = await install.value else {
                    return XCTFail("missing reconnect receipt")
                }
                XCTAssertEqual(receipt.build, Self.newBuild)
                XCTAssertEqual(receipt.sessionID, listener.activeKey?.text)
            } else {
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            next.connection.cancel()
            try await waitUntil("disconnected") { listener.activeKey == nil }
        }
    }

    @MainActor
    func testOldGuestRefusesAutomaticInstallBeforeSending() async throws {
        let (listener, guest, model) = try await connectedRig()
        defer { guest.connection.cancel(); listener.stop() }
        let row = try XCTUnwrap(model.snapshot.driving)
        XCTAssertFalse(model.supportsUpdateRelaunch(for: row))
        model.installUpdate(for: row, component: .application, relaunch: true)
        XCTAssertFalse(model.updateIsPending(for: row, component: .application))
        XCTAssertFalse(model.isAwaitingRelaunch(for: row, component: .application))
    }

    @MainActor
    func testRelaunchFocusExpiresOrYieldsToExplicitSelection() async throws {
        for manual in [false, true] {
            let (listener, guest, _) = try await connectedRig(grace: manual ? 30 : 0.5)
            defer { listener.stop() }
            let original = try XCTUnwrap(listener.activeKey)
            let port = try XCTUnwrap(listener.boundPort)
            listener.expectRelaunch(of: original)
            guest.connection.cancel()
            try await waitUntil("original disconnected") { listener.guests.isEmpty }
            let other = FakeGuest(port: port)
            defer { other.connection.cancel() }
            other.start()
            try other.send(.hello(.init(contract: Contract.revision, side: "guest",
                version: "0.2.0", name: "Another Mac", os: "9.1", chunk: 8192)))
            try await waitUntil("other guest arrived") { listener.guests.count == 1 }
            let otherKey = try XCTUnwrap(listener.guests.first?.key)
            XCTAssertNil(listener.activeKey, "a new arrival must also respect the grace period")
            if manual {
                XCTAssertTrue(listener.selectGuest(otherKey))
            } else {
                try await waitUntil("focus recovered after grace period", timeout: 2) {
                    listener.activeKey == otherKey
                }
            }
            let next = FakeGuest(port: port)
            defer { next.connection.cancel() }
            next.start()
            try next.send(.hello(.init(contract: Contract.revision, side: "guest",
                version: "0.2.0", build: Self.newBuild, name: "PowerBook 1400c",
                os: "9.1", chunk: 8192)))
            try await waitUntil("late reconnect") { listener.guests.count == 2 }
            XCTAssertEqual(listener.activeKey, otherKey)
            other.connection.cancel()
            try await waitUntil("ordinary promotion after switch") {
                listener.activeKey?.machine == original.machine
            }
        }
    }

    @MainActor
    func testAutomaticRelaunchDoesNotRedirectCommandsToAnotherMac() async throws {
        let (listener, guest, model) = try await connectedRig(relaunch: true)
        defer { listener.stop() }
        let row = try XCTUnwrap(model.snapshot.driving)
        let original = try XCTUnwrap(row.key)
        let port = try XCTUnwrap(listener.boundPort)
        func dial(_ name: String) throws -> FakeGuest {
            let mac = FakeGuest(port: port)
            mac.start()
            try mac.send(.hello(.init(contract: Contract.revision, side: "guest",
                version: "0.2.0", build: Self.newBuild, name: name, os: "9.1", chunk: 8192)))
            return mac
        }
        let other = try dial("Other Mac")
        defer { other.connection.cancel() }
        try await waitUntil("both connected") { listener.guests.count == 2 }
        let otherKey = try XCTUnwrap(listener.guests.first { $0.key != original }?.key)
        guest.onMessage = { message in
            guard case .commandRequest(let command) = message else { return }
            try? guest.send(.commandResult(.init(id: command.id, ok: true)))
            try? guest.send(.updateResult(.init(id: 1, component: "application",
                ok: true, action: "relaunch", code: nil, reason: nil)))
        }
        model.installUpdate(for: row, component: .application, relaunch: true)
        try await waitUntil("install result") {
            !model.updateIsPending(for: row, component: .application)
        }
        guest.connection.cancel()
        try await waitUntil("only the other guest remains") { listener.guests.count == 1 }
        XCTAssertNil(listener.activeKey, "an unattended relaunch must not redirect commands")
        XCTAssertNil(model.snapshot.driving)
        let next = try dial("PowerBook 1400c")
        defer { next.connection.cancel() }
        try await waitUntil("successor connected") { listener.guests.count == 2 }
        XCTAssertEqual(listener.activeKey?.machine, original.machine)
        XCTAssertNotEqual(listener.activeKey, original)
        XCTAssertFalse(model.isAwaitingRelaunch(for: row, component: .application))
        next.connection.cancel()
        try await waitUntil("ordinary disconnect promotes the other Mac") {
            listener.activeKey == otherKey
        }
    }

    @MainActor
    func testAutomaticUpdateWaitsThroughWrongBuild() async throws {
        let (listener, guest, model) = try await connectedRig(relaunch: true)
        defer { listener.stop() }
        let row = try XCTUnwrap(model.snapshot.driving)
        XCTAssertTrue(model.supportsUpdateRelaunch(for: row))
        guest.onMessage = { message in
            guard case .commandRequest(let command) = message else { return }
            XCTAssertEqual(command.args?["relaunch"], .flag(true))
            XCTAssertEqual(command.args?["hostApproved"], .flag(true))
            try? guest.send(.commandResult(.init(id: command.id, ok: true)))
            try? guest.send(.updateResult(.init(id: 1, component: "application",
                ok: true, action: "relaunch", code: nil, reason: nil)))
        }
        model.installUpdate(for: row, component: .application, relaunch: true)
        try await waitUntil("install result") {
            !model.updateIsPending(for: row, component: .application)
        }
        XCTAssertTrue(model.updateNotice(for: row, component: .application)?
            .contains("Waiting") == true)
        guest.connection.cancel()
        try await waitUntil("old session gone") { listener.activeKey == nil }

        for build in [String(Self.newBuild.prefix(12)) + String(repeating: "c", count: 52),
                      Self.newBuild] {
            let next = FakeGuest(port: try XCTUnwrap(listener.boundPort))
            next.start()
            try next.send(.hello(.init(contract: Contract.revision, side: "guest",
                version: "0.2.0", build: build, name: "PowerBook 1400c",
                os: "9.1", chunk: 8192)))
            try await waitUntil("successor connected") { listener.activeKey != nil }
            model.refresh()
            let current = try XCTUnwrap(model.snapshot.driving)
            XCTAssertEqual(model.isAwaitingRelaunch(for: current, component: .application),
                           build != Self.newBuild)
            next.connection.cancel()
            try await waitUntil("disconnected") { listener.activeKey == nil }
        }
    }

    /// The primary regression: a person clicks Replace, the guest ACKs the
    /// command and reports `relaunch-required`, and nobody ever quits and
    /// relaunches the app. This Mac must keep saying so — not once, but on
    /// every later refresh — because that is exactly the metal round that
    /// went undetected.
    @MainActor
    func testAnUnrelaunchedApplicationKeepsSayingSoAcrossRefreshes()
        async throws {
        let (listener, guest, model) = try await connectedRig()
        defer { guest.connection.cancel(); listener.stop() }

        let acked = Box(false)
        guest.onMessage = { message in
            guard case .commandRequest(let command) = message else { return }
            XCTAssertNil(command.args?["relaunch"])
            try? guest.send(.commandResult(.init(id: command.id, ok: true)))
            acked.value = true
        }
        let row = try XCTUnwrap(model.snapshot.driving)
        model.installUpdate(for: row, component: .application)
        try await waitUntil("install command acked") { acked.value }

        /* The guest answers over the control channel, not the ack above:
           `update.result` with `ok: true, action: "relaunch-required"` and
           the process still running is exactly what the contract promises
           for an application install. */
        try guest.send(.updateResult(.init(
            id: 1, component: "application", ok: true,
            action: "relaunch-required", code: nil, reason: nil)))
        try await waitUntil("update finished") {
            let notice = model.updateNotice(for: row, component: .application)
            return notice != nil && notice != "Downloading and installing…"
        }

        let firstNotice = try XCTUnwrap(
            model.updateNotice(for: row, component: .application))
        XCTAssertTrue(firstNotice.contains("NOT relaunched"),
                      "got: \(firstNotice)")
        XCTAssertTrue(model.isAwaitingRelaunch(for: row,
                                               component: .application))

        /* An UNRELATED refresh — the roster changing for its own reasons —
           must not silently clear or stale-freeze the warning. This is the
           re-derivation the one-shot text never did. */
        model.refresh()
        let secondNotice = try XCTUnwrap(
            model.updateNotice(for: row, component: .application))
        XCTAssertTrue(secondNotice.contains("NOT relaunched"),
                      "a later refresh must keep telling the truth, got: "
                        + secondNotice)
        XCTAssertTrue(model.isAwaitingRelaunch(for: row,
                                               component: .application))
    }

    /// The other half, and the reason `pendingRelaunches` is keyed by
    /// MACHINE and not by session: a real relaunch is a quit and a
    /// re-launch, which on the wire is this connection closing and a NEW
    /// one opening — a new `GuestKey` — and this Mac's only proof is that
    /// new session reporting the installed build. If the tracking were
    /// keyed by the old session, this confirmation could never fire.
    @MainActor
    func testAGenuineRelaunchOnANewSessionIsConfirmedOnTheNewRow()
        async throws {
        let (listener, oldGuest, model) = try await connectedRig()
        defer { listener.stop() }

        let acked = Box(false)
        oldGuest.onMessage = { message in
            guard case .commandRequest(let command) = message else { return }
            try? oldGuest.send(.commandResult(.init(id: command.id, ok: true)))
            acked.value = true
        }
        let oldRow = try XCTUnwrap(model.snapshot.driving)
        model.installUpdate(for: oldRow, component: .application)
        try await waitUntil("install command acked") { acked.value }
        try oldGuest.send(.updateResult(.init(
            id: 1, component: "application", ok: true,
            action: "relaunch-required", code: nil, reason: nil)))
        try await waitUntil("stale notice recorded") {
            model.isAwaitingRelaunch(for: oldRow, component: .application)
        }
        XCTAssertTrue(model.isAwaitingRelaunch(for: oldRow,
                                               component: .application))

        /* Quit: the old TCP conversation ends. */
        oldGuest.connection.cancel()
        try await waitUntil("old session gone") { listener.activeKey == nil }

        /* Launch again: a brand new connection, reporting the NEW build —
           the only fact this Mac can trust as proof. */
        let newGuest = FakeGuest(port: try XCTUnwrap(listener.boundPort))
        defer { newGuest.connection.cancel() }
        newGuest.start()
        try newGuest.send(.hello(.init(
            contract: Contract.revision, side: "guest", version: "0.2.0",
            build: Self.newBuild, name: "PowerBook 1400c", os: "9.1",
            chunk: 8192)))
        try await waitUntil("new session connected") {
            listener.activeKey != nil
        }
        model.refresh()

        try await waitUntil("confirmed on the new row") {
            model.refresh()
            guard let newRow = model.snapshot.driving else { return false }
            return !model.isAwaitingRelaunch(for: newRow,
                                             component: .application)
        }

        let newRow = try XCTUnwrap(model.snapshot.driving)
        XCTAssertNotEqual(newRow.liveSessionID, oldRow.liveSessionID,
                          "the confirmation must be about a real reconnect, "
                            + "not the same session read twice")
        let notice = try XCTUnwrap(
            model.updateNotice(for: newRow, component: .application))
        XCTAssertTrue(notice.contains("Relaunched"), "got: \(notice)")
        XCTAssertFalse(model.isAwaitingRelaunch(for: newRow,
                                                component: .application))
    }

    /// A plain mutable box for a flag `FakeGuest.onMessage` sets from its
    /// own (non-main-actor) callback — the same shape as `Held`/`Asked` in
    /// `ContinuityGuestDragTests`.
    private final class Box: @unchecked Sendable {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }
}
