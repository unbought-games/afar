import CoreGraphics

struct DisplayPreference: Equatable {
    let width, height, backingWidth, backingHeight: UInt16

    init?(size: CGSize, scale: CGFloat) {
        guard size.width.isFinite, size.height.isFinite, size.width >= 2, size.height >= 2,
              scale.isFinite, scale > 0 else { return nil }
        // Keep square pixels and use at most 2x, within the HEVC canvas budget.
        let limit = min(2880 / max(size.width, size.height),
                        sqrt(CGFloat(3840 * 2160) / (size.width * size.height)))
        func dimension(_ points: CGFloat, _ factor: CGFloat) -> UInt16 {
            UInt16(max(2, min(4096, floor(points * factor / 2) * 2)))
        }
        let logicalScale = min(1, limit)
        let logicalWidth = dimension(size.width, logicalScale)
        let logicalHeight = dimension(size.height, logicalScale)
        let density = min(2, scale, limit)
        backingWidth = dimension(CGFloat(logicalWidth), density / logicalScale)
        backingHeight = dimension(CGFloat(logicalHeight), density / logicalScale)
        // Small logical Mac modes can fall back to an unrelated 800x600 mode.
        // Keep the viewport's shape at 1x when a HiDPI desktop would be smaller.
        let compact = logicalWidth < 800 || logicalHeight < 600
        width = compact ? backingWidth : logicalWidth
        height = compact ? backingHeight : logicalHeight
    }
}
