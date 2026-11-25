import AfarCore
import SwiftUI

struct MacConnectionView: View {
    @AppStorage("lastMac") private var lastAddress = ""
    @State private var address = ""
    @State private var highPerformance = false
    @State private var control = true
    @State private var endpoint: Endpoint?
    @State private var connection: RustDesktopConnection?
    @State private var status = AFAR_CONNECTING
    @State private var peer = ""
    @State private var loginMethod: DesktopLoginMethod?
    @State private var username = ""
    @State private var password = ""
    @State private var image: DesktopFrame?
    @State private var error: AfarErrorReport?

    var body: some View {
        ZStack {
            if let connection, let image {
                DesktopCanvas(image: image, connection: connection, interactive: control && status == AFAR_LIVE)
                .overlay {
                    if status == AFAR_AWAITING_RETRY {
                        VStack {
                            if let error { ErrorNotice(report: error) }
                            else { Text("Connection interrupted.") }
                            Button("Try Again") { connection.retry() }
                        }.padding().background(.regularMaterial)
                    } else if status == AFAR_CHECKING || status == AFAR_VIDEO_PAUSED {
                        ProgressView(progressLabel)
                            .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    if connection == nil {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable().frame(width: 64, height: 64)
                            .accessibilityHidden(true)
                        Text("Connect to a desktop").font(.largeTitle.bold())
                        Text("Enter the Tailscale address of your screen sharing server.")
                            .foregroundStyle(.secondary)
                        TextField("Desktop address", text: $address, prompt: Text("mini.example.ts.net"))
                            .accessibilityLabel("Desktop address")
                        Picker("Access", selection: $control) {
                            Text("Control").tag(true)
                            Text("View only").tag(false)
                        }
                        .pickerStyle(.segmented)
                        Toggle("High Performance virtual display", isOn: $highPerformance)
                        if let error {
                            ErrorNotice(report: error)
                        }
                        Button("Connect", action: connect)
                            .keyboardShortcut(.defaultAction)
                            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } else if status == AFAR_CONFIRM_PEER, let loginMethod {
                        Text(loginMethod.title).font(.largeTitle.bold())
                        Text(endpoint?.address ?? "").font(.headline)
                        Text(peer).monospaced().textSelection(.enabled)
                        Text(peer.hasPrefix("127.") || peer.hasPrefix("[::1]:")
                             ? "Sign in to the screen sharing server on this computer."
                             : (highPerformance ? "Verify the address and SHA-256 host key before signing in." : "Match this address with your remote desktop in Tailscale before signing in."))
                            .foregroundStyle(.secondary)
                        if let error { ErrorNotice(report: error, title: "Sign-in failed") }
                        DesktopLoginFields(method: loginMethod, username: $username, password: $password)
                        Button("Sign In", action: signIn)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!loginMethod.accepts(username: account, password: password))
                    } else if status == AFAR_AWAITING_RETRY {
                        if let error { ErrorNotice(report: error) }
                            else { Text("Connection interrupted.") }
                        Button("Try Again") { connection?.retry() }
                    } else {
                        ProgressView(progressLabel).frame(maxWidth: .infinity)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .frame(width: 360)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationSubtitle(endpoint?.address ?? "")
        .toolbar {
            if connection != nil {
                if image != nil {
                    Text(control ? "Control" : "View only").foregroundStyle(.secondary)
                }
                Button(image == nil ? "Cancel" : "Disconnect") { stop() }
            }
        }
        .onAppear { address = lastAddress }
        .onDisappear { stop() }
        .task(id: connection?.id) {
            guard let active = connection else { return }
            await active.observe { update in
                guard connection === active else { return }
                switch update {
                case let .login(address, method):
                    image = nil
                    peer = address
                    loginMethod = method
                    status = AFAR_CONFIRM_PEER
                case let .failure(code, report):
                    receiveFailure(code, report: report, from: active)
                case let .status(code, detail):
                    if code == AFAR_CLOSED || code == AFAR_AWAITING_RETRY {
                        let message = detail.isEmpty ? "The screen sharing connection closed." : detail
                        let diagnostic = code == AFAR_CLOSED ? "DESKTOP-CLOSED · The connection worker ended the session." : "DESKTOP-RETRY · The connection worker requested a retry."
                        receiveFailure(code, report: AfarErrorReport(message: message, diagnostic: diagnostic), from: active)
                    } else { status = code }
                case let .frame(frame): image = frame
                }
            }
        }
    }

    private func receiveFailure(_ code: Int, report: AfarErrorReport, from active: RustDesktopConnection) {
        if active.credentialsRejected, status == AFAR_AUTHENTICATING, let endpoint {
            active.close()
            guard let next = RustDesktopConnection(endpoint: endpoint, control: control, highPerformance: highPerformance) else {
                stop(error: AfarErrorReport(message: "Couldn’t restart screen sharing.", diagnostic: "MAC-SIGNIN-RESTART · A fresh session could not be created."))
                return
            }
            password = ""
            image = nil
            loginMethod = nil
            error = report
            status = AFAR_CONNECTING
            connection = next
        } else if code == AFAR_CLOSED {
            stop(error: report)
        } else {
            status = code
            error = report
        }
    }

    private var progressLabel: String {
        switch status {
        case AFAR_AUTHENTICATING: "Signing in…"
        case AFAR_WAITING_FRAME, AFAR_LIVE: "Waiting for the desktop…"
        case AFAR_VIDEO_PAUSED: "Waiting for video. Check the Mac display and UDP network path."
        case AFAR_CHECKING: "Checking connection…"
        default: "Connecting…"
        }
    }

    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func connect() {
        switch Endpoint.parse(address) {
        case let .failure(reason): error = AfarErrorReport(message: reason.message, diagnostic: "DESKTOP-ADDRESS · \(reason)")
        case let .success(host):
            guard let session = RustDesktopConnection(endpoint: host, control: control, highPerformance: highPerformance) else {
                error = AfarErrorReport(message: "Couldn’t start the screen sharing session.", diagnostic: "DESKTOP-START · The Rust session could not be created.")
                return
            }
            error = nil
            endpoint = host
            lastAddress = host.address
            connection = session
        }
    }

    private func signIn() {
        guard let loginMethod, connection?.confirm(loginMethod, username: account, password: password) == true else {
            stop(error: AfarErrorReport(message: "Couldn’t submit the login. Reconnect and check your credentials.", diagnostic: "MAC-LOGIN-SUBMIT · The session did not accept the login submission."))
            return
        }
        password = ""
        error = nil
        status = AFAR_AUTHENTICATING
    }

    private func stop(error: AfarErrorReport? = nil) {
        connection?.close()
        connection = nil
        endpoint = nil
        password = ""
        peer = ""
        loginMethod = nil
        image = nil
        status = AFAR_CONNECTING
        self.error = error
    }
}
