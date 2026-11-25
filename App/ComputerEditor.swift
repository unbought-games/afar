import SwiftUI

enum ComputerSheet: Identifiable {
    case add, edit(SavedComputer), review(UUID, Result<Endpoint, EndpointError>)
    var id: String {
        switch self {
        case .add: "add"
        case .edit(let computer): computer.id.uuidString
        case .review(let id, _): id.uuidString
        }
    }
}

struct ComputerEditor: View {
    let original: SavedComputer?
    let link: Bool
    let replacingSession: Bool
    let connect: (Endpoint) -> Void
    @EnvironmentObject private var library: ComputerLibrary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @State private var name: String
    @State private var host: String
    @State private var username: String
    @State private var savesPassword: Bool
    @State private var forgetting = false
    @State private var error: String?

    init(original: SavedComputer? = nil, destination: Endpoint? = nil, replacingSession: Bool = false,
         connect: @escaping (Endpoint) -> Void) {
        self.original = original
        self.replacingSession = replacingSession
        self.link = destination != nil
        self.connect = connect
        _name = State(initialValue: original?.name ?? "")
        _host = State(initialValue: (destination ?? original?.endpoint)?.address ?? "")
        _username = State(initialValue: original?.username ?? "")
        _savesPassword = State(initialValue: original?.savesPassword ?? false)
    }

    private var endpoint: Endpoint? { Endpoint(host) }
    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var scopeChanged: Bool { original?.endpoint != endpoint || original?.username != account }

    var body: some View {
        if #available(iOS 18, *), widthClass == .regular, typeSize.isAccessibilitySize {
            editor.presentationSizing(.page)
        } else {
            editor
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                if link, let endpoint, let saved = library.computer(at: endpoint) {
                    Section { Label(saved.title, systemImage: "desktopcomputer").font(.headline) }
                }
                if !link {
                    Section("Name") {
                        TextField("Computer name", text: $name, prompt: Text("e.g. Home Mac"), axis: .vertical)
                            .lineLimit(1...4)
                            .accessibilityLabel("Computer name").accessibilityIdentifier("Computer name")
                    }
                }
                Section {
                    TextField("Computer address", text: $host, prompt: Text("Hostname or IP address"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL).accessibilityLabel("Computer address").accessibilityIdentifier(link ? "review-host" : "host")
                        .submitLabel(original == nil ? .go : .done)
                        .onSubmit {
                            if link, let endpoint { connect(endpoint) }
                            else if original == nil { save(connectAfterSaving: true) }
                        }
                } header: { Text("Computer address") } footer: {
                    if !host.isEmpty, case let .failure(error) = Endpoint.parse(host) {
                        Text(error.message).foregroundStyle(.red)
                    } else if replacingSession { Text("Connecting will end your current session.") }
                    else if original != nil && original?.endpoint != endpoint {
                        Text("Changing the address removes the saved password and trusted host key.")
                    } else { Text("Include a port if it differs from 5900.") }
                }
                if !link {
                    Section {
                        TextField("Username", text: $username, prompt: Text("Username (optional)"))
                            .accessibilityLabel("Username, optional").accessibilityIdentifier("Username")
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if original != nil {
                            Toggle("Save password", isOn: Binding(get: { !scopeChanged && savesPassword },
                                                                  set: { savesPassword = $0 }))
                                .disabled(scopeChanged)
                        }
                    } header: { Text("Sign-in") } footer: {
                        if original == nil { Text("You can choose to save your password when you sign in.") }
                        else if scopeChanged { Text("Sign in again to save a password for these details.") }
                        else { Text("Turning this off removes this computer’s password from Keychain when you save.") }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if link {
                    Section {
                        Button("Connect") { if let endpoint { connect(endpoint) } }
                            .disabled(endpoint == nil).accessibilityIdentifier("review-connect")
                    }
                } else if original == nil {
                    Section {
                        Button("Save and Connect") { save(connectAfterSaving: true) }
                            .disabled(endpoint == nil)
                    }
                } else {
                    Section {
                        Button("Forget Computer", role: .destructive) { forgetting = true }
                    }
                }
            }
            .navigationTitle(link ? "Open connection" : (original == nil ? "Add computer" : "Edit computer"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if !link {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }.disabled(endpoint == nil)
                    }
                }
            }
            .alert("Forget \(original?.title ?? "computer")?", isPresented: $forgetting) {
                Button("Cancel", role: .cancel) {}
                Button("Forget", role: .destructive) {
                    guard let original else { return }
                    do { try library.forget(original); dismiss() } catch { self.error = error.localizedDescription }
                }
            } message: { Text("Its saved password and trusted host key will be removed from this device.") }
        }
    }

    private func save(connectAfterSaving: Bool = false) {
        guard let endpoint else { return }
        let computer = (original ?? SavedComputer(endpoint: endpoint))
            .edited(name: name, endpoint: endpoint, username: account, savesPassword: savesPassword)
        do {
            try library.save(computer, replacing: original)
            dismiss()
            if connectAfterSaving { connect(endpoint) }
        } catch { self.error = error.localizedDescription }
    }
}
