import AfarCore

/// X11 keysyms used by screen sharing servers.
struct KeySym: Equatable, Sendable {
    let rawValue: UInt32
    init(_ value: UInt32) { rawValue = value }

    static let delete = Self(0xff08), tab = Self(0xff09), enter = Self(0xff0d)
    static let escape = Self(0xff1b), forwardDelete = Self(0xffff)
    static let leftArrow = Self(0xff51), upArrow = Self(0xff52)
    static let rightArrow = Self(0xff53), downArrow = Self(0xff54)
    static let shift = Self(0xffe1), control = Self(0xffe3)
    static let option = Self(0xffe9), command = Self(0xffeb)
    static let space = Self(0x20)

    static func ascii(_ character: Unicode.Scalar) -> Self { Self(character.value) }
}

enum Modifier: CaseIterable, Sendable {
    case control, option, command, shift

    var keyCode: KeySym {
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
    let key: KeySym
    let isDown: Bool
}

struct Hotkey: Identifiable {
    let name: String
    let modifiers: [Modifier]
    let key: KeySym
    let keyLabel: String

    var id: String { name }
    var label: String { modifiers.map(\.symbol).joined() + keyLabel }

    @MainActor static let common: [Hotkey] = [
        Hotkey(name: "Copy", modifiers: [.command], key: .ascii("c"), keyLabel: "C"),
        Hotkey(name: "Paste", modifiers: [.command], key: .ascii("v"), keyLabel: "V"),
        Hotkey(name: "Select All", modifiers: [.command], key: .ascii("a"), keyLabel: "A"),
        Hotkey(name: "Undo", modifiers: [.command], key: .ascii("z"), keyLabel: "Z"),
        Hotkey(name: "Spotlight", modifiers: [.command], key: .space, keyLabel: "Space"),
        Hotkey(name: "Switch App", modifiers: [.command], key: .tab, keyLabel: "⇥"),
        Hotkey(name: "Close Window", modifiers: [.command], key: .ascii("w"), keyLabel: "W"),
        Hotkey(name: "Quit App", modifiers: [.command], key: .ascii("q"), keyLabel: "Q"),
        Hotkey(name: "Mission Control", modifiers: [.control], key: .upArrow, keyLabel: "↑"),
        Hotkey(name: "Ctrl-Alt-Del", modifiers: [.control, .option], key: .forwardDelete, keyLabel: "⌦"),
    ]
}

enum Keys {
    /// Modifiers go down in order, the key is tapped, then modifiers come up in reverse.
    static func strokes(for key: KeySym, modifiers: [Modifier]) -> [KeyStroke] {
        modifiers.map { KeyStroke(key: $0.keyCode, isDown: true) }
            + [KeyStroke(key: key, isDown: true), KeyStroke(key: key, isDown: false)]
            + modifiers.reversed().map { KeyStroke(key: $0.keyCode, isDown: false) }
    }

    static func keyCodes(forText text: String) -> [KeySym] {
        text.unicodeScalars.compactMap {
            let value = afar_text_keysym($0.value)
            return value == 0 ? nil : KeySym(value)
        }
    }
}
