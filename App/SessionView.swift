import RoyalVNCKit
import SwiftUI

struct SessionView: View {
    let session: VNCSession
    @State private var showsKeyboard = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RemoteScreen(session: session, showsKeyboard: showsKeyboard)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            KeyBar(session: session, showsKeyboard: $showsKeyboard)
        }
    }
}

private struct KeyBar: View {
    let session: VNCSession
    @Binding var showsKeyboard: Bool

    private static let keys: [(label: String, name: String, key: VNCKeyCode)] = [
        ("esc", "Escape", .escape),
        ("⇥", "Tab", .tab),
        ("←", "Left", .leftArrow),
        ("↓", "Down", .downArrow),
        ("↑", "Up", .upArrow),
        ("→", "Right", .rightArrow),
        ("⌦", "Forward Delete", .forwardDelete),
    ]

    var body: some View {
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
                        Toggle(modifier.symbol, isOn: Binding(
                            get: { session.heldModifiers.contains(modifier) },
                            set: { _ in session.toggle(modifier) }
                        ))
                        .toggleStyle(.button)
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
                    Button {
                        session.press(hotkey.key, modifiers: hotkey.modifiers)
                    } label: {
                        Text(hotkey.name)
                        Text(hotkey.label)
                    }
                }
                Divider()
                Button("Disconnect", systemImage: "xmark.circle", role: .destructive) {
                    session.disconnect()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Hotkeys")
        }
        .buttonStyle(.bordered)
        .font(.body.monospaced())
        .padding(.horizontal)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
