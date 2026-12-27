import SwiftUI

struct CodexHandoffView: View {
    @ObservedObject var service: ChatWireService
    let listener: GuestListener
    let key: GuestKey
    @State private var checking = false
    @State private var status: String?
    @State private var verified: String?

    private func checkDesktop() {
        checking = true
        verified = nil
        status = nil
        let expected = service.liveDesktop
        Task { @MainActor in
            defer { checking = false }
            do {
                let connection = try await CodexRelayConnection.connect(reader: service.reader, expected: expected)
                let client = CodexAppServerClient(transport: CodexRelayTransport(connection), projectsEnabled: true)
                defer { Task { await client.stopServer() } }
                try await client.checkDesktop()
                guard service.approvedMachine == key.machine.slug, service.liveDesktop == expected else { return }
                status = "Connected to " + connection.name
                verified = connection.host
            } catch {
                status = ((error as? CodexController.Fault) ?? .relay).rawValue
            }
        }
    }

    @MainActor
    static func request(_ key: GuestKey, name: String, replacing previous: String?, complete: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Allow \(name) (\(key.machine.slug)) to use Codex?"
        alert.informativeText = "The guest can read and resume threads across all projects. Open Desktop threads use Desktop’s model and permissions automatically. Ask starts with workspace edits and tests. The guest can choose Auto review or Bypass for full host and network access. Approval persists by machine ID until revoked in Connections. Traffic is unencrypted."
        if let previous {
            alert.informativeText = "This replaces access for " + previous
                + ". " + alert.informativeText
        }
        alert.addButton(withTitle: "Deny")
        alert.addButton(withTitle: previous == nil ? "Allow and Remember" : "Replace and Remember")
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        else { complete(false); return }
        NSApp.requestUserAttention(.informationalRequest)
        alert.beginSheetModal(for: window) { complete($0 == .alertSecondButtonReturn) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Codex library").font(.headline)
            if service.approvedMachine == key.machine.slug {
                Text("Remembered for this Mac · All projects and threads")
                Text("Desktop keeps its model and permissions.")
                if service.liveDesktop == nil {
                    Text("Desktop messages are queued. Enable live control to steer, stop, answer questions and review requests from this Mac.")
                } else {
                    Text("Live control is on for new Desktop turns.")
                }
                if let status { Text(status).foregroundStyle(.secondary) }
                HStack {
                    Button(checking ? "Checking…" : "Check Desktop") { checkDesktop() }.disabled(checking)
                    if service.liveDesktop != nil {
                        Button("Use Queue for New Turns") {
                            service.setLiveDesktop(nil, for: key)
                            verified = nil
                            status = nil
                        }
                    } else if let verified {
                        Button("Enable Live Control") { service.setLiveDesktop(verified, for: key) }
                    }
                }
                Button("Revoke Codex Access") { service.revoke() }
            } else if service.handoff != nil {
                Text("Another Mac has access to Codex.")
            } else if service.pendingAccess != nil {
                Text("Waiting for host approval")
            } else {
                Button("Connect to Codex…") {
                    if listener.isConnected(key) { service.requestLibrary(key, name: "this Mac") }
                }
            }
        }
    }
}
