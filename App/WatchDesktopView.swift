import AfarCore
import SwiftUI
import OSLog

struct WatchRequest: Identifiable {
    let id = UUID()
    let endpoint: Endpoint
    let credentials: Credentials
    let control: Bool
}

struct WatchDesktopView: View {
    let request: WatchRequest
    let finish: (String?) -> Void
    @State private var username: String
    @State private var password: String
    @State private var handle: OpaquePointer?
    @State private var status = AFAR_CONNECTING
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
        _password = State(initialValue: request.credentials.password)
    }

    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var confirmationHint: String {
        #if targetEnvironment(simulator)
        if peer.hasPrefix("127.") || peer.hasPrefix("[::1]:") {
            return "Sign in to the desktop running on this simulator’s Mac."
        }
        #endif
        return "Check that Tailscale is connected and this address belongs to your Mac before signing in."
    }

    var body: some View {
        ZStack {
            if let lostConnection {
                VStack(spacing: 16) {
                    Text("Connection lost").font(.title2.bold())
                    Text(lostConnection).multilineTextAlignment(.center)
                    Button("Reconnect") {
                        password = SavedPassword.load(for: request.endpoint, username: account) ?? ""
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
                        Text("Waiting for the Mac to respond.").font(.footnote)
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
            } else if status == AFAR_CONFIRM_PEER {
                Text("Confirm Mac").font(.title2.bold())
                Text(request.endpoint.host)
                Text(peer).monospaced().textSelection(.enabled)
                Text(confirmationHint)
                    .multilineTextAlignment(.center)
                TextField("Mac username", text: $username)
                    .textContentType(.username)
                    .onChange(of: account) { password = SavedPassword.load(for: request.endpoint, username: account) ?? "" }
                SecureField("Mac password", text: $password).textContentType(.password)
                Button("Sign In", action: confirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(account.isEmpty || password.isEmpty)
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
        guard let handle else { return }
        guard !account.utf8.contains(0), !password.utf8.contains(0) else {
            finish("Mac credentials cannot contain a null character.")
            return
        }
        if afar_watch_confirm(handle, account, password) {
            status = AFAR_AUTHENTICATING
        }
    }

    @MainActor private func run() async {
        guard let session = afar_desktop_start(request.endpoint.host, request.endpoint.port, request.control) else {
            finish("Couldn’t start the Rust viewer.")
            return
        }
        controls?.detach()
        controls = nil
        frame = nil
        status = AFAR_CONNECTING
        handle = session
        defer {
            if handle == session {
                controls?.detach()
                controls = nil
                frame = nil
                handle = nil
                status = AFAR_CONNECTING
            }
            afar_watch_free(session)
        }
        var receivedScreen = false
        var detail = [CChar](repeating: 0, count: 512)
        while !Task.isCancelled {
            let code = Int(afar_watch_status(session, &detail, detail.count))
            if code != status {
                switch code {
                case AFAR_CHECKING: Self.log.notice("Desktop reply overdue; pausing input")
                case AFAR_LIVE where receivedScreen: Self.log.notice("Desktop replies resumed")
                case AFAR_LIVE: Self.log.info("Rust desktop is live")
                case AFAR_CLOSED where receivedScreen: Self.log.notice("Live desktop connection ended")
                default: break
                }
                status = code
            }
            if code == AFAR_CLOSED {
                let reason = detail.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if receivedScreen {
                    lostConnection = reason.isEmpty ? "The screen sharing connection closed." : reason
                } else {
                    finish(reason)
                }
                return
            }
            if code == AFAR_CONFIRM_PEER {
                let address = detail.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if address != peer { peer = address }
            }
            if code == AFAR_LIVE {
                let next = afar_watch_take_frame(session)
                if next.pixels != nil {
                    guard let image = Self.image(next) else {
                        finish("Couldn’t display the Mac’s screen.")
                        return
                    }
                    if !receivedScreen {
                        receivedScreen = true
                        UserDefaults.standard.set(account, forKey: "username")
                        SavedPassword.save(password, for: request.endpoint, username: account)
                        password = ""
                    }
                    if request.control {
                        let desktop = controls ?? RustDesktopSession(handle: session, finish: finish)
                        desktop.update(image)
                        if controls == nil { controls = desktop }
                    } else {
                        frame = image
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(code == AFAR_LIVE ? 33 : 100)) }
            catch { return }
        }
    }

    // Core Graphics retains this immutable Rust allocation until it finishes drawing.
    private static func image(_ frame: AfarFrame) -> CGImage? {
        guard let provider = CGDataProvider(dataInfo: nil, data: frame.pixels, size: frame.length, releaseData: { _, bytes, count in
            afar_watch_free_frame(AfarFrame(width: 0, height: 0, pixels: UnsafeMutableRawPointer(mutating: bytes).assumingMemoryBound(to: UInt8.self), length: count))
        }) else {
            afar_watch_free_frame(frame)
            return nil
        }
        return CGImage(width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Int(frame.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
