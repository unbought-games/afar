import SwiftUI

struct ConnectView: View {
    @EnvironmentObject private var library: ComputerLibrary
    let failure: String?
    let add: () -> Void
    let edit: (SavedComputer) -> Void
    let connect: (SavedComputer) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Computers")
                        .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.primary)
                    }
                    if library.computers.isEmpty {
                        VStack(spacing: 16) {
                            HorizonComputer(width: 104)
                                .padding(.bottom, 6)
                            Text("Add your first computer")
                                .font(.title2.bold())
                            Text("Use the address of a Mac or PC with screen sharing turned on.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: 360)
                            addButton.padding(.top, 4)
                        }
                        .multilineTextAlignment(.center)
                        .padding(28)
                        .frame(maxWidth: .infinity)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(library.computers) { computer in
                                if computer.id != library.computers.first?.id {
                                    Divider().padding(.leading, 18)
                                }
                                HStack(spacing: 0) {
                                    Button { connect(computer) } label: {
                                        HStack(spacing: 14) {
                                            Image(systemName: "desktopcomputer")
                                                .font(.title3.weight(.medium)).foregroundStyle(.secondary)
                                                .frame(width: 42, height: 42)
                                                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(computer.title).font(.headline)
                                                if computer.title != computer.endpoint.address {
                                                    Text(computer.endpoint.address)
                                                        .font(.subheadline).foregroundStyle(.secondary)
                                                }
                                            }
                                            .multilineTextAlignment(.leading)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.vertical, 16)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(computer.title)
                                    .accessibilityValue(computer.title == computer.endpoint.address ? "" : computer.endpoint.address)
                                    .accessibilityHint("Connects to this computer.")
                                    Button { edit(computer) } label: {
                                        Image(systemName: "pencil.circle").font(.title3)
                                            .frame(width: 44, height: 44)
                                    }
                                    .accessibilityLabel("Edit \(computer.title)")
                                }
                                .padding(.leading, 16).padding(.trailing, 6)
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                        addButton
                    }
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, 20).padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        Image("\(AppIcon.current.rawValue)Preview")
                            .resizable().frame(width: 26, height: 26)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        Text("Afar").font(.headline)
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("Afar")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { SettingsView() } label: { Label("Settings", systemImage: "gearshape") }
                }
            }
        }
    }

    private var addButton: some View {
        Button(action: add) { Label("Add Computer", systemImage: "plus") }
            .buttonStyle(.borderedProminent).controlSize(.large)
    }
}

/// Use the horizon from the selected app icon as the screen of the empty-state Mac.
private struct HorizonComputer: View {
    let width: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Image("\(AppIcon.current.rawValue)Preview").resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: width * 0.64).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(3).background(.primary, in: RoundedRectangle(cornerRadius: 11))
            Rectangle().frame(width: width * 0.1, height: 8)
            Capsule().frame(width: width * 0.36, height: 3)
        }
        .foregroundStyle(.primary).accessibilityHidden(true)
    }
}
