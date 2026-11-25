import SwiftUI
import UIKit

enum BackgroundConnection: Int, CaseIterable {
    case keep = -1, immediately = 0, oneMinute = 60, fiveMinutes = 300
    var title: String {
        switch self {
        case .keep: "Keep connected"
        case .immediately: "Disconnect immediately"
        case .oneMinute: "Disconnect after 1 minute"
        case .fiveMinutes: "Disconnect after 5 minutes"
        }
    }
}

struct SettingsView: View {
    @AppStorage("backgroundConnection") private var backgroundConnection = BackgroundConnection.keep
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedName = UIApplication.shared.alternateIconName
    @State private var changingIcon = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Picker("When in background", selection: $backgroundConnection) {
                    ForEach(BackgroundConnection.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .accessibilityIdentifier("background-connection")
            } header: {
                Text("Connection")
            } footer: {
                Text("Keep connected lets Afar return to the same desktop while the connection is available.")
            }
            Section("App Icon") {
                ForEach(AppIcon.allCases, id: \.self) { icon in
                    let selected = selectedName == icon.alternateName
                    Button {
                        choose(icon)
                    } label: {
                        HStack(spacing: 14) {
                            Image("\(icon.rawValue)Preview")
                                .resizable()
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .accessibilityHidden(true)
                            Text(icon.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(changingIcon || !UIApplication.shared.supportsAlternateIcons)
                }
            }
        }
        .navigationTitle("Settings")
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { selectedName = UIApplication.shared.alternateIconName }
        }
        .alert("Couldn’t Change App Icon", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func choose(_ icon: AppIcon) {
        guard !changingIcon, selectedName != icon.alternateName else { return }
        changingIcon = true
        Task {
            defer { changingIcon = false }
            do {
                try await UIApplication.shared.setAlternateIconName(icon.alternateName)
            } catch {
                errorMessage = error.localizedDescription
            }
            selectedName = UIApplication.shared.alternateIconName
        }
    }
}
