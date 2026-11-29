import SwiftUI
import UIKit
import CoreImage
import Metal

struct RemoteScreen: UIViewRepresentable {
    let session: DesktopSession
    @Binding var showsKeyboard: Bool
    let toolbarHeight: CGFloat
    let isRendering: Bool

    func makeUIView(context: Context) -> RemoteScreenView {
        RemoteScreenView(session: session)
    }

    func updateUIView(_ view: RemoteScreenView, context: Context) {
        view.isRendering = isRendering
        view.toolbarHeight = toolbarHeight
        guard view.isFirstResponder != showsKeyboard else { return }
        // Keyboard notifications can change layout. Finish this SwiftUI update first.
        DispatchQueue.main.async { [weak view, visibility = $showsKeyboard] in
            guard let view, view.window != nil else { return }
            if visibility.wrappedValue { view.becomeFirstResponder() }
            else { view.resignFirstResponder() }
        }
    }
}

/// Trackpad-style remote screen: drag moves the pointer, tap clicks, two-finger tap right-clicks,
/// long-press drags, two-finger drag scrolls, pinch zooms.
final class RemoteScreenView: UIView, UIKeyInput, UIGestureRecognizerDelegate, UIPointerInteractionDelegate {
    private static let fallbackCursorSize: CGFloat = 20

