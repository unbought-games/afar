import SwiftUI

/// The animated launch screen: the chosen icon's drawing comes alive, then the wordmark lights up.
struct LaunchView: View {
    let palette: HorizonPalette
    let onFinished: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let elapsed = reduceMotion ? LaunchTimeline.duration : context.date.timeIntervalSince(start)
            LaunchScene(palette: palette, frame: LaunchTimeline.frame(at: elapsed), time: elapsed)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onFinished)
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Afar")
        .accessibilityHint("Skip the launch animation")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("launch-animation")
        .task {
            let hold = reduceMotion ? LaunchTimeline.reducedMotionHold : LaunchTimeline.duration
            do {
                try await Task.sleep(for: .seconds(hold))
                onFinished()
            } catch {}
        }
    }
}

private struct LaunchScene: View {
    let palette: HorizonPalette
    let frame: LaunchFrame
    let time: TimeInterval

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let side = min(min(proxy.size.width, proxy.size.height) * 0.62, 340)
            let fontSize = side * 0.24
            let wordmarkHeight = fontSize * 1.2
            // The shader's camera focal point, which sits at the center of the screen.
            let focal = CGPoint(x: 0.5, y: 0.42)
            let tile = CGRect(
                x: proxy.size.width / 2 - focal.x * side,
                y: proxy.size.height / 2 - focal.y * side,
                width: side,
                height: side
            )
            let onLight = colorScheme == .light

            ZStack {
                HorizonView(palette: palette, pose: frame.pose, time: time, tile: tile, onLight: onLight)
                    .blur(radius: (1 - frame.focus) * side * 0.025)
                WordmarkView(palette: palette, reveal: frame.wordmark, fontSize: fontSize, onLight: onLight)
                    .position(x: tile.midX, y: tile.minY - side * 0.06 - wordmarkHeight / 2)
            }
        }
        .background(Color("LaunchBackground"))
        .ignoresSafeArea()
    }
}
