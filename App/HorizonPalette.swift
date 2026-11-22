import SwiftUI

/// One icon's colors, as hex strings matching the palette JSON in design/app-icons/horizons.html.
struct HorizonPalette: Equatable, Decodable {
    let sky: String
    let air: String
    let rim: String
    let sun: String
    let moon: String
    let glow: String
}

extension Color {
    /// Parses `#rrggbb` or `#rrggbbaa`. Anything else is clear.
    init(hex: String) {
        let digits = hex.dropFirst(hex.hasPrefix("#") ? 1 : 0)
        guard digits.count == 6 || digits.count == 8, let value = UInt32(digits, radix: 16) else {
            self = .clear
            return
        }
        let rgba = digits.count == 6 ? value << 8 | 0xff : value
        let channel = { (shift: UInt32) in Double(rgba >> shift & 0xff) / 255 }
        self.init(.sRGB, red: channel(24), green: channel(16), blue: channel(8), opacity: channel(0))
    }
}
