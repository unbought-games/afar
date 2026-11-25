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
    @State private var window = DesktopWindow()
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
            } else if let session = window.session {
                DesktopConnectionView(model: session)
                    .id(session.id)
                    .disabled(sheet != nil).accessibilityHidden(sheet != nil)
            } else if let failure = window.connectionError {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            Label(library.computer(at: failure.endpoint)?.title ?? failure.endpoint.address,
                                  systemImage: "desktopcomputer").font(.headline)
                            ErrorNotice(report: failure.report, title: "Connection failed")
                            Button("Try Again") { connect(failure.endpoint) }
                                .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: 480, alignment: .leading).padding()
                        .frame(maxWidth: .infinity)
                    }
                    .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { window.connectionError = nil }
                        }
                    }
                }
            } else {
                ConnectView(add: { sheet = .add },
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
                ComputerEditor(destination: endpoint, replacingSession: window.session != nil) { destination in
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
        window.connect(to: endpoint, library: library)
    }
}

@MainActor @Observable
private final class DesktopWindow {
    var session: DesktopConnectionModel?
    var connectionError: (endpoint: Endpoint, report: AfarErrorReport)?

    private var retryManually: Endpoint?

    func connect(to endpoint: Endpoint, library: ComputerLibrary) {
        session?.close()
        connectionError = nil
        let id = UUID()
        let attempt = DesktopConnectionModel(id: id, endpoint: endpoint, library: library,
                                             automaticLogin: retryManually != endpoint) { [weak self] reason in
            guard let self, session?.id == id else { return }
            session?.close()
            session = nil
            retryManually = reason == nil ? nil : endpoint
            connectionError = reason.map { (endpoint, $0) }
        }
        session = attempt
        attempt.start()
    }
}
