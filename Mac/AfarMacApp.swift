import SwiftUI

@main
struct AfarMacApp: App {
    var body: some Scene {
        Window("Afar", id: "desktop") {
            MacConnectionView()
                .frame(minWidth: 560, minHeight: 440)
        }
        .defaultSize(width: 880, height: 600)
    }
}
