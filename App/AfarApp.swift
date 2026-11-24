import SwiftUI

@main
struct AfarApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

private struct RootView: View {
    @State private var session: ConnectionRequest?
    @State private var connectionError: String?
    @State private var launching = true
    @State private var incomingLink: IncomingLink?

    private struct IncomingLink: Identifiable {
        let id = UUID()
        let destination: Result<Endpoint, EndpointError>
    }

    var body: some View {
        ZStack {
            if launching {
                LaunchView(palette: AppIcon.current.palette) { launching = false }
            } else {
                content
                    .disabled(incomingLink != nil)
                    .accessibilityHidden(incomingLink != nil)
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
                ConnectView(destination: endpoint, replacingSession: session != nil) { destination in
                    guard incomingLink?.id == link.id else { return }
                    incomingLink = nil
                    connect(to: destination)
                }
                .id(link.id)
            case .failure(let error):
                VStack(spacing: 16) {
                    Text("Invalid Connection Link").font(.headline)
                    Text(error.message)
                    Button("Done") { incomingLink = nil }
                }
                .padding()
                .presentationDetents([.medium])
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let session {
            DesktopConnectionView(request: session) { reason in
                guard self.session?.id == session.id else { return }
                self.session = nil
                connectionError = reason
            }
            .id(session.id)
        } else {
            ConnectView(failure: connectionError, onConnect: connect)
        }
    }

    private func connect(to endpoint: Endpoint) {
        UserDefaults.standard.set(endpoint.address, forKey: "host")
        connectionError = nil
        session = ConnectionRequest(endpoint: endpoint)
    }
}
