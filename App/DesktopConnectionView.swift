import AfarCore
import SwiftUI

struct DesktopConnectionView: View {
    @Bindable var model: DesktopConnectionModel
    @FocusState private var editingPassword: Bool

    var body: some View {
        ZStack {
            if let desktop = model.desktop {
                SessionView(session: desktop, isRendering: model.hasFrame)
                    .opacity(model.hasFrame ? 1 : 0)
                    .allowsHitTesting(model.hasFrame && model.status != AFAR_CHECKING)
                    .disabled(!model.hasFrame || model.status == AFAR_CHECKING)
                    .accessibilityHidden(!model.hasFrame || model.status == AFAR_CHECKING)
            }
            if model.lostConnection {
                VStack(spacing: 16) {
                    Text("Connection lost").font(.title.bold())
                    Text("\(model.endpoint.host) stopped responding.")
                        .multilineTextAlignment(.center)
                    Button("Reconnect") {
                        model.start()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Done") { model.finish(nil) }
                }
                .padding()
            } else if model.hasFrame {
                if model.status == AFAR_CHECKING {
                    VStack(spacing: 16) {
                        ProgressView("Waiting for the computer…")
                        Button("Disconnect") { model.finish(nil) }
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            } else if model.status == AFAR_CONFIRM_PEER, let loginMethod = model.loginMethod {
                if let saved = model.saved, let pinned = saved.hostKey, pinned != model.fingerprint {
                    IdentityWarning(computer: saved, pinned: pinned, fingerprint: model.fingerprint,
                                    cancel: { model.finish(nil) }, replaceKey: model.replaceKey)
                } else {
                    signInView(method: loginMethod)
                }
            } else {
                VStack(spacing: 20) {
                    ProgressView(progressLabel)
                    Button("Cancel") { model.finish(nil) }
                }
            }
        }
    }

    private var progressLabel: String {
        switch model.status {
        case AFAR_AUTHENTICATING: "Signing in…"
        case AFAR_WAITING_FRAME, AFAR_LIVE: "Opening desktop…"
        default: "Connecting to \(model.endpoint.host)…"
        }
    }

    private func signInView(method: DesktopLoginMethod) -> some View {
        NavigationStack {
            Form {
                Section {
                    if let saved = model.saved, !saved.name.isEmpty { Text(saved.title).font(.headline) }
                    Text(model.endpoint.address).textSelection(.enabled)
                    if model.peerAddress != model.endpoint.address {
                        Text(model.peerAddress).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let fingerprint = model.fingerprint {
                        HostKeyView(title: "Host key", key: fingerprint)
                    }
                } header: {
                    Text("Computer")
                } footer: {
                    Text(model.fingerprint == nil
                         ? "Check the address and use a network you trust. Screen sharing traffic is unencrypted."
                         : (model.saved?.hostKey == nil ? "Verify this key with the owner before trusting this Mac. Its physical display may turn off." :
                                "The host key matches the Mac you trusted. Its physical display may turn off."))
                }
                Section {
                    if method == .appleAccount {
                        TextField("Username", text: Binding(get: { model.username }, set: { value in
                            let previous = model.account
                            model.username = value
                            if model.account != previous { model.selectAccount(method) }
                        }))
                        .textContentType(.username)
                    }
                    SecureField("Password", text: $model.password)
                        .textContentType(.password)
                        .focused($editingPassword)
                        .submitLabel(model.needsFirstTrust ? .done : .go)
                        .onSubmit {
                            if model.needsFirstTrust { editingPassword = false }
                            else { model.confirm(method) }
                        }
                    Toggle("Save password", isOn: Binding(get: { model.savesPassword }, set: model.setPasswordPreference))
                } footer: {
                    if model.saved?.importedLastAddress == true {
                        Text("Afar cleared passwords saved automatically by the previous version. Enter yours again and choose whether to save it.")
                    }
                    if method == .vncPassword {
                        Text(model.password.utf8.count > 8 ? "This computer accepts passwords up to 8 bytes long." :
                                "Use the computer’s screen sharing password.")
                    }
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Sign in")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.needsFirstTrust ? "Trust and Sign In" : "Sign In") { model.confirm(method) }
                        .accessibilityIdentifier("Sign In")
                        .disabled(!method.accepts(username: model.account, password: model.password))
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.finish(nil) }
                }
            }
        }
    }
}
