import SwiftUI

struct CodexHandoffView: View {
    @ObservedObject var service: ChatWireService
    let listener: GuestListener
    let key: GuestKey
    let name: String
    @State private var presented = false
    @State private var showCode = false
    @State private var code = ""
    @State private var settingUp = false
    @FocusState private var codeFocused: Bool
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

    private var approved: Bool { service.approvedMachine == key.storageID }
    private var pairing: Bool { service.needsPairing || showCode }

    private var action: String {
        if !approved { return "Connect to Codex…" }
        if service.desktopSession != nil { return "Codex Desktop…" }
        if !service.enrolled { return "Set Up Desktop…" }
        if service.needsPairing { return "Pair Desktop…" }
        if service.liveDesktop != nil { return "Reconnect Desktop…" }
        return "Codex Desktop…"
    }

    var body: some View {
        if key.temporary {
            Text("Check NOW Machine ID in the guest’s Preferences folder.")
        } else if approved {
            Button(action) { presented = true }
                .sheet(isPresented: $presented, onDismiss: {
                    code = ""
                    showCode = false
                    settingUp = false
                }) {
                    desktopSheet.task { await service.inspectPairing(for: key) }
                }
        } else if service.handoff != nil {
            Text("Codex in use on another Mac")
        } else if service.pendingAccess != nil {
            Text("Waiting for host approval")
        } else {
            Button(action) {
                if listener.isConnected(key) { service.requestLibrary(key, name: name) }
            }
        }
    }

    private var desktopSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Codex Desktop").font(.title2.bold())
            Text("\(name) (\(key.machine.slug)) can access all Codex projects and threads.")
                .foregroundStyle(.secondary)
            Divider()
            if service.checkingDesktop {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(service.desktopStatus ?? "Connecting to Desktop…")
                    if settingUp {
                        Button("Cancel Setup") { service.cancelSetup() }
                    }
                }
            } else if let session = service.desktopSession {
                Text("Connected to " + session.name).font(.headline)
                if service.liveDesktop == nil {
                    Text("Let \(name) steer, stop and answer requests for turns it starts. Desktop keeps its model and permissions.")
                    Button("Enable Live Control") { service.setLiveDesktop(true, for: key) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Text("Live control is on for new Desktop turns.")
                }
            } else {
                if let status = service.desktopStatus { Text(status) }
                if !service.enrolled {
                    Text("Sign in to Codex").font(.headline)
                    Text("Use your Codex account in the browser. NOW will create a controller key on this Mac. Then pair with Desktop.")
                    Button("Sign In…") {
                        settingUp = true
                        service.setupDesktop(for: key)
                    }.buttonStyle(.borderedProminent)
                } else if pairing {
                    Text("Pair with Desktop").font(.headline)
                    Text("Get an eight-character pairing code from Codex Desktop on the computer you want to control.")
                    HStack {
                        SecureField("Pairing code", text: $code)
                            .focused($codeFocused)
                            .onAppear { codeFocused = true }
                            .onSubmit { pair() }
                        Button("Pair") { pair() }
                            .buttonStyle(.borderedProminent)
                            .disabled((try? ControllerAPI.pairingCode(code)) == nil)
                        if !service.needsPairing {
                            Button("Back") { showCode = false; code = "" }
                        }
                    }
                } else {
                    Text(service.liveDesktop == nil
                         ? "Messages will queue until you enable live control."
                         : "Reconnect before starting a Desktop turn.")
                    Text("macOS may ask to use the NOW controller key.").foregroundStyle(.secondary)
                    HStack {
                        Button(service.liveDesktop == nil ? "Check Desktop" : "Reconnect Desktop") {
                            settingUp = false
                            Task { await service.checkDesktop(for: key) }
                        }.buttonStyle(.borderedProminent)
                        if service.liveDesktop == nil {
                            Button("Enter Pairing Code…") { showCode = true }
                        }
                    }
                }
            }
            if service.liveDesktop != nil {
                Button("Use Queue for New Turns") { service.setLiveDesktop(false, for: key) }
                    .disabled(service.checkingDesktop)
            }
            Divider()
            HStack {
                Button("Revoke Codex Access", role: .destructive) {
                    service.revoke()
                    presented = false
                }
                Spacer()
                Button("Done") { presented = false }.keyboardShortcut(.cancelAction)
                    .disabled(service.checkingDesktop)
            }
        }
        .padding(24)
        .frame(width: 460, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(service.checkingDesktop)
    }

    private func pair() {
        guard (try? ControllerAPI.pairingCode(code)) != nil, !service.checkingDesktop else { return }
        settingUp = true
        service.setupDesktop(for: key, code: code)
        code = ""
        showCode = false
    }
}
