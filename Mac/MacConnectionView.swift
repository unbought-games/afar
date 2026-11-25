import AfarCore
import SwiftUI

struct MacConnectionView: View {
    @EnvironmentObject private var library: ComputerLibrary
    @State private var window = DesktopWindow()
    @State private var sheet: ComputerSheet?
    @State private var control = true

    var body: some View {
        Group {
            if let model = window.session {
                MacDesktopView(model: model, reviewingLink: sheet != nil)
                    .id(model.id)
            } else if let failure = window.connectionError {
                VStack(alignment: .leading, spacing: 16) {
                    Text(library.computer(at: failure.endpoint)?.title ?? failure.endpoint.address).font(.title2.bold())
                    ErrorNotice(report: failure.report, title: "Connection failed")
                    HStack {
                        Button("Done") { window.connectionError = nil }
                        Button("Try Again") { connect(failure.endpoint) }.keyboardShortcut(.defaultAction)
                    }
                }.padding().frame(maxWidth: 440)
            } else {
                computers
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDisappear { window.session?.finish(nil) }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "vnc" else { return }
            sheet = .review(UUID(), Endpoint.parse(url.absoluteString, requireScheme: true))
        }
        .sheet(item: $sheet) { route in
            switch route {
            case .add: ComputerEditor(connect: connect)
            case .edit(let computer): ComputerEditor(original: computer, connect: connect)
            case .review(_, .success(let endpoint)):
                ComputerEditor(destination: endpoint, replacingSession: window.session != nil) { reviewed in
                    guard sheet?.id == route.id else { return }
                    sheet = nil
                    connect(reviewed)
                }.id(route.id)
            case .review(_, .failure(let error)):
                VStack(alignment: .trailing, spacing: 16) {
                    ErrorNotice(report: AfarErrorReport(message: error.message, diagnostic: "MAC-LINK · Reviewing a VNC link · \(error)"), title: "Invalid connection link")
                    Button("Done") { sheet = nil }.keyboardShortcut(.defaultAction)
                }.padding().frame(width: 420)
            }
        }
    }

    private func connect(_ endpoint: Endpoint) {
        window.connect(to: endpoint, library: library, control: control)
    }

    private var computers: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Computers").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !library.computers.isEmpty { addButton }
            }
            if let error = library.storageError {
                ErrorNotice(report: error)
            }
            if library.computers.isEmpty {
                ContentUnavailableView {
                    Label("Add your first computer", systemImage: "desktopcomputer")
                } description: {
                    Text("Use the address of a Mac or PC with screen sharing turned on.")
                } actions: { addButton }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(library.computers) { computer in
                            HStack(spacing: 12) {
                                Button { connect(computer.endpoint) } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(computer.title).font(.headline)
                                            if computer.title != computer.endpoint.address {
                                                Text(computer.endpoint.address).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("Connect to " + computer.title)
                                Button { sheet = .edit(computer) } label: { Image(systemName: "pencil") }
                                    .accessibilityIdentifier("edit-" + computer.endpoint.address)
                                    .help("Edit " + computer.title).accessibilityLabel("Edit " + computer.title)
                            }.padding(12)
                            if computer.id != library.computers.last?.id { Divider() }
                        }
                    }.background(.background, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(28).frame(maxWidth: 700, maxHeight: .infinity, alignment: .topLeading)
        .toolbar {
            Toggle("View only", isOn: Binding(get: { !control }, set: { control = !$0 }))
                .help("Connect without sending mouse or keyboard input")
        }
    }

    private var addButton: some View {
        Button { sheet = .add } label: { Label("Add Computer", systemImage: "plus") }
            .buttonStyle(.borderedProminent).keyboardShortcut("n")
    }
}
