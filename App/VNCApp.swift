import SwiftUI

@main
struct VNCApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

private struct RootView: View {
    @State private var session: VNCSession?
    @State private var watch: WatchRequest?
    @State private var watchError: String?
    @State private var launching = true
    @State private var incomingLink: IncomingLink?

    private struct IncomingLink: Identifiable {
        let id = UUID()
        let destination: Result<Endpoint, EndpointError>
    }

    private var hasLiveAttempt: Bool {
        if watch != nil { return true }
        switch session?.status {
        case .connecting, .connected: return true
        default: return false
        }
    }

    var body: some View {
        ZStack {
            content
                .disabled(incomingLink != nil)
                .accessibilityHidden(incomingLink != nil)
            if launching {
                LaunchView(palette: AppIcon.current.palette) { launching = false }
                    .transition(.opacity.combined(with: .scale(scale: 1.15)))
                    .zIndex(1)
            }
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "vnc" else { return }
            launching = false
            incomingLink = IncomingLink(destination: Endpoint.parse(url.absoluteString, requireScheme: true))
        }
        .sheet(item: $incomingLink) { link in
            switch link.destination {
            case .success(let endpoint):
                ConnectView(destination: endpoint, replacingSession: hasLiveAttempt) { destination, credentials, mode in
                    guard incomingLink?.id == link.id else { return }
                    incomingLink = nil
                    connect(to: destination, with: credentials, mode: mode)
                }
                .id(link.id)
            case .failure(let error):
                VStack(spacing: 16) {
                    Text("Invalid VNC Link").font(.headline)
                    Text(error.message)
                    Button("Done") { incomingLink = nil }
                }
                .padding()
                .presentationDetents([.medium])
            }
        }
        .animation(.easeInOut(duration: 0.55), value: launching)
        .onChange(of: session?.status) {
            guard let session, session.status == .connected else { return }
            SavedPassword.save(session.credentials.password, for: session.endpoint, username: session.credentials.username)
        }
    }

    @ViewBuilder private var content: some View {
        if let watch {
            WatchDesktopView(request: watch) { reason in
                guard self.watch?.id == watch.id else { return }
                self.watch = nil
                watchError = reason
            }
            .id(watch.id)
        } else {
            controlContent
        }
    }

    @ViewBuilder private var controlContent: some View {
        switch session?.status {
        case .connected:
            if let session {
                SessionView(session: session)
                    .id(ObjectIdentifier(session))
            }
        case .connecting:
            VStack(spacing: 16) {
                ProgressView("Connecting to \(session?.endpoint.host ?? "")…")
                Button("Cancel") { session?.disconnect() }
            }
        case .disconnected(let reason):
            ConnectView(failure: reason, onConnect: connect)
        case nil:
            ConnectView(failure: watchError, onConnect: connect)
        }
    }

    private func connect(to endpoint: Endpoint, with credentials: Credentials, mode: ConnectionMode) {
        if hasLiveAttempt { session?.disconnect() }
        session = nil
        watch = nil
        watchError = nil
        switch mode {
        case .control: session = VNCSession(endpoint: endpoint, credentials: credentials)
        case .watch, .macControl, .highPerformance:
            watch = WatchRequest(endpoint: endpoint, credentials: credentials, control: mode != .watch, highPerformance: mode == .highPerformance)
        }
    }
}
