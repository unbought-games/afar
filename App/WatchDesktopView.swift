import AfarCore
import SwiftUI
import OSLog

struct WatchRequest: Identifiable {
    let id = UUID()
    let endpoint: Endpoint
    let credentials: Credentials
    let control: Bool
    var highPerformance = false

    func password(for method: DesktopLoginMethod, account: String, useInitial: Bool) -> String {
        if method == .appleAccount && account.isEmpty { return "" }
        let keyAccount = method == .vncPassword ? "" : account
        if useInitial && credentials.username == keyAccount { return credentials.password }
        return SavedPassword.load(for: endpoint, username: keyAccount) ?? ""
    }
}

struct WatchDesktopView: View {
    let request: WatchRequest
    let finish: (String?) -> Void
    @State private var username: String
    @State private var password = ""
    @State private var connection: RustDesktopConnection?
    @State private var status = AFAR_CONNECTING
    @State private var loginMethod: DesktopLoginMethod?
    @State private var peer = ""
    @State private var controls: RustDesktopSession?
    @State private var lostConnection: String?
    @State private var attempt = UUID()
    private static let log = Logger(subsystem: "com.ethanmick.vnc", category: "RustDesktop")
    @State private var frame: CGImage?

    init(request: WatchRequest, finish: @escaping (String?) -> Void) {
        self.request = request
        self.finish = finish
        _username = State(initialValue: request.credentials.username)
    }

    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var confirmationHint: String {
        #if targetEnvironment(simulator)
        if peer.hasPrefix("127.") || peer.hasPrefix("[::1]:") {
            return "Sign in to the desktop running on this simulator’s Mac."
        }
        #endif
        if request.highPerformance { return "Verify this Mac’s Tailscale address and SHA-256 host key before signing in." }
        return "Check that Tailscale is connected and this address belongs to your remote desktop before signing in."
    }

    var body: some View {
        ZStack {
            if let lostConnection {
                VStack(spacing: 16) {
                    Text("Connection lost").font(.title2.bold())
                    Text(lostConnection).multilineTextAlignment(.center)
                    Button("Reconnect") {
                        password = ""
                        self.lostConnection = nil
                        attempt = UUID()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Done") { finish(nil) }
                }
                .padding()
            } else {
                Group {
                    if let controls {
                        SessionView(session: controls)
                    } else {
                        connectionView
                    }
                }
                .allowsHitTesting(status != AFAR_CHECKING)
                .disabled(status == AFAR_CHECKING)
                .accessibilityHidden(status == AFAR_CHECKING)
                if status == AFAR_CHECKING {
                    VStack(spacing: 12) {
                        ProgressView("Checking connection…")
                        Text("Waiting for the remote desktop to respond.").font(.footnote)
                        Button("Disconnect") { finish(nil) }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .task(id: attempt) { await run() }
    }

    private var connectionView: some View {
        VStack(spacing: 16) {
            if let frame {
                Image(decorative: frame, scale: 1)
                    .resizable().aspectRatio(contentMode: .fit)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Remote desktop")
                    .accessibilityIdentifier("watch-frame")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black)
                Text("View only · \(request.endpoint.host)").font(.footnote)
            } else if status == AFAR_CONFIRM_PEER, let loginMethod {
                Text(loginMethod.title).font(.title2.bold())
                Text(request.endpoint.host)
                Text(peer).monospaced().textSelection(.enabled)
                Text(confirmationHint)
                    .multilineTextAlignment(.center)
                DesktopLoginFields(method: loginMethod, username: $username, password: $password)
                    .onChange(of: account) {
                        if loginMethod == .appleAccount {
                            password = request.password(for: loginMethod, account: account, useInitial: false)
                        }
                    }
                Button("Sign In", action: confirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(!loginMethod.accepts(username: account, password: password))
            } else {
                ProgressView(status == AFAR_WAITING_FRAME ? "Waiting for the desktop…" :
                             status == AFAR_AUTHENTICATING ? "Signing in…" : "Connecting to \(request.endpoint.host)…")
            }
            Button(frame == nil ? "Cancel" : "Disconnect") { finish(nil) }
        }
        .padding()
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .textFieldStyle(.roundedBorder)
    }

    private func confirm() {
        guard let connection, let loginMethod else { return }
        if connection.confirm(loginMethod, username: account, password: password) {
            status = AFAR_AUTHENTICATING
        } else {
            finish("Couldn’t submit the login. Check your credentials and reconnect.")
        }
    }

    @MainActor private func run() async {
        guard let session = RustDesktopConnection(endpoint: request.endpoint, control: request.control, highPerformance: request.highPerformance) else {
            finish("Couldn’t start the Rust viewer.")
            return
        }
        controls?.detach()
        controls = nil
        frame = nil
        status = AFAR_CONNECTING
        connection = session
        defer {
            if connection === session {
                controls?.detach()
                controls = nil
                frame = nil
                connection = nil
                status = AFAR_CONNECTING
            }
            session.close()
        }
        var receivedScreen = false
        await session.observe { update in
            switch update {
            case let .login(address, method):
                peer = address
                password = request.password(for: method, account: account, useInitial: loginMethod == nil)
                loginMethod = method
                status = AFAR_CONFIRM_PEER
            case let .status(code, detail):
                status = code
                switch code {
                case AFAR_CHECKING: Self.log.notice("Desktop reply overdue; pausing input")
                case AFAR_LIVE where receivedScreen: Self.log.notice("Desktop replies resumed")
                case AFAR_LIVE: Self.log.info("Rust desktop is live")
                case AFAR_CLOSED where receivedScreen:
                    Self.log.notice("Live desktop connection ended")
                    lostConnection = detail.isEmpty ? "The screen sharing connection closed." : detail
                case AFAR_CLOSED: finish(detail)
                default: break
                }
            case let .frame(image):
                if !receivedScreen {
                    receivedScreen = true
                    if loginMethod == .appleAccount { UserDefaults.standard.set(account, forKey: "username") }
                    SavedPassword.save(password, for: request.endpoint, username: loginMethod == .vncPassword ? "" : account)
                    password = ""
                }
                if request.control {
                    let desktop = controls ?? RustDesktopSession(connection: session, finish: finish)
                    desktop.update(image)
                    if controls == nil { controls = desktop }
                } else {
                    frame = image
                }
            }
        }
    }
}
