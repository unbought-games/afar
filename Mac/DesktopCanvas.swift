import AfarCore
import AppKit
import SwiftUI

struct DesktopCanvas: NSViewRepresentable {
    let image: DesktopFrame
    let cursor: DesktopCursor?
    let connection: RustDesktopConnection
    let interactive: Bool

    func makeNSView(context: Context) -> DesktopView {
        let view = DesktopView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Remote desktop")
        return view
    }

    func updateNSView(_ view: DesktopView, context: Context) {
        view.connection = connection
        view.interactive = interactive
        view.cursor = cursor
        view.display(image)
    }
}

final class DesktopView: NSView {
    weak var connection: RustDesktopConnection?
    var interactive = false {
        didSet {
            guard oldValue != interactive else { return }
            if !interactive { releaseInput() }
            window?.invalidateCursorRects(for: self)
        }
    }

    var cursor: DesktopCursor? {
        didSet { if oldValue !== cursor { window?.invalidateCursorRects(for: self) } }
    }

    private static let transparentCursor = NSCursor(
        image: NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true },
        hotSpot: .zero
    )

    private var token: UInt64 = 0
    private var image: CGImage?
    private var accessibleSize = CGSize.zero
    private var keys: [UInt16: UInt32] = [:]
    private var modifiers: NSEvent.ModifierFlags = []
    private var heldButtons: Set<UInt8> = []
    private var wheelRemainder = CGPoint.zero
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { interactive }

    func display(_ next: DesktopFrame) {
        let frame = next.image
        token = next.token
        guard image !== frame else { return }
        let sizeChanged = image?.width != frame.width || image?.height != frame.height
        if sizeChanged {
            if image != nil { releaseInput() }
            zoom = 1
        }
        image = frame
        if sizeChanged { window?.invalidateCursorRects(for: self) }
        needsDisplay = true
    }

    private var zoom: CGFloat = 1
    private var focus = CGPoint.zero

    private var desktopRect: CGRect {
        guard let image else { return .zero }
        return Viewport(content: CGSize(width: image.width, height: image.height), bounds: bounds.size,
                        zoom: zoom, pointer: focus).contentFrame
    }

    override func magnify(with event: NSEvent) {
        let rect = desktopRect
        guard let image, rect.width > 0, rect.height > 0 else { return }
        if event.phase == .began {
            let point = convert(event.locationInWindow, from: nil)
            focus = CGPoint(x: (point.x - rect.minX) * CGFloat(image.width) / rect.width,
                            y: (point.y - rect.minY) * CGFloat(image.height) / rect.height)
        }
        zoom = Viewport.clampedZoom(zoom * (1 + event.magnification))
        if desktopRect != rect { window?.invalidateCursorRects(for: self) }
        needsDisplay = true
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard interactive, let window else { return }
        // The framebuffer extends under the native toolbar in the titleless window.
        let content = convert(window.contentLayoutRect, from: nil)
        let rect = visibleRect.intersection(desktopRect).intersection(content)
        if !rect.isEmpty {
            addCursorRect(rect, cursor: desktopCursor)
        }
    }

    private var desktopCursor: NSCursor {
        guard let cursor, !cursor.hidden else { return Self.transparentCursor }
        guard let shape = cursor.image, let image else { return .arrow }
        let scale = desktopRect.width / CGFloat(image.width)
        let size = CGSize(width: CGFloat(shape.width) * scale, height: CGFloat(shape.height) * scale)
        let hotspot = CGPoint(x: cursor.hotspot.x * scale, y: cursor.hotspot.y * scale)
        return NSCursor(image: NSImage(cgImage: shape, size: size), hotSpot: hotspot)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        guard let image else { return }
        NSImage(cgImage: image, size: .zero).draw(in: desktopRect, from: .zero, operation: .copy,
                                                  fraction: 1, respectFlipped: true, hints: nil)
        let size = CGSize(width: image.width, height: image.height)
        if window?.isVisible == true, connection?.presented(token) == true, size != accessibleSize {
            accessibleSize = size
            setAccessibilityValue("\(image.width) × \(image.height)")
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            releaseInput()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(releaseInput),
                                               name: NSWindow.didResignKeyNotification, object: window)
        if interactive { window.makeFirstResponder(self) }
    }

    override func resignFirstResponder() -> Bool {
        releaseInput()
        return super.resignFirstResponder()
    }

    @objc private func releaseInput() {
        connection?.releaseInput()
        keys.removeAll()
        heldButtons.removeAll()
        modifiers = []
        wheelRemainder = .zero
    }

    private func send(_ event: (OpaquePointer) -> Bool) {
        guard interactive else { return }
        connection?.send(event)
    }

    // AppKit reports points with a top-left origin in this view. The remote
    // protocol expects framebuffer pixels, independent of the backing scale.
    private func position(_ event: NSEvent, clamp: Bool = false) -> (UInt16, UInt16)? {
        guard interactive, let image else { return nil }
        let rect = desktopRect
        let point = convert(event.locationInWindow, from: nil)
        guard rect.width > 0, rect.height > 0, clamp || rect.contains(point) else { return nil }
        let x = (point.x - rect.minX) * CGFloat(image.width) / rect.width
        let y = (point.y - rect.minY) * CGFloat(image.height) / rect.height
        return (UInt16(max(0, min(x, CGFloat(image.width - 1)))), UInt16(max(0, min(y, CGFloat(image.height - 1)))))
    }

    override func mouseMoved(with event: NSEvent) {
        guard let (x, y) = position(event, clamp: !heldButtons.isEmpty) else { return }
        send { afar_desktop_move($0, x, y) }
    }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    private func button(_ event: NSEvent, _ number: UInt8, down: Bool) {
        guard down || heldButtons.contains(number),
              let (x, y) = position(event, clamp: !down) else { return }
        if down {
            window?.makeFirstResponder(self)
            syncModifiers(event.modifierFlags)
            heldButtons.insert(number)
        } else {
            heldButtons.remove(number)
        }
        send { afar_desktop_button($0, x, y, number, down) }
    }
    override func mouseDown(with event: NSEvent) { button(event, 1, down: true) }
    override func mouseUp(with event: NSEvent) { button(event, 1, down: false) }
    override func rightMouseDown(with event: NSEvent) { button(event, 3, down: true) }
    override func rightMouseUp(with event: NSEvent) { button(event, 3, down: false) }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { button(event, 2, down: true) }
    }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { button(event, 2, down: false) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let (x, y) = position(event) else { return }
        if event.phase == .began { wheelRemainder = .zero }
        let divisor: CGFloat = event.hasPreciseScrollingDeltas ? DesktopSession.pointsPerWheelStep : 1
        wheelRemainder.x += event.scrollingDeltaX / divisor
        wheelRemainder.y += event.scrollingDeltaY / divisor
        func scroll(_ delta: CGFloat, positive: Int, negative: Int) -> CGFloat {
            let steps = Int(delta)
            for _ in 0..<min(abs(steps), 16) {
                send { afar_desktop_scroll($0, x, y, UInt8(steps > 0 ? positive : negative)) }
            }
            return delta - CGFloat(steps)
        }
        wheelRemainder.x = scroll(wheelRemainder.x, positive: AFAR_WHEEL_LEFT, negative: AFAR_WHEEL_RIGHT)
        wheelRemainder.y = scroll(wheelRemainder.y, positive: AFAR_WHEEL_UP, negative: AFAR_WHEEL_DOWN)
    }

    private func syncModifiers(_ flags: NSEvent.ModifierFlags) {
        guard interactive else { return }
        let mapping: [(NSEvent.ModifierFlags, UInt32)] = [
            (.shift, 0xffe1), (.control, 0xffe3), (.option, 0xffe9), (.command, 0xffeb)
        ]
        for (flag, key) in mapping where flags.contains(flag) != modifiers.contains(flag) {
            send { afar_desktop_key($0, key, flags.contains(flag)) }
        }
        modifiers = flags
    }

    override func flagsChanged(with event: NSEvent) { syncModifiers(event.modifierFlags) }

    override func keyDown(with event: NSEvent) {
        guard interactive, let key = keys[event.keyCode] ?? Self.keysym(event) else { return }
        syncModifiers(event.modifierFlags)
        keys[event.keyCode] = key
        send { afar_desktop_key($0, key, true) }
    }

    override func keyUp(with event: NSEvent) {
        guard let key = keys.removeValue(forKey: event.keyCode) else { return }
        send { afar_desktop_key($0, key, false) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard interactive, window?.firstResponder === self, event.modifierFlags.contains(.command),
              let key = Self.keysym(event), !["q", "w"].contains(event.charactersIgnoringModifiers?.lowercased() ?? "")
        else { return super.performKeyEquivalent(with: event) }
        syncModifiers(event.modifierFlags)
        send { afar_desktop_key($0, key, true) }
        send { afar_desktop_key($0, key, false) }
        return true
    }

    private static func keysym(_ event: NSEvent) -> UInt32? {
        // Non-printing macOS virtual key codes to X11 keysyms.
        switch event.keyCode {
        case 36, 76: return 0xff0d
        case 48: return 0xff09
        case 51: return 0xff08
        case 53: return 0xff1b
        case 115: return 0xff50
        case 123: return 0xff51
        case 126: return 0xff52
        case 124: return 0xff53
        case 125: return 0xff54
        case 116: return 0xff55
        case 121: return 0xff56
        case 119: return 0xff57
        case 117: return 0xffff
        default:
            guard let text = event.charactersIgnoringModifiers, text.unicodeScalars.count == 1,
                  let scalar = text.unicodeScalars.first else { return nil }
            if (0xf704...0xf726).contains(scalar.value) { return 0xffbe + scalar.value - 0xf704 }
            guard !(0xf700...0xf8ff).contains(scalar.value) else { return nil }
            let key = afar_text_keysym(scalar.value)
            return key == 0 ? nil : key
        }
    }
}
