import AfarCore
import SwiftUI

struct ConnectionRequest: Identifiable {
    let id = UUID()
    let endpoint: Endpoint
}

struct DesktopConnectionView: View {
    let request: ConnectionRequest
    let finish: (String?) -> Void

    @State private var username = UserDefaults.standard.string(forKey: "username") ?? ""
    @State private var password = ""
    @State private var connection: RustDesktopConnection?
    @State private var status = AFAR_CONNECTING
    @State private var loginMethod: DesktopLoginMethod?
    @State private var peerAddress = ""
    @State private var fingerprint: String?
    @State private var desktop: DesktopSession?
    @State private var lostConnection = false
    @State private var attempt = UUID()

    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if lostConnection {
                VStack(spacing: 16) {
                    Text("Connection lost").font(.title.bold())
                    Text("\(request.endpoint.host) stopped responding.")
                        .multilineTextAlignment(.center)
                    Button("Reconnect") {
                        lostConnection = false
                        attempt = UUID()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Done") { finish(nil) }
                }
                .padding()
            } else if let desktop {
                SessionView(session: desktop)
                    .disabled(status == AFAR_CHECKING)
                    .accessibilityHidden(status == AFAR_CHECKING)
                    .overlay {
                        if status == AFAR_CHECKING {
                            VStack(spacing: 16) {
                                ProgressView("Waiting for the computer…")
                                Button("Disconnect") { finish(nil) }
                            }
                            .padding(24)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                        }
                    }
            } else if status == AFAR_CONFIRM_PEER, let loginMethod {
                signInView(method: loginMethod)
            } else {
                VStack(spacing: 20) {
                    ProgressView(progressLabel)
                    Button("Cancel") { finish(nil) }
                }
            }
        }
        .task(id: attempt) { await run() }
    }

    private var progressLabel: String {
        switch status {
        case AFAR_AUTHENTICATING: "Signing in…"
        case AFAR_WAITING_FRAME, AFAR_LIVE: "Opening desktop…"
        default: "Connecting to \(request.endpoint.host)…"
        }
    }

    private func signInView(method: DesktopLoginMethod) -> some View {
        NavigationStack {
            Form {
                Section {
                    Text(request.endpoint.address).font(.headline)
                    if peerAddress != request.endpoint.address {
                        Text(peerAddress).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let fingerprint {
                        LabeledContent("Host key", value: fingerprint)
                            .font(.footnote.monospaced()).textSelection(.enabled)
                    }
                } header: {
                    Text("Computer")
                } footer: {
                    Text(fingerprint == nil
                         ? "Check the address and use a network you trust. Screen sharing traffic is unencrypted."
                         : "Verify the host key before signing in. This connection can turn off the computer’s physical display.")
                }
                Section {
                    if method == .appleAccount {
                        TextField("Username", text: $username)
                            .textContentType(.username)
                            .onChange(of: account) { restorePassword(for: method) }
                    }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit { confirm(method) }
                } footer: {
                    if method == .vncPassword {
                        Text(password.utf8.count > 8 ? "This computer accepts passwords up to 8 bytes long." :
                                "Use the computer’s screen sharing password.")
                    }
                }
                Section {
                    Button("Sign In") { confirm(method) }
                        .disabled(!method.accepts(username: account, password: password))
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Sign in")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { finish(nil) }
                }
            }
        }
    }

    private func restorePassword(for method: DesktopLoginMethod) {
        password = method == .appleAccount && account.isEmpty ? "" :
            SavedPassword.load(for: request.endpoint, username: method == .vncPassword ? "" : account) ?? ""
    }

    private func confirm(_ method: DesktopLoginMethod) {
        guard method.accepts(username: account, password: password), let connection else { return }
        if connection.confirm(method, username: account, password: password) {
            status = AFAR_AUTHENTICATING
        } else {
            finish("Couldn’t sign in. Check your login details and try again.")
        }
    }

    @MainActor private func run() async {
        guard let session = RustDesktopConnection(endpoint: request.endpoint) else {
            finish("Couldn’t start screen sharing. Try connecting again.")
            return
        }
        connection = session
        defer {
            if connection === session {
                desktop?.detach()
                desktop = nil
                password = ""
                connection = nil
                status = AFAR_CONNECTING
            }
            session.close()
        }
        await session.observe { update in
            switch update {
            case let .login(identity, method):
                let lines = identity.split(separator: "\n", maxSplits: 1)
                peerAddress = lines.first.map(String.init) ?? identity
                fingerprint = lines.count == 2 ? String(lines[1]) : nil
                loginMethod = method
                restorePassword(for: method)
                status = AFAR_CONFIRM_PEER
            case let .status(code, _):
                if code == AFAR_CLOSED {
                    if desktop != nil {
                        lostConnection = true
                    } else {
                        switch status {
                        case AFAR_AUTHENTICATING:
                            finish("Couldn’t sign in. Check your login details and screen sharing permissions.")
                        case AFAR_WAITING_FRAME, AFAR_LIVE:
                            finish("The computer didn’t share its screen. Check its screen sharing settings and try again.")
                        default:
                            finish("Couldn’t connect to \(request.endpoint.host). Check the address and make sure screen sharing is enabled.")
                        }
                    }
                }
                status = code
            case let .frame(image):
                if let desktop {
                    desktop.update(image)
                } else {
                    if loginMethod == .appleAccount { UserDefaults.standard.set(account, forKey: "username") }
                    SavedPassword.save(password, for: request.endpoint, username: loginMethod == .vncPassword ? "" : account)
                    password = ""
                    let sessionViewModel = DesktopSession(connection: session, finish: finish)
                    sessionViewModel.update(image)
                    desktop = sessionViewModel
                }
            }
        }
    }
}
