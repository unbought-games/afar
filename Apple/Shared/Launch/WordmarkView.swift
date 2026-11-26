import SwiftUI

/// "Afar" in the icon's light: `reveal` sweeps the glow across it from A to r.
struct WordmarkView: View {
    let palette: HorizonPalette
    let reveal: Double
    let fontSize: CGFloat
    let onLight: Bool

    var body: some View {
        ZStack {
            letters
                .blur(radius: fontSize * 0.5)
                .opacity(onLight ? 0.45 : 0.75)
                .blendMode(bloom)
            letters
                .blur(radius: fontSize * 0.12)
                .opacity(onLight ? 0.6 : 1)
                .blendMode(bloom)
            letters
        }
    }

    /// Adding light does nothing on white, so there the bloom is laid over as a tint.
    private var bloom: BlendMode { onLight ? .normal : .plusLighter }

    private var letters: some View {
        let reveal = reveal
        let light = onLight ? 1.0 : 0.0
        let rim = Color(hex: palette.rim)
        let sun = Color(hex: palette.sun)
        return Text(verbatim: "Afar")
            .font(.system(size: fontSize, weight: .medium, design: .serif))
            .tracking(-fontSize * 0.03)
            .visualEffect { content, proxy in
                content.colorEffect(ShaderLibrary.wordmark(
                    .float2(proxy.size), .float(reveal), .float(light), .color(rim), .color(sun)
                ))
            }
    }
}
