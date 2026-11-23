import SwiftUI

struct ConnectView: View {
    let failure: String?
    let reviewingLink: Bool
    let replacingSession: Bool
    let onConnect: (Endpoint, Credentials) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var host: String
    @State private var username: String
    @State private var password = ""
    @State private var passwordKey: CredentialKey?

    init(failure: String? = nil, destination: Endpoint? = nil, replacingSession: Bool = false,
         onConnect: @escaping (Endpoint, Credentials) -> Void) {
        self.failure = failure
        reviewingLink = destination != nil
        self.replacingSession = replacingSession
        self.onConnect = onConnect
        // Older versions persisted the raw field. Only restore a valid endpoint.
        let previous = UserDefaults.standard.string(forKey: "host").flatMap(Endpoint.init)
        _host = State(initialValue: (destination ?? previous)?.address ?? "")
        _username = State(initialValue: UserDefaults.standard.string(forKey: "username") ?? "")
    }

    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let parsed = Endpoint.parse(host)
        let endpoint = try? parsed.get()
        let key = CredentialKey(endpoint: endpoint, account: account)
        return NavigationStack {
            Form {
                Section {
                    TextField("Host", text: $host, prompt: Text("host or vnc://host:port"))
                        .accessibilityIdentifier(reviewingLink ? "review-host" : "host")
                        .keyboardType(.URL)
                        .textContentType(.URL)
                    TextField("Username", text: $username, prompt: Text("Username (Mac hosts)"))
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .accessibilityIdentifier(reviewingLink ? "review-password" : "password")
                        .textContentType(.password)
                } footer: {
                    if !host.isEmpty, case let .failure(error) = parsed {
                        Text(error.message).foregroundStyle(.red)
                    } else if let failure {
                        Text(failure).foregroundStyle(.red)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Section {
                    Button(replacingSession ? "Disconnect and Connect" : "Connect", action: connect)
                        .accessibilityIdentifier(reviewingLink ? "review-connect" : "connect")
                        .disabled(endpoint == nil)
                }
            }
            .onSubmit(connect)
            .onChange(of: key, initial: true) {
                password = key.savedPassword
                passwordKey = key
            }
            .navigationTitle(reviewingLink ? "Review Connection" : "Afar")
            .toolbar {
                if reviewingLink {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            SettingsView()
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                    }
                }
            }
        }
    }

    private struct CredentialKey: Equatable {
        let endpoint: Endpoint?
        let account: String

        var savedPassword: String {
            endpoint.flatMap { SavedPassword.load(for: $0, username: account) } ?? ""
        }
    }

    private func connect() {
        guard let endpoint = Endpoint(host) else { return }
        let key = CredentialKey(endpoint: endpoint, account: account)
        UserDefaults.standard.set(endpoint.address, forKey: "host")
        UserDefaults.standard.set(account, forKey: "username")
        onConnect(endpoint, Credentials(username: account, password: key == passwordKey ? password : key.savedPassword))
    }
}
