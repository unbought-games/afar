import AfarCore
import CoreGraphics
import Observation

enum MouseButton: UInt8 { case left = 1, right = 3 }
enum ScrollDirection { case up, down, left, right }

@MainActor
@Observable
final class DesktopSession {
    static let pointsPerWheelStep: CGFloat = 2

    private(set) var pointer = CGPoint.zero
    private(set) var framebufferSize = CGSize.zero
    var heldModifiers: Set<Modifier> = []
    #if os(iOS)
    // UIKit samples frames at the display link's cadence.
    @ObservationIgnored private(set) var frame: DesktopFrame?
    #else
    private(set) var frame: DesktopFrame?
    #endif
    @ObservationIgnored private(set) var connection: RustDesktopConnection?
    let control: Bool
    private let finish: (AfarErrorReport?) -> Void

    init(connection: RustDesktopConnection, control: Bool, finish: @escaping (AfarErrorReport?) -> Void) {
        self.connection = connection
        self.control = control
        self.finish = finish
    }

    func update(_ next: DesktopFrame) {
        let image = next.image
        let size = CGSize(width: image.width, height: image.height)
        if size != framebufferSize {
            releaseInput()
            framebufferSize = size
            pointer = CGPoint(x: size.width / 2, y: size.height / 2)
        }
        frame = next
    }

    private var pendingSize: Task<Void, Never>?
    private var preference: DisplayPreference?

    func layout(size: CGSize, scale: CGFloat) {
        guard let next = DisplayPreference(size: size, scale: scale), next != preference else { return }
        let initial = preference == nil
        preference = next
        pendingSize?.cancel()
        if initial {
            connection?.prefer(next)
        } else {
            pendingSize = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                self?.connection?.prefer(next)
            }
        }
    }

    func presented(_ token: UInt64) -> Bool { connection?.presented(token) ?? false }
    func interrupted() {
        frame = nil
        heldModifiers = []
    }

    private var x: UInt16 { UInt16(clamping: Int(pointer.x.rounded())) }
    private var y: UInt16 { UInt16(clamping: Int(pointer.y.rounded())) }

    func movePointer(to point: CGPoint) {
        let nextX = UInt16(clamping: Int(point.x.rounded()))
        let nextY = UInt16(clamping: Int(point.y.rounded()))
        if !control || submit({ afar_desktop_move($0, nextX, nextY) }) {
            pointer = point
        }
    }

    func click(_ button: MouseButton) {
        setButton(button, isDown: true)
        setButton(button, isDown: false)
    }

    func setButton(_ button: MouseButton, isDown: Bool) {
        submit { afar_desktop_button($0, x, y, button.rawValue, isDown) }
    }

    func scroll(_ wheel: ScrollDirection, steps: Int) {
        let direction: Int
        switch wheel {
        case .up: direction = AFAR_WHEEL_UP
        case .down: direction = AFAR_WHEEL_DOWN
        case .left: direction = AFAR_WHEEL_LEFT
        case .right: direction = AFAR_WHEEL_RIGHT
        }
        for _ in 0..<steps {
            submit { afar_desktop_scroll($0, x, y, UInt8(direction)) }
        }
    }

    func toggle(_ modifier: Modifier) {
        heldModifiers.formSymmetricDifference([modifier])
    }

    func press(_ key: KeySym, modifiers: [Modifier] = []) {
        let all = Modifier.allCases.filter { heldModifiers.contains($0) || modifiers.contains($0) }
        heldModifiers = []
        for stroke in Keys.strokes(for: key, modifiers: all) {
            submit { afar_desktop_key($0, stroke.key.rawValue, stroke.isDown) }
        }
    }

    func type(_ text: String) {
        for key in Keys.keyCodes(forText: text) { press(key) }
    }

    func releaseInput() {
        heldModifiers = []
        connection?.releaseInput()
    }

    func detach() {
        releaseInput()
        pendingSize?.cancel()
        connection = nil
    }

    func disconnect() {
        detach()
        finish(nil)
    }

    @discardableResult
    private func submit(_ action: (OpaquePointer) -> Bool) -> Bool {
        connection?.send(action) ?? false
    }
}
