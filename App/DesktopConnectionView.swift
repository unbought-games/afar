import AfarCore
import SwiftUI

struct ConnectionRequest: Identifiable {
    let id = UUID()
    let endpoint: Endpoint
    let saved: SavedComputer?
    var automaticLogin = true
}

struct DesktopConnectionView: View {
    let request: ConnectionRequest
    let finish: (String?) -> Void

    @EnvironmentObject private var library: ComputerLibrary
    @State private var saved: SavedComputer?
    @State private var username: String
    @State private var savesPassword = false
    @FocusState private var editingPassword: Bool
    @State private var password = ""
    // Capture exactly what was submitted. Keep a secret until the first frame
    // only when the user asked us to save it.
    @State private var submitted: (account: String, passwordToSave: String?)?
    @State private var connection: RustDesktopConnection?
    @State private var status = AFAR_CONNECTING
    @State private var loginMethod: DesktopLoginMethod?
    @State private var peerAddress = ""
    @State private var fingerprint: String?
    @State private var desktop: DesktopSession?
    @State private var lostConnection = false
    @State private var attempt = UUID()

    init(request: ConnectionRequest, finish: @escaping (String?) -> Void) {
        self.request = request
        self.finish = finish
        _saved = State(initialValue: request.saved)
        _username = State(initialValue: request.saved?.username ?? "")
    }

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
                if let saved, let pinned = saved.hostKey, pinned != fingerprint {
                    IdentityWarning(computer: saved, pinned: pinned, fingerprint: fingerprint,
                                    cancel: { finish(nil) }, replaceKey: replaceKey)
                } else {
                    signInView(method: loginMethod)
                }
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
                    if let saved, !saved.name.isEmpty { Text(saved.title).font(.headline) }
                    Text(request.endpoint.address).textSelection(.enabled)
                    if peerAddress != request.endpoint.address {
                        Text(peerAddress).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let fingerprint {
                        HostKeyView(title: "Host key", key: fingerprint)
                    }
                } header: {
                    Text("Computer")
                } footer: {
                    Text(fingerprint == nil
                         ? "Check the address and use a network you trust. Screen sharing traffic is unencrypted."
                         : (saved?.hostKey == nil ? "Verify this key with the owner before trusting this Mac. Its physical display may turn off." :
                                "The host key matches the Mac you trusted. Its physical display may turn off."))
                }
                Section {
                    if method == .appleAccount {
                        TextField("Username", text: Binding(get: { username }, set: { value in
                            let previous = account
                            username = value
                            if account != previous { selectAccount(method) }
                        }))
                        .textContentType(.username)
                    }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($editingPassword)
                        .submitLabel(needsFirstTrust ? .done : .go)
                        .onSubmit {
                            if needsFirstTrust { editingPassword = false }
                            else { confirm(method) }
                        }
                    Toggle("Save password", isOn: Binding(get: { savesPassword }, set: setPasswordPreference))
                } footer: {
                    if saved?.importedLastAddress == true {
                        Text("Afar cleared passwords saved automatically by the previous version. Enter yours again and choose whether to save it.")
                    }
                    if method == .vncPassword {
                        Text(password.utf8.count > 8 ? "This computer accepts passwords up to 8 bytes long." :
                                "Use the computer’s screen sharing password.")
                    }
                }

            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Sign in")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(needsFirstTrust ? "Trust and Sign In" : "Sign In") { confirm(method) }
                        .accessibilityIdentifier("Sign In")
                        .disabled(!method.accepts(username: account, password: password))
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { finish(nil) }
                }
            }
        }
    }

    private var needsFirstTrust: Bool { fingerprint != nil && saved?.hostKey == nil }

    private func replaceKey() {
        guard var next = saved, let fingerprint else { return }
        next.hostKey = fingerprint
        next.savesPassword = false
        do {
            try library.save(next, replacing: saved)
            saved = next
            password = ""
            savesPassword = false
        } catch { finish(error.localizedDescription) }
    }

    private func selectAccount(_ method: DesktopLoginMethod) {
        let name = method == .vncPassword ? "" : account
        savesPassword = saved?.username == name && saved?.savesPassword == true
        password = savesPassword && !needsFirstTrust
            ? SavedPassword.load(for: request.endpoint, username: name) ?? "" : ""
    }

    private func setPasswordPreference(_ enabled: Bool) {
        if !enabled, var next = saved, next.savesPassword,
           next.username == (loginMethod == .vncPassword ? "" : account) {
            next.savesPassword = false
            do {
                try library.save(next, replacing: saved)
                saved = next
            } catch { finish(error.localizedDescription); return }
        }
        savesPassword = enabled
    }

    private func confirm(_ method: DesktopLoginMethod) {
        guard saved?.hostKey == nil || saved?.hostKey == fingerprint,
              method.accepts(username: account, password: password), let connection else { return }
        var computer = saved ?? SavedComputer(endpoint: request.endpoint)
        do {
            if needsFirstTrust {
                // The user verified this key even if the password is rejected or
                // the first frame never arrives. Future attempts must honor it.
                computer.hostKey = fingerprint
                computer.username = account
                computer.savesPassword = false
                try library.save(computer, replacing: saved)
                saved = computer
            } else {
                try library.check(saved, for: computer)
            }
        } catch {
            finish(error.localizedDescription)
            return
        }
        if connection.confirm(method, username: account, password: password) {
            submitted = (method == .vncPassword ? "" : account, savesPassword ? password : nil)
            password = ""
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
                submitted = nil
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
                password = ""
                status = AFAR_CONFIRM_PEER
                if let pinned = saved?.hostKey, pinned != fingerprint { return }
                selectAccount(method)
                if request.automaticLogin, let fingerprint, saved?.hostKey == fingerprint,
                   savesPassword, !password.isEmpty {
                    confirm(method)
                }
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
                    var next = saved ?? SavedComputer(endpoint: request.endpoint)
                    guard let submitted else { return }
                    next.importedLastAddress = nil
                    next.username = submitted.account
                    next.hostKey = fingerprint
                    next.savesPassword = submitted.passwordToSave != nil
                    do {
                        try library.save(next, replacing: saved, password: submitted.passwordToSave)
                        saved = next
                    } catch {
                        password = ""
                        finish(error.localizedDescription)
                        return
                    }
                    self.submitted = nil
                    let sessionViewModel = DesktopSession(connection: session, finish: finish)
                    sessionViewModel.update(image)
                    desktop = sessionViewModel
                }
            }
        }
    }
}
