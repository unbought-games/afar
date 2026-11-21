import CoreGraphics
import Testing
@testable import VNC

struct ViewportTests {
    private let content = CGSize(width: 1000, height: 500)
    private let bounds = CGSize(width: 500, height: 500)

    private func viewport(zoom: CGFloat = 1, pointer: CGPoint = CGPoint(x: 500, y: 250)) -> Viewport {
        Viewport(content: content, bounds: bounds, zoom: zoom, pointer: pointer)
    }

    @Test func fitsAndCentersAtZoomOne() {
        let viewport = viewport()
        #expect(viewport.scale == 0.5)
        #expect(viewport.contentFrame == CGRect(x: 0, y: 125, width: 500, height: 250))
    }

    @Test func keepsPointerCenteredWhenZoomed() {
        let viewport = viewport(zoom: 4)
        #expect(viewport.viewPoint(for: viewport.pointer) == CGPoint(x: 250, y: 250))
    }

    @Test func stopsAtContentEdgesWhenZoomed() {
        let topLeft = viewport(zoom: 4, pointer: .zero)
        #expect(topLeft.contentFrame.origin == .zero)

        let bottomRight = viewport(zoom: 4, pointer: CGPoint(x: 999, y: 499))
        #expect(bottomRight.contentFrame.maxX == 500)
        #expect(bottomRight.contentFrame.maxY == 500)
    }

    @Test func fingerTravelMovesPointerInRemotePixels() {
        #expect(viewport().pointer(movedBy: CGPoint(x: 10, y: -5)) == CGPoint(x: 520, y: 240))
        #expect(viewport(zoom: 4).pointer(movedBy: CGPoint(x: 10, y: -5)) == CGPoint(x: 505, y: 247.5))
    }

    @Test func pointerStaysInsideFramebuffer() {
        #expect(viewport().pointer(movedBy: CGPoint(x: -9999, y: 9999)) == CGPoint(x: 0, y: 499))
    }

    @Test func zoomIsClamped() {
        #expect(Viewport.clampedZoom(0.2) == 1)
        #expect(Viewport.clampedZoom(3) == 3)
        #expect(Viewport.clampedZoom(50) == 8)
    }

    @Test func emptyFramebufferDoesNotDivideByZero() {
        let viewport = Viewport(content: .zero, bounds: bounds, zoom: 1, pointer: .zero)
        #expect(viewport.scale == 1)
        #expect(viewport.pointer(movedBy: CGPoint(x: 5, y: 5)) == .zero)
    }
}
