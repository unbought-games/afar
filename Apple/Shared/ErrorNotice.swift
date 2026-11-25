import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Supply technical context at the failure site, before presenting the notice.
struct AfarErrorReport: Equatable {
    let message: String
    let diagnostic: String
    let createdAt = Date()

    var environment: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        return "Afar \(version) (\(build)) · \(ProcessInfo.processInfo.operatingSystemVersionString)\n\(createdAt.ISO8601Format())"
    }

    var text: String { [message, diagnostic, environment].joined(separator: "\n\n") }

    @MainActor func copy() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

struct ErrorNotice: View {
    let report: AfarErrorReport
    var title: String? = nil
    @State private var showingDetails = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
                Text(report.message).fixedSize(horizontal: false, vertical: true)
                Button { showingDetails = true } label: {
                    Text("Details").padding(.vertical, 5)
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Shows the diagnostic report.")
                .accessibilityIdentifier("error-details")
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.red.opacity(0.25))
                .allowsHitTesting(false)
        }
        .sheet(isPresented: $showingDetails) { ErrorDetailsView(report: report) }
    }
}

private struct ErrorDetailsView: View {
    let report: AfarErrorReport
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(report.message)
                    Text(report.diagnostic)
                        .font(.callout.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    Text(report.environment).font(.footnote).foregroundStyle(.secondary)
                    Button {
                        report.copy()
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy details", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Error details")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 320)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }
}
