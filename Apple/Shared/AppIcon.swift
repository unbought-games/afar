#if os(iOS)
import UIKit
#endif

enum AppIcon: String, CaseIterable {
    case firstLight = "FirstLight"
    case seaGlass = "SeaGlass"
    case afterglow = "Afterglow"
    case violetHour = "VioletHour"
    case blueHour = "BlueHour"

    var title: String {
        switch self {
        case .firstLight: "First Light"
        case .seaGlass: "Sea Glass"
        case .afterglow: "Afterglow"
        case .violetHour: "Violet Hour"
        case .blueHour: "Blue Hour"
        }
    }

    var alternateName: String? { self == .firstLight ? nil : rawValue }

    var palette: HorizonPalette {
        switch self {
        case .firstLight:
            HorizonPalette(sky: "#0a1827", air: "#794128", rim: "#fc9249", sun: "#ffda88", moon: "#a8d9ec", glow: "#ffac594d")
        case .seaGlass:
            HorizonPalette(sky: "#0b2028", air: "#675044", rim: "#f69d76", sun: "#ffe9ba", moon: "#8ee2ca", glow: "#ffc99655")
        case .afterglow:
            HorizonPalette(sky: "#191320", air: "#793742", rim: "#ff814a", sun: "#ffbc89", moon: "#f4abc0", glow: "#ff8c6c55")
        case .violetHour:
            HorizonPalette(sky: "#181528", air: "#664365", rim: "#eb8887", sun: "#ffc6a6", moon: "#c6b3ff", glow: "#ff9f8b52")
        case .blueHour:
            HorizonPalette(sky: "#0d162e", air: "#344269", rim: "#b78ffc", sun: "#ff9966", moon: "#94c5ff", glow: "#ff957655")
        }
    }

    init(alternateName: String?) {
        self = alternateName.flatMap(AppIcon.init(rawValue:)) ?? .firstLight
    }

    #if os(iOS)
    /// The icon the user chose in Settings.
    @MainActor static var current: AppIcon { AppIcon(alternateName: UIApplication.shared.alternateIconName) }
    #endif
}
