import SwiftUI

@main
struct AfarMacApp: App {
    @State private var launching = true
    @StateObject private var library: ComputerLibrary

    init() {
        #if DEBUG
        if let id = ProcessInfo.processInfo.environment["AFAR_TEST_LIBRARY"], UUID(uuidString: id) != nil {
            _library = StateObject(wrappedValue: ComputerLibrary(libraryKey: "uitest." + id))
            return
        }
        #endif
        _library = StateObject(wrappedValue: ComputerLibrary())
    }
    @AppStorage("dockIcon") private var icon = AppIcon.firstLight

    @AppStorage("backgroundConnection") private var background = BackgroundConnection.keep

    var body: some Scene {
        Window("Afar", id: "desktop") {
            MacConnectionView(launching: $launching, icon: icon)
                .environmentObject(library)
                .frame(minWidth: 560, minHeight: 440)
                .onChange(of: icon, initial: true) {
                    NSApp.applicationIconImage = icon == .firstLight ? nil : NSImage(named: icon.rawValue + "Preview")
                }
        }
        .defaultSize(width: 880, height: 600)

        Settings {
            Form {
                Picker("When in background", selection: $background) {
                    ForEach(BackgroundConnection.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Dock icon", selection: $icon) {
                    ForEach(AppIcon.allCases, id: \.self) { icon in
                        Label(icon.title, image: icon.rawValue + "Preview").tag(icon)
                    }
                }
            }
            .formStyle(.grouped).frame(width: 420)
        }
    }
}
