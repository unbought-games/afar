import SwiftUI

@main
struct AfarApp: App {
    @StateObject private var library = ComputerLibrary()

    var body: some Scene {
        WindowGroup {
            RootView(showsLaunch: library.computers.isEmpty)
                .environmentObject(library)
        }
    }
}

private struct RootView: View {
    @EnvironmentObject private var library: ComputerLibrary
    @Environment(\.scenePhase) private var phase
    @State private var session: ConnectionRequest?
    @State private var connectionError: String?
    @State private var retryManually: Endpoint?
    @State private var launching: Bool
    @State private var sheet: ComputerSheet?

    init(showsLaunch: Bool) {
        _launching = State(initialValue: showsLaunch)
    }

    var body: some View {
        // Keep one presentation host when a cold VNC link skips the launch view
        // or replaces an active desktop.
        ZStack {
            if launching {
                LaunchView(palette: AppIcon.current.palette) { launching = false }
            } else if let session {
                DesktopConnectionView(request: session) { reason in
                    guard self.session?.id == session.id else { return }
                    self.session = nil
                    retryManually = reason == nil ? nil : session.endpoint
                    connectionError = reason
                }
                .id(session.id)
                .disabled(sheet != nil).accessibilityHidden(sheet != nil)
            } else {
                ConnectView(failure: connectionError, add: { sheet = .add },
                            edit: { sheet = .edit($0) }, connect: { connect($0.endpoint) })
            }
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "vnc" else { return }
            launching = false
            sheet = .review(UUID(), Endpoint.parse(url.absoluteString, requireScheme: true))
        }
        .sheet(item: $sheet) { route in
            switch route {
            case .add: ComputerEditor(connect: connect)
            case .edit(let computer): ComputerEditor(original: computer, connect: connect)
            case .review(_, .success(let endpoint)):
                ComputerEditor(destination: endpoint, replacingSession: session != nil) { destination in
                    guard sheet?.id == route.id else { return }
                    sheet = nil
                    connect(destination)
                }
                .id(route.id)
            case .review(_, .failure(let error)):
                VStack(spacing: 16) {
                    Text("Invalid Connection Link").font(.headline)
                    Text(error.message)
                    Button("Done") { sheet = nil }
                }
                .padding().presentationDetents([.medium])
            }
        }
        .onChange(of: phase) { if phase == .active { library.migratePasswords() } }
        .alert("Computer storage", isPresented: Binding(get: { library.storageError != nil },
                                                        set: { if !$0 { library.storageError = nil } })) {
            Button("OK") { library.storageError = nil }
        } message: { Text(library.storageError ?? "") }
    }

    private func connect(_ endpoint: Endpoint) {
        connectionError = nil
        session = ConnectionRequest(endpoint: endpoint, saved: library.computer(at: endpoint),
                                    automaticLogin: retryManually != endpoint)
    }
}
