import SwiftUI

struct CodexHandoffView: View {
    @ObservedObject var service: ChatWireService
    let listener: GuestListener
    let key: GuestKey
    @State private var id = ""
    @State private var target: CodexTarget?
    @State private var error = false
    @State private var browse = false
    @State private var resumeAll = false
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Codex").font(.headline)
            if let grant = service.handoff {
                if grant.key == key {
                    Text("Shared until disconnect · " + grant.target.cwd)
                    Text("Reopen Chat on the guest and select Codex workspace.")
                    if grant.browse {
                        Text(grant.resumeAll ? "All Codex projects · resume and edit" : "All Codex projects · history only")
                    }
                    Button("Stop Sharing") { service.revoke() }
                } else {
                    Text("Another guest has the shared thread.")
                }
            } else {
                HStack {
                    TextField("Codex thread ID", text: $id)
                        .onChange(of: id) { _ in target = nil; error = false }
                    Button("Check Thread") {
                        let entered = id.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard let uuid = UUID(uuidString: entered) else { error = true; return }
                        checking = true
                        Task {
                            target = try? await service.reader.lookup(uuid.uuidString.lowercased())
                            checking = false
                            error = target == nil
                        }
                    }
                }.disabled(checking)
                if error { Text("Couldn’t open this thread in local Codex.") }
                if let target {
                    Text(target.cwd).textSelection(.enabled)
                    Text("Pause desktop work first. This guest can read history and run edits and tests here until disconnect. LAN traffic is unencrypted. No tool network access or escalations.")
                        .fixedSize(horizontal: false, vertical: true)
                    Toggle("Browse history across all Codex projects", isOn: $browse)
                    if browse {
                        Toggle("Resume those threads and edit in their workspaces", isOn: $resumeAll)
                    }
                    Button("Share This Thread") {
                        guard listener.isConnected(key) else { return }
                        service.share(target, with: key, browse: browse, resumeAll: resumeAll)
                        id = ""
                        self.target = nil
                    }
                }
            }
        }
    }
}
