import RoyalVNCKit

enum Modifier: CaseIterable, Sendable {
    case control, option, command, shift

    var keyCode: VNCKeyCode {
        switch self {
        case .control: .control
        case .option: .option
        case .command: .command
        case .shift: .shift
        }
    }

    var name: String {
        switch self {
        case .control: "Control"
        case .option: "Option"
        case .command: "Command"
        case .shift: "Shift"
        }
    }

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .command: "⌘"
        case .shift: "⇧"
        }
    }
}

struct KeyStroke: Equatable {
    let key: VNCKeyCode
    let isDown: Bool
}

struct Hotkey: Identifiable {
    let name: String
    let modifiers: [Modifier]
    let key: VNCKeyCode
    let keyLabel: String

    var id: String { name }
    var label: String { modifiers.map(\.symbol).joined() + keyLabel }

    @MainActor static let common: [Hotkey] = [
        Hotkey(name: "Copy", modifiers: [.command], key: .character("c"), keyLabel: "C"),
        Hotkey(name: "Paste", modifiers: [.command], key: .character("v"), keyLabel: "V"),
        Hotkey(name: "Select All", modifiers: [.command], key: .character("a"), keyLabel: "A"),
        Hotkey(name: "Undo", modifiers: [.command], key: .character("z"), keyLabel: "Z"),
        Hotkey(name: "Spotlight", modifiers: [.command], key: .space, keyLabel: "Space"),
        Hotkey(name: "Switch App", modifiers: [.command], key: .tab, keyLabel: "⇥"),
        Hotkey(name: "Close Window", modifiers: [.command], key: .character("w"), keyLabel: "W"),
        Hotkey(name: "Quit App", modifiers: [.command], key: .character("q"), keyLabel: "Q"),
        Hotkey(name: "Mission Control", modifiers: [.control], key: .upArrow, keyLabel: "↑"),
        Hotkey(name: "Ctrl-Alt-Del", modifiers: [.control, .option], key: .forwardDelete, keyLabel: "⌦"),
    ]
}

extension VNCKeyCode {
    static func character(_ character: Character) -> VNCKeyCode {
        withCharacter(character).first ?? .space
    }
}

enum Keys {
    /// Modifiers go down in order, the key is tapped, then modifiers come up in reverse.
    static func strokes(for key: VNCKeyCode, modifiers: [Modifier]) -> [KeyStroke] {
        modifiers.map { KeyStroke(key: $0.keyCode, isDown: true) }
            + [KeyStroke(key: key, isDown: true), KeyStroke(key: key, isDown: false)]
            + modifiers.reversed().map { KeyStroke(key: $0.keyCode, isDown: false) }
    }

    static func keyCodes(forText text: String) -> [VNCKeyCode] {
        text.flatMap { character -> [VNCKeyCode] in
            switch character {
            case "\n", "\r": [.return]
            case "\t": [.tab]
            default: VNCKeyCode.withCharacter(character)
            }
        }
    }
}
