import AfarCore
import SwiftUI

struct DesktopConnectionView: View {
    @Bindable var model: DesktopConnectionModel
    @FocusState private var editingPassword: Bool

    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var focused
    @AppStorage("backgroundConnection") private var backgroundConnection = BackgroundConnection.keep

    var body: some View {
        ZStack {
            if let desktop = model.desktop {
                SessionView(session: desktop, isRendering: model.hasFrame)
                    .id(ObjectIdentifier(desktop))
                    .opacity(model.hasFrame ? 1 : 0)
                    .allowsHitTesting(model.hasFrame && model.status == AFAR_LIVE)
                    .disabled(!model.hasFrame || model.status != AFAR_LIVE)
                    .accessibilityHidden(!model.hasFrame || model.status != AFAR_LIVE)
            }
            if model.status == AFAR_AWAITING_RETRY {
                VStack(spacing: 16) {
                    if let report = model.recoveryReport { ErrorNotice(report: report) }
                    else { Text(model.recoveryMessage).multilineTextAlignment(.center) }
                    Button("Try Again") { model.retry() }.buttonStyle(.borderedProminent)
                    Button("Cancel") { model.finish(nil) }
                }.padding()
            } else if model.hasFrame {
                if [AFAR_CHECKING, AFAR_RETRYING, AFAR_VIDEO_PAUSED].contains(model.status) {
                    VStack(spacing: 16) {
                        ProgressView(progressLabel)
                        Button("Cancel") { model.finish(nil) }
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
        .onChange(of: phase, initial: true) { observeActivity() }
        .onChange(of: focused) { observeActivity() }
    }

    private func observeActivity() {
        model.observeActivity(active: phase == .active && focused, background: phase == .background,
                              seconds: backgroundConnection.rawValue)
    }

    private var progressLabel: String {
        switch model.status {
        case AFAR_CHECKING: "Waiting for the computer…"
        case AFAR_RETRYING: "Reconnecting…"
        case AFAR_VIDEO_PAUSED: model.recoveryMessage
        case AFAR_AUTHENTICATING: "Signing in…"
        case AFAR_WAITING_FRAME, AFAR_LIVE: "Opening desktop…"
        default: "Connecting to \(model.endpoint.host)…"
        }
    }

    private func signInView(method: DesktopLoginMethod) -> some View {
        NavigationStack {
            Form {
                if let saved = trustedRetryComputer {
                    if heightClass != .compact { trustedComputerSection(saved) }
                } else {
                    computerSection
                }
                Section {
                    if let report = model.signInError {
                        ErrorNotice(report: report, title: "Sign-in failed")
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                    }
                    if method == .appleAccount {
                        LabeledContent("Username") {
                            TextField("Username", text: Binding(get: { model.username }, set: { value in
                                let previous = model.account
                                model.username = value
                                if model.account != previous { model.selectAccount(method) }
                            }), prompt: Text("Account name"))
                            .textContentType(.username)
                            .multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("Username")
                        }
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
                if heightClass == .compact, let saved = trustedRetryComputer {
                    trustedComputerSection(saved)
                }
            }
            .listSectionSpacing(.compact)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(heightClass == .compact ? trustedRetryComputer.map { "Sign in to \($0.title)" } ?? "Sign in" : "Sign in")
            .navigationBarTitleDisplayMode(.inline)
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

    private var trustedRetryComputer: SavedComputer? {
        guard model.signInError != nil, let saved = model.saved,
              let key = saved.hostKey, key == model.fingerprint else { return nil }
        return saved
    }

    private func trustedComputerSection(_ computer: SavedComputer) -> some View {
        Section {
            DisclosureGroup {
                Text(model.peerAddress).textSelection(.enabled)
                if let key = computer.hostKey { HostKeyView(title: "Trusted host key", key: key) }
            } label: {
                Label {
                    VStack(alignment: .leading) {
                        Text(computer.title).font(.headline)
                        if computer.title != model.endpoint.address {
                            Text(model.endpoint.address).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } icon: { Image(systemName: "desktopcomputer") }
            }
        }
    }

    private var computerSection: some View {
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
    }
}