    private var displayedToken: UInt64?
    private let session: DesktopSession
    #if targetEnvironment(simulator)
    // Simulator Metal omits drawable presentation handlers. Match the image
    // in the presentation tree on a subsequent display refresh instead.
    private var imageLayer = CALayer()
    private var submitted: DesktopFrame?
    private var screenEpoch: UInt64?
    #else
    private let imageLayer = CAMetalLayer()
    private let commands = MTLCreateSystemDefaultDevice()?.makeCommandQueue()
    private lazy var compositor = commands.map { CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false]) }
    #endif
    private let cursorLayer = CALayer()
    private var displayedCursor: DesktopCursor?
    private var pointerRegion = CGRect.null
    private lazy var pointerInteraction = UIPointerInteraction(delegate: self)
    private var zoom: CGFloat = 1
    private var displayLink: CADisplayLink?

    private lazy var movePan = UIPanGestureRecognizer(target: self, action: #selector(handleMove))
    private lazy var dragPress = UILongPressGestureRecognizer(target: self, action: #selector(handleDrag))

    init(session: DesktopSession) {
        self.session = session
        super.init(frame: .zero)

        registerForTraitChanges([UITraitDisplayScale.self]) { (view: RemoteScreenView, _: UITraitCollection) in
            view.setNeedsLayout()
        }
        backgroundColor = .black
        clipsToBounds = true
        isMultipleTouchEnabled = true

        #if !targetEnvironment(simulator)
        imageLayer.device = commands?.device
        imageLayer.pixelFormat = .bgra8Unorm
        imageLayer.framebufferOnly = false
        #endif
        imageLayer.magnificationFilter = .nearest
        imageLayer.contentsGravity = .resize
        cursorLayer.backgroundColor = UIColor.white.cgColor
        cursorLayer.borderColor = UIColor.black.cgColor
        cursorLayer.borderWidth = 1.5
        cursorLayer.cornerRadius = Self.fallbackCursorSize / 2
        layer.addSublayer(imageLayer)
        layer.addSublayer(cursorLayer)
        addInteraction(pointerInteraction)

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

    var isRendering = false {
        didSet {
            guard oldValue != isRendering else { return }
            updateDisplayLink()
            updateViewport()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
        updateDisplayLink()
    }

    private func updateDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        guard isRendering, window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(render))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    var toolbarHeight: CGFloat = 0 {
        didSet { if oldValue != toolbarHeight { setNeedsLayout() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateViewport()
        guard let window, toolbarHeight > 0, bounds.height > 0 else { return }
        // This canvas fills the app window from its actual top to the key bar.
        // UIKit can shorten its local bounds while a docked keyboard animates.
        // Restore that occluded portion for the remote preference only.
        let top = convert(bounds, to: window).minY
        let height = window.safeAreaLayoutGuide.layoutFrame.maxY - toolbarHeight - top
        session.layout(size: CGSize(width: bounds.width, height: height), scale: traitCollection.displayScale)
    }

    private var viewport: Viewport {
        Viewport(content: session.framebufferSize, bounds: bounds.size, zoom: zoom, pointer: session.pointer)
    }

    override var accessibilityFrame: CGRect {
        get {
            let visible = viewport.contentFrame.intersection(bounds.inset(by: safeAreaInsets))
            return UIAccessibility.convertToScreenCoordinates(visible, in: self)
        }
        set { super.accessibilityFrame = newValue }
    }

    @objc private func render() {
        let viewport = viewport

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        imageLayer.frame = viewport.contentFrame
        #if targetEnvironment(simulator)
        if let submitted, imageLayer.presentation()?.contents != nil {
            if !didPresent(submitted.token) { screenEpoch = nil; displayedToken = nil }
            self.submitted = nil
        }
        if let frame = session.frame, displayedToken != frame.token, !bounds.isEmpty {
            let epoch = frame.token >> 32
            if screenEpoch != epoch {
                // This layer has never displayed another image. Its first
                // presentation-tree contents therefore identify this exact frame.
                let fresh = CALayer()
                fresh.magnificationFilter = .nearest
                fresh.contentsGravity = .resize
                fresh.frame = viewport.contentFrame
                layer.replaceSublayer(imageLayer, with: fresh)
                imageLayer = fresh
                screenEpoch = epoch
                submitted = frame
                imageLayer.contents = frame.image
                displayedToken = frame.token
            } else if submitted == nil {
                submitted = frame
                imageLayer.contents = frame.image
                displayedToken = frame.token
            }
        }
        #else
        if let frame = session.frame, displayedToken != frame.token, !bounds.isEmpty,
           window?.windowScene?.activationState == .foregroundActive,
           let commands, let compositor {
            let size = CGSize(width: frame.image.width, height: frame.image.height)
            if imageLayer.drawableSize != size { imageLayer.drawableSize = size }
            if let drawable = imageLayer.nextDrawable(), let command = commands.makeCommandBuffer() {
                displayedToken = frame.token
                let image = CIImage(cgImage: frame.image)
                compositor.render(image, to: drawable.texture, commandBuffer: command,
                                  bounds: image.extent, colorSpace: CGColorSpaceCreateDeviceRGB())
                let token = frame.token
                drawable.addPresentedHandler { [weak self] drawable in
                    let displayed = drawable.presentedTime > 0
                    Task { @MainActor in
                        if displayed { self?.didPresent(token) }
                        else if self?.displayedToken == token { self?.displayedToken = nil }
                    }
                }
                command.present(drawable)
                command.commit()
            }
        }

        #endif
        updateCursor(in: viewport)
        CATransaction.commit()
    }

    private func updateCursor(in viewport: Viewport) {
        let pointerPosition = viewport.viewPoint(for: session.pointer)
        let cursor = session.cursor
        let region = isRendering && cursor != nil ? viewport.contentFrame.intersection(bounds) : CGRect.null
        if pointerRegion != region {
            pointerRegion = region
            pointerInteraction.invalidate()
        }
        if displayedCursor !== cursor {
            displayedCursor = cursor
            cursorLayer.isHidden = cursor?.hidden == true
            cursorLayer.contents = cursor?.image
            let hasImage = cursor?.image != nil
            cursorLayer.backgroundColor = hasImage ? nil : UIColor.white.cgColor
            cursorLayer.borderWidth = hasImage ? 0 : 1.5
            cursorLayer.cornerRadius = hasImage ? 0 : Self.fallbackCursorSize / 2
        }
        if let layout = cursor?.bitmapLayout(atViewportScale: viewport.scale) {
            cursorLayer.frame = CGRect(origin: CGPoint(x: pointerPosition.x - layout.hotspot.x,
                                                       y: pointerPosition.y - layout.hotspot.y),
                                       size: layout.size)
        } else {
            let size = Self.fallbackCursorSize
            cursorLayer.frame = CGRect(x: pointerPosition.x - size / 2, y: pointerPosition.y - size / 2,
                                       width: size, height: size)
        }
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest,
                            defaultRegion: UIPointerRegion) -> UIPointerRegion? {
        guard pointerRegion.contains(request.location) else { return nil }
        return UIPointerRegion(rect: pointerRegion, identifier: nil)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        .hidden()
    }

    private func movePointer(to point: CGPoint) {
        session.movePointer(to: point)
        updateViewport()
    }

    // Keep the desktop and cursor aligned between video frames.
    private func updateViewport() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let viewport = viewport
        imageLayer.frame = viewport.contentFrame
        updateCursor(in: viewport)
        CATransaction.commit()
    }

    @discardableResult
    private func didPresent(_ token: UInt64) -> Bool {
        guard window?.windowScene?.activationState == .foregroundActive, session.presented(token) else { return false }
        let size = session.framebufferSize
        accessibilityValue = "\(Int(size.width)) × \(Int(size.height))"
        accessibilityLabel = "Remote desktop"
        isAccessibilityElement = true
        return true
    }

    // MARK: Gestures

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        movePointer(to: viewport.remotePoint(for: recognizer.location(in: self)))
    }

    @objc private func handleMouseClick(_ recognizer: UITapGestureRecognizer) {
        movePointer(to: viewport.remotePoint(for: recognizer.location(in: self)))
        session.click(recognizer.buttonMaskRequired == .secondary ? .right : .left)
    }

    @objc private func handleMouseDrag(_ recognizer: UIPanGestureRecognizer) {
        let position = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            let travel = recognizer.translation(in: self)
            let origin = CGPoint(x: position.x - travel.x, y: position.y - travel.y)
            movePointer(to: viewport.remotePoint(for: origin))
            session.setButton(.left, isDown: true)
            movePointer(to: viewport.remotePoint(for: position))
        case .changed:
            movePointer(to: viewport.remotePoint(for: position))
        case .ended, .cancelled, .failed:
            session.setButton(.left, isDown: false)
        default: break
        }
    }

    @objc private func handleMove(_ recognizer: UIPanGestureRecognizer) {
        movePointer(to: viewport.pointer(movedBy: recognizer.translation(in: self)))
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
        let vertical = Int(remainder.y / DesktopSession.pointsPerWheelStep)
        let horizontal = Int(remainder.x / DesktopSession.pointsPerWheelStep)

        // Content follows the fingers, like scrolling on iOS.
        if vertical != 0 {
            session.scroll(vertical > 0 ? .up : .down, steps: abs(vertical))
            remainder.y -= CGFloat(vertical) * DesktopSession.pointsPerWheelStep
        }
        if horizontal != 0 {
            session.scroll(horizontal > 0 ? .left : .right, steps: abs(horizontal))
            remainder.x -= CGFloat(horizontal) * DesktopSession.pointsPerWheelStep
        }
        recognizer.setTranslation(remainder, in: self)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        zoom = Viewport.clampedZoom(zoom * recognizer.scale)
        recognizer.scale = 1
        updateViewport()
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
