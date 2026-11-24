import Testing
@testable import VNC

struct KeysTests {
    @Test func modifiersWrapTheKey() {
        let strokes = Keys.strokes(for: .forwardDelete, modifiers: [.control, .option])
        #expect(strokes == [
            KeyStroke(key: .control, isDown: true),
            KeyStroke(key: .option, isDown: true),
            KeyStroke(key: .forwardDelete, isDown: true),
            KeyStroke(key: .forwardDelete, isDown: false),
            KeyStroke(key: .option, isDown: false),
            KeyStroke(key: .control, isDown: false),
        ])
    }

    @Test func textMapsToKeysyms() {
        #expect(Keys.keyCodes(forText: "aB1\n\t") == [
            KeySym(0x61), KeySym(0x42), KeySym(0x31), .enter, .tab,
        ])
    }

    @Test func nonASCIIUsesUnicodeScalars() {
        #expect(Keys.keyCodes(forText: "é") == [KeySym(0xE9)])
    }
}
