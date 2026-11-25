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
    @AppStorage("viewOnly") private var viewOnly = false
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
                    ErrorNotice(report: AfarErrorReport(message: error.message, diagnostic: "IOS-LINK · Reviewing a VNC link · \(error)"), title: "Invalid Connection Link")
                    Button("Done") { sheet = nil }
                }
                .padding().presentationDetents([.medium])
            }
        }
        .onChange(of: phase) { if phase == .active { library.migratePasswords() } }

    }

    private func connect(_ endpoint: Endpoint) {
        window.connect(to: endpoint, library: library, control: !viewOnly)
    }
}
