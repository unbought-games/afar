import SwiftUI

struct ConnectView: View {
    let failure: String?
    let onConnect: (Endpoint, Credentials) -> Void

    @AppStorage("host") private var host = ""
    @AppStorage("username") private var username = ""
    @State private var password = ""

    private var endpoint: Endpoint? { Endpoint(host) }
    private var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Host", text: $host, prompt: Text("host or vnc://host:port"))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                    TextField("Username", text: $username, prompt: Text("Username (Mac hosts)"))
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } footer: {
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Section {
                    Button("Connect", action: connect)
                        .disabled(endpoint == nil)
                }
            }
            .onSubmit(connect)
            .onChange(of: [host, username], initial: true, loadSavedPassword)
            .navigationTitle("Afar")
            .toolbar {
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

    /// Only fills an empty field, so it never replaces what was typed.
    private func loadSavedPassword() {
        guard password.isEmpty, let endpoint, let saved = SavedPassword.load(for: endpoint, username: account) else { return }
        password = saved
    }

    private func connect() {
        guard let endpoint else { return }
        onConnect(endpoint, Credentials(username: account, password: password))
    }
}
