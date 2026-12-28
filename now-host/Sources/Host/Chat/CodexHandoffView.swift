import SwiftUI

struct CodexHandoffView: View {
    @ObservedObject var service: ChatWireService
    let listener: GuestListener
    let key: GuestKey
    @State private var showCode = false
    @State private var code = ""
    @State private var settingUp = false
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
                Text("Remembered for \(key.machine.slug) · All projects and threads")
                Text("Desktop keeps its model and permissions.")
                if let session = service.desktopSession {
                    Text("Connected to " + session.name)
                    if service.liveDesktop == nil {
                        Text("Let \(key.machine.slug) steer, stop and answer requests for turns it starts.")
                        Button("Enable Live Control") { service.setLiveDesktop(true, for: key) }
                    } else {
                        Text("Live control is on for new Desktop turns.")
                    }
                } else {
                    if let status = service.desktopStatus { Text(status) }
                    Text(service.liveDesktop == nil
                         ? "Desktop messages will queue until you enable live control."
                         : "Reconnect on the host before starting a Desktop turn.")
                    if settingUp && service.checkingDesktop {
                        Button("Cancel Setup") { service.cancelSetup() }
                    } else if !service.enrolled {
                        Text("Sign in with your Codex account in the browser. NOW will create a controller key on this Mac.")
                        Button("Set Up Desktop…") {
                            settingUp = true
                            service.setupDesktop(for: key)
                        }
                    } else if showCode || service.needsPairing {
                        Text("Enter the pairing code from Codex Desktop.")
                        HStack {
                            SecureField("Pairing code", text: $code).frame(maxWidth: 150)
                            Button("Pair") {
                                settingUp = true
                                service.setupDesktop(for: key, code: code)
                                code = ""
                                showCode = false
                            }.disabled((try? ControllerAPI.pairingCode(code)) == nil)
                            if !service.needsPairing {
                                Button("Cancel") { showCode = false; code = "" }
                            }
                        }
                    } else {
                        Text("macOS may ask to use the NOW controller key while connecting.").foregroundStyle(.secondary)
                        HStack {
                            Button(service.checkingDesktop ? "Connecting…" :
                                   service.liveDesktop == nil ? "Check Desktop" : "Reconnect Desktop") {
                                settingUp = false
                                Task { await service.checkDesktop(for: key) }
                            }
                            if service.liveDesktop == nil {
                                Button("Enter Pairing Code…") { showCode = true }
                            }
                        }.disabled(service.checkingDesktop)
                    }
                }
                if service.liveDesktop != nil {
                    Button("Use Queue for New Turns") { service.setLiveDesktop(false, for: key) }
                        .disabled(service.checkingDesktop)
                }
                Button("Revoke Codex Access") { code = ""; showCode = false; service.revoke() }
            } else if service.handoff != nil {
                Text("Another Mac has access to Codex.")
            } else if service.pendingAccess != nil {
                Text("Waiting for host approval")
            } else {
                Button("Connect to Codex…") {
                    if listener.isConnected(key) { service.requestLibrary(key, name: "this Mac") }
                }
            }
        }.onChange(of: key) { _ in code = ""; showCode = false }
    }
}
