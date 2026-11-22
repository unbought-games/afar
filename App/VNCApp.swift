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
    @State private var launching = true

    var body: some View {
        ZStack {
            content
            if launching {
                LaunchView(palette: AppIcon.current.palette) { launching = false }
                    .transition(.opacity.combined(with: .scale(scale: 1.15)))
                    .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: 0.55), value: launching)
        .onChange(of: session?.status) {
            guard let session, session.status == .connected else { return }
            SavedPassword.save(session.credentials.password, for: session.endpoint, username: session.credentials.username)
        }
    }

    @ViewBuilder private var content: some View {
        switch session?.status {
        case .connected:
            if let session {
                SessionView(session: session)
            }
        case .connecting:
            VStack(spacing: 16) {
                ProgressView("Connecting to \(session?.endpoint.host ?? "")…")
                Button("Cancel") { session?.disconnect() }
            }
        case .disconnected(let reason):
            ConnectView(failure: reason, onConnect: connect)
        case nil:
            ConnectView(failure: nil, onConnect: connect)
        }
    }

    private func connect(to endpoint: Endpoint, with credentials: Credentials) {
        session = VNCSession(endpoint: endpoint, credentials: credentials)
    }
}
