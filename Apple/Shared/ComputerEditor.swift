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
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif
    @State private var name: String
    @State private var host: String
    @State private var username: String
    @State private var savesPassword: Bool
    @State private var password = ""
    @FocusState private var editingUsername: Bool
    @State private var forgetting = false
    @State private var error: AfarErrorReport?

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
    private var keepsPassword: Bool { !scopeChanged && original?.savesPassword == true }
    private var canSave: Bool { endpoint != nil && (!savesPassword || keepsPassword || !password.isEmpty) }

    var body: some View {
        #if os(macOS)
        editor.formStyle(.grouped).frame(minWidth: 460, minHeight: link ? 230 : 470)
        #else
        if #available(iOS 18, *), widthClass == .regular, typeSize.isAccessibilitySize {
            editor.presentationSizing(.page)
        } else {
            editor
        }
        #endif
    }

    private var editor: some View {
        NavigationStack {
            Form {
                if link, let endpoint, let saved = library.computer(at: endpoint) {
                    Section { Label(saved.title, systemImage: "desktopcomputer").font(.headline) }
                }
                if !link {
                    Section("Name") {
                        #if os(macOS)
                        TextField("Computer name", text: $name, prompt: Text("e.g. Home Mac"))
                            .labelsHidden().accessibilityIdentifier("Computer name")
                        #else
                        TextField("Computer name", text: $name, prompt: Text("e.g. Home Mac"), axis: .vertical)
                            .lineLimit(1...4)
                            .accessibilityLabel("Computer name").accessibilityIdentifier("Computer name")
                        #endif
                    }
                }
                Section {
                    TextField("Computer address", text: $host, prompt: Text("Hostname or IP address"))
                        #if os(iOS)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .keyboardType(.URL)
                        #endif
                        .accessibilityLabel("Computer address").accessibilityIdentifier(link ? "review-host" : "host")
                        .submitLabel(link ? .go : .next)
                        .onSubmit {
                            if link, let endpoint { connect(endpoint) }
                            else { editingUsername = true }
                        }
                } header: { Text("Computer address") } footer: {
                    if !host.isEmpty, case let .failure(error) = Endpoint.parse(host) {
                        ErrorNotice(report: AfarErrorReport(message: error.message, diagnostic: "COMPUTER-ADDRESS · Validating the computer address · \(error)"))
                    } else if replacingSession { Text("Connecting will end your current session.") }
                    else if original != nil && original?.endpoint != endpoint {
                        Text("Changing the address removes the saved password and trusted host key.")
                    } else { Text("Include a port if it differs from 5900.") }
                }
                if !link {
                    Section {
                        TextField("Username", text: $username, prompt: Text("Username (optional)"))
                            .textContentType(.username).focused($editingUsername)
                            .accessibilityLabel("Username, optional").accessibilityIdentifier("Username")
                            #if os(iOS)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            #endif
                        Toggle("Save password", isOn: $savesPassword)
                        if savesPassword {
                            SecureField("Password", text: $password,
                                        prompt: Text(keepsPassword ? "New password (optional)" : "Password"))
                                .textContentType(.password)
                                .accessibilityIdentifier("Password")
                        }
                    } header: { Text("Sign-in") } footer: {
                        if keepsPassword && !savesPassword { Text("Saving will remove the password from this device’s Keychain.") }
                        else if savesPassword { Text("Afar saves the password in this device’s Keychain.") }
                    }
                    .onChange(of: endpoint) { resetPasswordForScope() }
                    .onChange(of: account) { resetPasswordForScope() }
                    .onChange(of: savesPassword) { if !savesPassword { password = "" } }
                }
                if let error { Section { ErrorNotice(report: error) } }
                if link {
                    #if os(iOS)
                    Section {
                        Button("Connect") { if let endpoint { connect(endpoint) } }
                            .disabled(endpoint == nil).accessibilityIdentifier("review-connect")
                    }
                    #endif
                } else if original == nil {
                    Section {
                        Button("Save and Connect") { save(connectAfterSaving: true) }
                            .disabled(!canSave)
                    }
                } else {
                    Section {
                        Button("Forget Computer", role: .destructive) { forgetting = true }
                    }
                }
            }
            .navigationTitle(link ? "Open connection" : (original == nil ? "Add computer" : "Edit computer"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                #if os(macOS)
                if link {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Connect") { if let endpoint { connect(endpoint) } }
                            .disabled(endpoint == nil).accessibilityIdentifier("review-connect")
                    }
                }
                #endif
                if !link {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }.disabled(!canSave)
                    }
                }
            }
            .alert("Forget \(original?.title ?? "computer")?", isPresented: $forgetting) {
                Button("Cancel", role: .cancel) {}
                Button("Forget", role: .destructive) {
                    guard let original else { return }
                    do {
                        try library.forget(original)
                        dismiss()
                    } catch {
                        self.error = AfarErrorReport(message: error.localizedDescription,
                                                     diagnostic: "COMPUTER-FORGET · Removing saved computer · \(error)")
                    }
                }
            } message: { Text("Its saved password and trusted host key will be removed from this device.") }
        }
    }

    private func resetPasswordForScope() {
        password = ""
        if original != nil { savesPassword = keepsPassword }
    }

    private func save(connectAfterSaving: Bool = false) {
        guard canSave, let endpoint else { return }
        let replacement = savesPassword && !password.isEmpty ? password : nil
        let computer = (original ?? SavedComputer(endpoint: endpoint))
            .edited(name: name, endpoint: endpoint, username: account,
                    savesPassword: savesPassword, hasNewPassword: replacement != nil)
        do {
            try library.save(computer, replacing: original, password: replacement)
            dismiss()
            if connectAfterSaving { connect(endpoint) }
        } catch { self.error = AfarErrorReport(message: error.localizedDescription, diagnostic: "COMPUTER-SAVE · Updating saved computer · \(error)") }
    }
}
