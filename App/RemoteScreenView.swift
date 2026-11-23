import SwiftUI
import UIKit
import RoyalVNCKit

struct RemoteScreen: UIViewRepresentable {
    let session: any DesktopSession
    let showsKeyboard: Bool

    func makeUIView(context: Context) -> RemoteScreenView {
        RemoteScreenView(session: session)
    }

    func updateUIView(_ view: RemoteScreenView, context: Context) {
        if showsKeyboard {
            view.becomeFirstResponder()
        } else {
            view.resignFirstResponder()
        }
    }
}

/// Trackpad-style remote screen: drag moves the pointer, tap clicks, two-finger tap right-clicks,
/// long-press drags, two-finger drag scrolls, pinch zooms.
final class RemoteScreenView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
    private static let scrollStep: CGFloat = 24
    private static let minimumCursorScale: CGFloat = 0.5
    private static let fallbackCursorSize: CGFloat = 10

    private let session: any DesktopSession
    private let imageLayer = CALayer()
    private let cursorLayer = CALayer()
    private var zoom: CGFloat = 1
    private var displayLink: CADisplayLink?

    private lazy var movePan = UIPanGestureRecognizer(target: self, action: #selector(handleMove))
    private lazy var dragPress = UILongPressGestureRecognizer(target: self, action: #selector(handleDrag))

    init(session: any DesktopSession) {
        self.session = session
        super.init(frame: .zero)

        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true

        imageLayer.magnificationFilter = .nearest
        imageLayer.contentsGravity = .resize
        cursorLayer.contentsGravity = .resize
        layer.addSublayer(imageLayer)
        layer.addSublayer(cursorLayer)

        movePan.maximumNumberOfTouches = 1
        movePan.delegate = self
        dragPress.minimumPressDuration = 0.35
        dragPress.delegate = self

        let click = UITapGestureRecognizer(target: self, action: #selector(handleClick))
        let rightClick = UITapGestureRecognizer(target: self, action: #selector(handleRightClick))
        rightClick.numberOfTouchesRequired = 2
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleScroll))
        scroll.allowedScrollTypesMask = .all
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))

        let finger = NSNumber(value: UITouch.TouchType.direct.rawValue)
        for recognizer in [movePan, dragPress, click, rightClick, pinch] {
            recognizer.allowedTouchTypes = [finger]
        }

        let mouse = NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover))
        let primary = UITapGestureRecognizer(target: self, action: #selector(handleMouseClick))
        let secondary = UITapGestureRecognizer(target: self, action: #selector(handleMouseClick))
        secondary.buttonMaskRequired = .secondary
        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleMouseDrag))
        for recognizer in [hover, primary, secondary, drag] {
            recognizer.allowedTouchTypes = [mouse]
            addGestureRecognizer(recognizer)
        }

        for recognizer in [movePan, dragPress, click, rightClick, scroll, pinch] {
            addGestureRecognizer(recognizer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Rendering

    override func didMoveToWindow() {
        super.didMoveToWindow()
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(render))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private var viewport: Viewport {
        Viewport(content: session.framebufferSize, bounds: bounds.size, zoom: zoom, pointer: session.pointer)
    }

    @objc private func render() {
        let viewport = viewport
        let pointerPosition = viewport.viewPoint(for: session.pointer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if let frame = session.takeFrame() {
            imageLayer.contents = frame
            if accessibilityLabel == nil {
                accessibilityLabel = "Remote desktop"
                isAccessibilityElement = true
            }
        }
        imageLayer.frame = viewport.contentFrame

        if let cursor = session.cursor {
            let scale = max(viewport.scale, Self.minimumCursorScale)
            cursorLayer.contents = cursor.image
            cursorLayer.backgroundColor = nil
            cursorLayer.borderWidth = 0
            cursorLayer.cornerRadius = 0
            cursorLayer.frame = CGRect(
                x: pointerPosition.x - cursor.hotspot.x * scale,
                y: pointerPosition.y - cursor.hotspot.y * scale,
                width: cursor.size.width * scale,
                height: cursor.size.height * scale
            )
        } else {
            let size = Self.fallbackCursorSize
            cursorLayer.contents = nil
            cursorLayer.backgroundColor = UIColor.white.cgColor
            cursorLayer.borderColor = UIColor.black.cgColor
            cursorLayer.borderWidth = 1.5
            cursorLayer.cornerRadius = size / 2
            cursorLayer.frame = CGRect(x: pointerPosition.x - size / 2, y: pointerPosition.y - size / 2, width: size, height: size)
        }

        CATransaction.commit()
    }

    // MARK: Gestures

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        session.movePointer(to: viewport.remotePoint(for: recognizer.location(in: self)))
    }

    @objc private func handleMouseClick(_ recognizer: UITapGestureRecognizer) {
        session.movePointer(to: viewport.remotePoint(for: recognizer.location(in: self)))
        session.click(recognizer.buttonMaskRequired == .secondary ? .right : .left)
    }

    @objc private func handleMouseDrag(_ recognizer: UIPanGestureRecognizer) {
        let position = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            let travel = recognizer.translation(in: self)
            let origin = CGPoint(x: position.x - travel.x, y: position.y - travel.y)
            session.movePointer(to: viewport.remotePoint(for: origin))
            session.setButton(.left, isDown: true)
            session.movePointer(to: viewport.remotePoint(for: position))
        case .changed:
            session.movePointer(to: viewport.remotePoint(for: position))
        case .ended, .cancelled, .failed:
            session.setButton(.left, isDown: false)
        default: break
        }
    }

    @objc private func handleMove(_ recognizer: UIPanGestureRecognizer) {
        session.movePointer(to: viewport.pointer(movedBy: recognizer.translation(in: self)))
        recognizer.setTranslation(.zero, in: self)
    }

    @objc private func handleDrag(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            session.setButton(.left, isDown: true)
        case .ended, .cancelled, .failed:
            session.setButton(.left, isDown: false)
        default:
            break
        }
    }

    @objc private func handleClick() {
        session.click(.left)
    }

    @objc private func handleRightClick() {
        session.click(.right)
    }

    @objc private func handleScroll(_ recognizer: UIPanGestureRecognizer) {
        var remainder = recognizer.translation(in: self)
        let vertical = Int(remainder.y / Self.scrollStep)
        let horizontal = Int(remainder.x / Self.scrollStep)

        // Content follows the fingers, like scrolling on iOS.
        if vertical != 0 {
            session.scroll(vertical > 0 ? .up : .down, steps: abs(vertical))
            remainder.y -= CGFloat(vertical) * Self.scrollStep
        }
        if horizontal != 0 {
            session.scroll(horizontal > 0 ? .left : .right, steps: abs(horizontal))
            remainder.x -= CGFloat(horizontal) * Self.scrollStep
        }
        recognizer.setTranslation(remainder, in: self)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        zoom = Viewport.clampedZoom(zoom * recognizer.scale)
        recognizer.scale = 1
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        Set([gestureRecognizer, other]) == [movePan, dragPress]
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable

    func insertText(_ text: String) {
        session.type(text)
    }

    func deleteBackward() {
        session.press(.delete)
    }
}
