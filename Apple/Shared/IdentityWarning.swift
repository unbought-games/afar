import SwiftUI

struct IdentityWarning: View {
    let computer: SavedComputer
    let pinned: String
    let fingerprint: String?
    let cancel: () -> Void
    let replaceKey: () -> Void
    @State private var reviewingChange = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.largeTitle).foregroundStyle(.orange).accessibilityHidden(true)
                    Text(fingerprint == nil ? "Identity unavailable" : "Host key changed")
                        .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(computer.title).font(.headline)
                        Text(computer.endpoint.address).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(fingerprint == nil
                         ? "This computer previously provided a host key. Afar stopped before sign-in. Check its screen sharing settings and try again."
                         : "A different key appeared at this address. Afar stopped before sign-in. Check the new key with the computer’s owner.")
                    VStack(alignment: .leading, spacing: 12) {
                        HostKeyView(title: "Trusted key", key: pinned)
                        if let fingerprint {
                            Divider()
                            HostKeyView(title: "New key", key: fingerprint)
                        }
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    #if os(macOS)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                    #else
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    #endif
                    Button(action: cancel) { Text("Cancel Connection").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                    if fingerprint != nil {
                        Button("Replace Trusted Key…") { reviewingChange = true }
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(24).frame(maxWidth: 520).frame(maxWidth: .infinity)
            }
            #if os(iOS)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Verify computer").navigationBarTitleDisplayMode(.inline)
            #endif
            .alert("Trust the new host key?", isPresented: $reviewingChange) {
                Button("Cancel", role: .cancel) {}
                Button("Replace Key", role: .destructive) { replaceKey() }
            } message: {
                Text("Only continue if you verified the new key. The saved password will be removed and you’ll sign in again.")
            }
        }
    }
}

struct HostKeyView: View {
    let title: String
    let key: String

    var body: some View {
        let hex = key.replacingOccurrences(of: "SHA-256 ", with: "")
        let groups = stride(from: 0, to: hex.count, by: 8).map {
            String(hex.dropFirst($0).prefix(8))
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(title + " · SHA-256").font(.subheadline.weight(.semibold))
            Text(groups.joined(separator: " ")).font(.footnote.monospaced())
                .foregroundStyle(.secondary).textSelection(.enabled)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title).accessibilityValue(key)
    }
}
