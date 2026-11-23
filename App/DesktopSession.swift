import AfarCore
import CoreGraphics
import Observation
import RoyalVNCKit

/// The trackpad and toolbar can drive either session backend.
@MainActor
protocol DesktopSession: AnyObject {
    var pointer: CGPoint { get }
    var cursor: RemoteCursor? { get }
    var framebufferSize: CGSize { get }
    var heldModifiers: Set<Modifier> { get set }
    func takeFrame() -> CGImage?
    func movePointer(to point: CGPoint)
    func setButton(_ button: VNCMouseButton, isDown: Bool)
    func scroll(_ wheel: VNCMouseWheel, steps: Int)
    func send(_ stroke: KeyStroke)
    func type(_ text: String)
    func releaseInput()
    func disconnect()
}

extension DesktopSession {
    func toggle(_ modifier: Modifier) {
        heldModifiers.formSymmetricDifference([modifier])
    }

    func click(_ button: VNCMouseButton) {
        setButton(button, isDown: true)
        setButton(button, isDown: false)
    }

    func press(_ key: VNCKeyCode, modifiers: [Modifier] = []) {
        let all = Modifier.allCases.filter { heldModifiers.contains($0) || modifiers.contains($0) }
        heldModifiers = []
        for stroke in Keys.strokes(for: key, modifiers: all) { send(stroke) }
    }

    func type(_ text: String) {
        for key in Keys.keyCodes(forText: text) { press(key) }
    }
}

@MainActor
@Observable
final class RustDesktopSession: DesktopSession {
    private(set) var pointer = CGPoint.zero
    private(set) var framebufferSize = CGSize.zero
    var heldModifiers: Set<Modifier> = []
    var cursor: RemoteCursor? { nil }
    @ObservationIgnored private var frame: CGImage?
    @ObservationIgnored private var handle: OpaquePointer?
    private let finish: (String?) -> Void

    init(handle: OpaquePointer, finish: @escaping (String?) -> Void) {
        self.handle = handle
        self.finish = finish
    }

    func update(_ image: CGImage) {
        let size = CGSize(width: image.width, height: image.height)
        if size != framebufferSize {
            releaseInput()
            framebufferSize = size
            pointer = CGPoint(x: size.width / 2, y: size.height / 2)
        }
        frame = image
    }

    func takeFrame() -> CGImage? {
        defer { frame = nil }
        return frame
    }

    private var x: UInt16 { UInt16(clamping: Int(pointer.x.rounded())) }
    private var y: UInt16 { UInt16(clamping: Int(pointer.y.rounded())) }

    func movePointer(to point: CGPoint) {
        let nextX = UInt16(clamping: Int(point.x.rounded()))
        let nextY = UInt16(clamping: Int(point.y.rounded()))
        if submit({ afar_desktop_move($0, nextX, nextY) }) {
            pointer = point
        }
    }

    func setButton(_ button: VNCMouseButton, isDown: Bool) {
        let number: UInt8
        switch button {
        case .left: number = 1
        case .middle: number = 2
        case .right: number = 3
        @unknown default: return
        }
        submit { afar_desktop_button($0, x, y, number, isDown) }
    }

    func scroll(_ wheel: VNCMouseWheel, steps: Int) {
        let direction: Int
        switch wheel {
        case .up: direction = AFAR_WHEEL_UP
        case .down: direction = AFAR_WHEEL_DOWN
        case .left: direction = AFAR_WHEEL_LEFT
        case .right: direction = AFAR_WHEEL_RIGHT
        @unknown default: return
        }
        for _ in 0..<steps {
            submit { afar_desktop_scroll($0, x, y, UInt8(direction)) }
        }
    }

    func send(_ stroke: KeyStroke) {
        submit { afar_desktop_key($0, stroke.key.rawValue, stroke.isDown) }
    }

    func type(_ text: String) {
        for scalar in text.unicodeScalars {
            let keysym = afar_text_keysym(scalar.value)
            if keysym != 0 { press(VNCKeyCode(keysym)) }
        }
    }

    func releaseInput() {
        heldModifiers = []
        if let handle { _ = afar_desktop_release(handle) }
    }

    func detach() {
        releaseInput()
        handle = nil
    }

    func disconnect() {
        detach()
        finish(nil)
    }

    @discardableResult
    private func submit(_ action: (OpaquePointer) -> Bool) -> Bool {
        guard let handle else { return false }
        if !action(handle) {
            // The worker can pause or close between two UI polls. Its status
            // owns the warning, recovery and disconnect reason in that case.
            let state = afar_watch_status(handle, nil, 0)
            guard state == AFAR_LIVE else { return false }
            detach()
            finish("Remote input stopped. Reconnect to continue.")
            return false
        }
        return true
    }
}
