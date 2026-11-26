import Foundation

/// The horizon scene at one moment. Distances are fractions of the icon's width.
struct HorizonPose: Equatable {
    /// Camera distance: below 1 is farther away, 1 frames the icon's drawing.
    var zoom = 1.0
    /// How visible the night is: the moon and stars.
    var night = 1.0
    /// 0 is the icon's crescent, 1 the fuller, larger moon.
    var moonWax = 0.0
    /// The sun's height above its place in the icon. Negative is below the horizon.
    var sunLift = 0.0
    var horizonDrop = 0.0
    /// 0 is no sunlight, 1 full dawn bloom.
    var dawn = 0.0
    /// Where the shooting star is along the light bar: 0 at the horizon, 1 near the top.
    /// The bar is drawn above it.
    var star = LaunchTimeline.starPath.upperBound
    /// 0 while the star is in flight, 1 once the bar has settled and shimmers.
    var barSettle = 0.0
}

struct LaunchFrame: Equatable {
    var pose: HorizonPose
    /// 0 is out of focus from far away, 1 sharp.
    var focus: Double
    /// 0...1: how far the light has crossed the wordmark, A to r.
    var wordmark: Double
}

/// The launch animation as a function of time since launch.
enum LaunchTimeline {
    static let duration: TimeInterval = 6.2
    /// How long the finished frame stays up when Reduce Motion skips the animation.
    static let reducedMotionHold: TimeInterval = 1.2

    static let farZoom = 0.4
    /// The sun starts this far below its resting place: fully under the horizon.
    static let sunDepth = 0.16
    static let sunLift = 0.12
    static let horizonDrop = 0.045
    /// The star enters past the bar's tip and leaves below the horizon.
    static let starPath = -0.1...1.14

    private static let night = 0.0...1.2
    private static let approach = 0.0...5.25
    private static let focus = 0.0...1.95
    private static let sunrise = 0.9...3.0
    private static let moonWax = 0.9...4.05
    private static let star = 2.8...3.75
    private static let barSettle = 3.6...4.5
    private static let wordmark = 3.9...5.4

    static func frame(at elapsed: TimeInterval) -> LaunchFrame {
        let sunrise = easeInOut(progress(of: elapsed, in: sunrise))
        // A falling star speeds up on its way down.
        let flight = pow(progress(of: elapsed, in: star), 1.6)
        return LaunchFrame(
            pose: HorizonPose(
                zoom: mix(farZoom, 1, easeOut(progress(of: elapsed, in: approach))),
                night: easeOut(progress(of: elapsed, in: night)),
                moonWax: easeInOut(progress(of: elapsed, in: moonWax)),
                sunLift: mix(-sunDepth, sunLift, sunrise),
                horizonDrop: horizonDrop * sunrise,
                dawn: sunrise,
                star: mix(starPath.upperBound, starPath.lowerBound, flight),
                barSettle: smooth(progress(of: elapsed, in: barSettle))
            ),
            focus: easeOut(progress(of: elapsed, in: focus)),
            wordmark: smooth(progress(of: elapsed, in: wordmark))
        )
    }

    private static func progress(of elapsed: TimeInterval, in span: ClosedRange<TimeInterval>) -> Double {
        min(max((elapsed - span.lowerBound) / (span.upperBound - span.lowerBound), 0), 1)
    }

    private static func mix(_ from: Double, _ to: Double, _ t: Double) -> Double { from * (1 - t) + to * t }

    private static func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

    private static func easeInOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
}
