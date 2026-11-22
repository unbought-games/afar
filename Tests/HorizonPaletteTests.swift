import Foundation
import SwiftUI
import Testing
@testable import VNC

struct HorizonPaletteTests {
    private struct Study: Decodable {
        let id: String
        let sky, air, rim, sun, moon, glow: String

        var palette: HorizonPalette { HorizonPalette(sky: sky, air: air, rim: rim, sun: sun, moon: moon, glow: glow) }
    }

    private static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    @Test func matchesTheIconRecipe() throws {
        let html = try String(contentsOf: Self.repository.appending(path: "design/app-icons/horizons.html"), encoding: .utf8)
        let json = try #require(html.split(separator: "type=\"application/json\">").last?.split(separator: "</script>").first)
        let studies = try JSONDecoder().decode([Study].self, from: Data(json.utf8))

        #expect(studies.map(\.id) == AppIcon.allCases.map(\.rawValue))
        for study in studies {
            #expect(AppIcon(rawValue: study.id)?.palette == study.palette)
        }
    }

    @Test func resolvesTheConfiguredIcon() {
        #expect(AppIcon(alternateName: nil) == .firstLight)
        #expect(AppIcon(alternateName: "VioletHour") == .violetHour)
        #expect(AppIcon(alternateName: "Retired") == .firstLight)
    }

    @Test func parsesHexColors() {
        let environment = EnvironmentValues()
        let opaque = Color(hex: "#fc9249").resolve(in: environment)
        #expect(opaque == Color(.sRGB, red: 252 / 255, green: 146 / 255, blue: 73 / 255).resolve(in: environment))

        let translucent = Color(hex: "#ffac594d").resolve(in: environment)
        #expect(abs(translucent.opacity - 77 / 255) < 0.001)

        #expect(Color(hex: "nope") == .clear)
    }
}
