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
    @State private var error: String?

    var body: some View {
        ZStack {
            if let connection, let image {
                DesktopCanvas(image: image, connection: connection, interactive: control && status == AFAR_LIVE)
                .overlay {
                    if status == AFAR_AWAITING_RETRY {
                        VStack {
                            Text(error ?? "Connection interrupted.")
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
                            Text(error).foregroundStyle(.red).textSelection(.enabled)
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
                        DesktopLoginFields(method: loginMethod, username: $username, password: $password)
                        Button("Sign In", action: signIn)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!loginMethod.accepts(username: account, password: password))
                    } else if status == AFAR_AWAITING_RETRY {
                        Text(error ?? "Connection interrupted.")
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
                switch update {
                case let .login(address, method):
                    image = nil
                    peer = address
                    loginMethod = method
                    status = AFAR_CONFIRM_PEER
                case let .status(code, detail):
                    status = code
                    if code == AFAR_AWAITING_RETRY { error = detail }
                    if code == AFAR_CLOSED {
                        stop(error: detail.isEmpty ? "The screen sharing connection closed." : detail)
                    }
                case let .frame(frame): image = frame
                }
            }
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
        case let .failure(reason): error = reason.message
        case let .success(host):
            guard let session = RustDesktopConnection(endpoint: host, control: control, highPerformance: highPerformance) else {
                error = "Couldn’t start the screen sharing session."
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
            stop(error: "Couldn’t submit the login. Reconnect and check your credentials.")
            return
        }
        password = ""
        status = AFAR_AUTHENTICATING
    }

    private func stop(error: String? = nil) {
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
