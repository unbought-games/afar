import RoyalVNCKit
import SwiftUI

struct SessionView: View {
    let session: any DesktopSession
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @State private var showsKeyboard = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RemoteScreen(session: session, showsKeyboard: showsKeyboard)
        }
        .onChange(of: phase) { if phase != .active { session.releaseInput() } }
        .onChange(of: enabled) {
            if !enabled {
                showsKeyboard = false
                session.releaseInput()
            }
        }
        .onDisappear { session.releaseInput() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            KeyBar(session: session, showsKeyboard: $showsKeyboard)
        }
    }
}

private struct KeyBar: View {
    let session: any DesktopSession
    @Binding var showsKeyboard: Bool

    private static let keys: [(label: String, name: String, key: VNCKeyCode)] = [
        ("esc", "Escape", .escape),
        ("⇥", "Tab", .tab),
        ("↵", "Return", .return),
        ("←", "Left", .leftArrow),
        ("↓", "Down", .downArrow),
        ("↑", "Up", .upArrow),
        ("→", "Right", .rightArrow),
        ("⌦", "Forward Delete", .forwardDelete),
    ]

    var body: some View {
        let heldModifiers = session.heldModifiers

        HStack(spacing: 8) {
            Button {
                showsKeyboard.toggle()
            } label: {
                Image(systemName: showsKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
            }
            .accessibilityLabel(showsKeyboard ? "Hide Keyboard" : "Show Keyboard")

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Modifier.allCases, id: \.self) { modifier in
                        ModifierKey(modifier: modifier, isHeld: heldModifiers.contains(modifier)) {
                            session.toggle(modifier)
                        }
                    }
                    ForEach(Self.keys, id: \.name) { item in
                        Button(item.label) { session.press(item.key) }
                            .accessibilityLabel(item.name)
                    }
                }
            }
            .scrollIndicators(.hidden)

            Menu {
                ForEach(Hotkey.common) { hotkey in
                    Button("\(hotkey.name)  \(hotkey.label)") {
                        session.press(hotkey.key, modifiers: hotkey.modifiers)
                    }
                }
                Divider()
                Button("Disconnect", systemImage: "xmark.circle", role: .destructive) {
                    session.disconnect()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuOrder(.fixed)
            .accessibilityLabel("Hotkeys")
        }
        .buttonStyle(.bordered)
        .font(.body.monospaced())
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

private struct ModifierKey: View {
    let modifier: Modifier
    let isHeld: Bool
    let action: () -> Void

    var body: some View {
        if isHeld {
            button.buttonStyle(.borderedProminent)
        } else {
            button
        }
    }

    private var button: some View {
        Button(modifier.symbol, action: action)
            .accessibilityLabel(modifier.name)
            .accessibilityAddTraits(isHeld ? .isSelected : [])
    }
}
