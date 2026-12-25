import SwiftUI

struct CodexHandoffView: View {
    @ObservedObject var service: ChatWireService
    let listener: GuestListener
    let key: GuestKey

    @MainActor
    static func request(_ key: GuestKey, name: String, complete: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Allow \(name) (\(key.machine.slug)) to use Codex?"
        alert.informativeText = "The guest can read and resume threads across all projects. Ask starts with workspace edits and tests. The guest can choose Auto review or Bypass for full host and network access. Approval persists by machine ID until revoked in Connections. Traffic is unencrypted."
        alert.addButton(withTitle: "Deny")
        alert.addButton(withTitle: "Allow and Remember")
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
                Toggle("Always use Desktop model and permissions for Desktop-owned threads", isOn: Binding(
                    get: { service.automaticDesktop },
                    set: { service.setAutomaticDesktop($0, for: key) }
                ))
                Button("Revoke Codex Access") { service.revoke() }
            } else if service.approvedMachine != nil {
                Text("Another Mac has access to Codex.")
            } else if service.pendingAccess != nil {
                Text("Waiting for host approval")
            } else {
                Button("Allow Codex Access…") {
                    Self.request(key, name: "this Mac") { allowed in
                        if allowed && listener.isConnected(key) { service.allowLibrary(key) }
                    }
                }
            }
        }
    }
}
