import SwiftUI

struct ConnectView: View {
    let failure: String?
    let reviewingLink: Bool
    let replacingSession: Bool
    let onConnect: (Endpoint) -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismiss) private var dismiss
    @State private var host: String
    @State private var edited = false

    init(failure: String? = nil, destination: Endpoint? = nil, replacingSession: Bool = false,
         onConnect: @escaping (Endpoint) -> Void) {
        self.failure = failure
        reviewingLink = destination != nil
        self.replacingSession = replacingSession
        self.onConnect = onConnect
        let previous = UserDefaults.standard.string(forKey: "host").flatMap(Endpoint.init)
        _host = State(initialValue: (destination ?? previous)?.address ?? "")
    }

    var body: some View {
        let parsed = Endpoint.parse(host)
        let endpoint = try? parsed.get()
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image("\(AppIcon.current.rawValue)Preview")
                            .resizable()
                            .frame(width: 60, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .accessibilityHidden(true)
                            .padding(.bottom, 6)
                        Text(reviewingLink ? "Open connection" : "Connect to a computer")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text(replacingSession ? "Connecting will end your current session." :
                                "Enter the address of a computer with screen sharing enabled.")
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Computer address").font(.subheadline.weight(.semibold))
                        TextField("Computer address", text: $host, prompt: Text("Hostname or IP address"))
                            .accessibilityIdentifier(reviewingLink ? "review-host" : "host")
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit { if let endpoint { onConnect(endpoint) } }
                            .onChange(of: host) { edited = true }
                            .padding(14)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                        if !host.isEmpty, case let .failure(error) = parsed {
                            Text(error.message).font(.footnote).foregroundStyle(.red)
                        } else if let failure, !edited {
                            Text(failure).font(.callout).foregroundStyle(.red)
                        }
                    }
                    Button {
                        if let endpoint { onConnect(endpoint) }
                    } label: {
                        Text("Connect").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier(reviewingLink ? "review-connect" : "connect")
                    .disabled(endpoint == nil)
                }
                .frame(maxWidth: 440)
                .padding(24)
                .padding(.top, horizontalSizeClass == .regular && verticalSizeClass == .regular ? 64 : 0)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Afar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if reviewingLink {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { SettingsView() } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                    }
                }
            }
        }
    }
}
