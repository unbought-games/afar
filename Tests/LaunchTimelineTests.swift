import Testing
@testable import VNC

struct LaunchTimelineTests {
    private func frame(_ elapsed: Double) -> LaunchFrame { LaunchTimeline.frame(at: elapsed) }

    private var frames: [LaunchFrame] {
        stride(from: 0, through: LaunchTimeline.duration, by: 0.02).map(frame)
    }

    @Test func startsFarAwayInTheDark() {
        let start = frame(0)
        #expect(start.pose.zoom == LaunchTimeline.farZoom)
        #expect(start.pose.night == 0)
        #expect(start.pose.dawn == 0)
        #expect(start.pose.sunLift == -LaunchTimeline.sunDepth)
        #expect(start.pose.star == LaunchTimeline.starPath.upperBound)
        #expect(start.focus == 0)
        #expect(start.wordmark == 0)
    }

    @Test func showsTheMoonBeforeTheSun() {
        let moonlit = try? #require(frames.first { $0.pose.night > 0.9 })
        #expect(moonlit?.pose.dawn == 0)
    }

    @Test func sendsTheStarAfterSunrise() {
        let falling = try? #require(frames.first { $0.pose.star < LaunchTimeline.starPath.upperBound })
        #expect((falling?.pose.dawn ?? 0) > 0.8)
    }

    @Test func namesItOnceTheStarHasLanded() {
        let named = try? #require(frames.first { $0.wordmark > 0 })
        #expect(named?.pose.star == LaunchTimeline.starPath.lowerBound)
    }

    @Test func keepsApproachingUntilTheNameAppears() {
        let named = try? #require(frames.first { $0.wordmark > 0 })
        #expect((named?.pose.zoom ?? 1) < 1)
    }

    @Test func settlesOnTheIconDrawing() {
        let end = frame(LaunchTimeline.duration)
        #expect(end.pose.zoom == 1)
        #expect(end.pose.night == 1)
        #expect(end.pose.moonWax == 1)
        #expect(end.pose.sunLift == LaunchTimeline.sunLift)
        #expect(end.pose.horizonDrop == LaunchTimeline.horizonDrop)
        #expect(end.pose.dawn == 1)
        #expect(end.pose.star == LaunchTimeline.starPath.lowerBound)
        #expect(end.pose.barSettle == 1)
        #expect(end.focus == 1)
        #expect(end.wordmark == 1)
    }

    @Test func holdsOutsideItsDuration() {
        #expect(frame(-1) == frame(0))
        #expect(frame(LaunchTimeline.duration + 10) == frame(LaunchTimeline.duration))
    }

    @Test func neverRunsBackward() {
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            #expect(later.pose.zoom >= earlier.pose.zoom)
            #expect(later.pose.night >= earlier.pose.night)
            #expect(later.pose.moonWax >= earlier.pose.moonWax)
            #expect(later.pose.sunLift >= earlier.pose.sunLift)
            #expect(later.pose.horizonDrop >= earlier.pose.horizonDrop)
            #expect(later.pose.dawn >= earlier.pose.dawn)
            #expect(later.pose.star <= earlier.pose.star)
            #expect(later.pose.barSettle >= earlier.pose.barSettle)
            #expect(later.focus >= earlier.focus)
            #expect(later.wordmark >= earlier.wordmark)
        }
    }
}
