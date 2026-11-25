import CoreGraphics

/// Maps the remote framebuffer into the local view. The camera follows the pointer, so there is no separate pan state.
struct Viewport: Equatable {
    static let zoomRange: ClosedRange<CGFloat> = 1...8

    /// Remote framebuffer size, in pixels.
    var content: CGSize
    /// Local view size, in points.
    var bounds: CGSize
    /// 1 fits the whole framebuffer in the view.
    var zoom: CGFloat
    /// Remote pointer position, in framebuffer pixels.
    var pointer: CGPoint

    /// Points per framebuffer pixel.
    var scale: CGFloat {
        guard content.width > 0, content.height > 0 else { return 1 }
        return min(bounds.width / content.width, bounds.height / content.height) * zoom
    }

    /// The framebuffer's frame in view coordinates.
    var contentFrame: CGRect {
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(
            x: Self.origin(length: size.width, available: bounds.width, focus: pointer.x * scale),
            y: Self.origin(length: size.height, available: bounds.height, focus: pointer.y * scale),
            width: size.width,
            height: size.height
        )
    }

    func viewPoint(for remotePoint: CGPoint) -> CGPoint {
        let frame = contentFrame
        return CGPoint(x: frame.minX + remotePoint.x * scale, y: frame.minY + remotePoint.y * scale)
    }

    func remotePoint(for viewPoint: CGPoint) -> CGPoint {
        guard scale > 0 else { return pointer }
        let frame = contentFrame
        return CGPoint(x: Self.clamp((viewPoint.x - frame.minX) / scale, upTo: content.width - 1),
                       y: Self.clamp((viewPoint.y - frame.minY) / scale, upTo: content.height - 1))
    }

    /// The pointer after a finger moves by `translation` view points, clamped to the framebuffer.
    func pointer(movedBy translation: CGPoint) -> CGPoint {
        CGPoint(
            x: Self.clamp(pointer.x + translation.x / scale, upTo: content.width - 1),
            y: Self.clamp(pointer.y + translation.y / scale, upTo: content.height - 1)
        )
    }

    static func clampedZoom(_ zoom: CGFloat) -> CGFloat {
        min(max(zoom, zoomRange.lowerBound), zoomRange.upperBound)
    }

    private static func origin(length: CGFloat, available: CGFloat, focus: CGFloat) -> CGFloat {
        guard length > available else { return (available - length) / 2 }
        return min(max(available / 2 - focus, available - length), 0)
    }

    private static func clamp(_ value: CGFloat, upTo limit: CGFloat) -> CGFloat {
        min(max(value, 0), max(limit, 0))
    }
}
