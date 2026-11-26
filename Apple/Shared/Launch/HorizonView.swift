import SwiftUI

/// The app icon's drawing without its tile, rendered live from the recipe by the `horizon` shader.
struct HorizonView: View {
    let palette: HorizonPalette
    let pose: HorizonPose
    /// Seconds, driving the stars' twinkle and the light bar's shimmer.
    let time: TimeInterval
    /// Where the icon's square sits once the camera arrives. Light spills past it, so the view should be larger.
    let tile: CGRect
    /// Whether the drawing sits on a light background rather than a dark one.
    let onLight: Bool

    var body: some View {
        Rectangle()
            .colorEffect(ShaderLibrary.horizon(
                .float2(tile.origin),
                .float(tile.width),
                .float(time),
                .float(pose.zoom),
                .float(pose.night),
                .float(pose.moonWax),
                .float(pose.sunLift),
                .float(pose.horizonDrop),
                .float(pose.dawn),
                .float(pose.star),
                .float(pose.barSettle),
                .float(onLight ? 1 : 0),
                .color(Color(hex: palette.air)),
                .color(Color(hex: palette.rim)),
                .color(Color(hex: palette.sun)),
                .color(Color(hex: palette.moon)),
                .color(Color(hex: palette.glow))
            ))
    }
}
