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

    var body: some View {
        content.onChange(of: session?.status) {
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
