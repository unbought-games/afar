import AfarCore
import SwiftUI

struct MacDesktopView: View {
    @Bindable var model: DesktopConnectionModel
    let reviewingLink: Bool
    @Environment(\.displayScale) private var scale
    @AppStorage("backgroundConnection") private var background = BackgroundConnection.keep
    @State private var appActive = NSApp.isActive
    @State private var minimized = false
    @State private var sleeping = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if model.hasFrame, let session = model.desktop {
                    MacDesktopSurface(session: session,
                                      interactive: model.control && model.status == AFAR_LIVE && appActive && !reviewingLink)
                }
                if model.status == AFAR_CONFIRM_PEER, let method = model.loginMethod {
                    if let computer = model.saved, let pinned = computer.hostKey, model.fingerprint != pinned {
                        IdentityWarning(computer: computer, pinned: pinned, fingerprint: model.fingerprint,
                                        cancel: { model.finish(nil) }, replaceKey: model.replaceKey)
                    } else {
                        DesktopLoginFields(model: model, method: method)
                    }
                } else if model.status == AFAR_AWAITING_RETRY {
                    VStack(spacing: 16) {
                        if let report = model.recoveryReport { ErrorNotice(report: report) }
                        Button("Try Again") { model.retry() }.keyboardShortcut(.defaultAction)
                    }.padding().frame(maxWidth: 420).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                } else if model.status != AFAR_LIVE || !model.hasFrame {
                    ProgressView(model.progressLabel).padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: geometry.size, initial: true) { model.desktop?.layout(size: geometry.size, scale: scale) }
            .onChange(of: scale) { model.desktop?.layout(size: geometry.size, scale: scale) }
            .onChange(of: model.desktop.map(ObjectIdentifier.init)) {
                model.desktop?.layout(size: geometry.size, scale: scale)
                updateActivity()
            }
        }
        .navigationSubtitle(model.saved?.title ?? model.endpoint.address)
        .toolbar {
            if model.hasFrame, model.control, let session = model.desktop {
                Menu("Hotkeys", systemImage: "keyboard") {
                    ForEach(Hotkey.common) { hotkey in
                        Button("\(hotkey.name)  \(hotkey.label)") { session.press(hotkey.key, modifiers: hotkey.modifiers) }
                    }
                }.disabled(model.status != AFAR_LIVE)
            }
            if !model.control { Text("View only") }
            Button(model.hasFrame ? "Disconnect" : "Cancel") { model.finish(nil) }
        }
        .onAppear { updateActivity() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in appActive = true; updateActivity() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in appActive = false; updateActivity() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { event in
            if (event.object as? NSWindow)?.identifier?.rawValue == "desktop" { minimized = true; updateActivity() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { event in
            if (event.object as? NSWindow)?.identifier?.rawValue == "desktop" { minimized = false; updateActivity() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            sleeping = true
            updateActivity()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            sleeping = false
            updateActivity()
        }
        .onChange(of: reviewingLink) { updateActivity() }
    }

    private func updateActivity() {
        let away = !appActive || minimized || sleeping
        model.observeActivity(active: !away && !reviewingLink, background: away, seconds: background.rawValue)
    }
}

// Observe frame delivery here so video updates only redraw the canvas.
private struct MacDesktopSurface: View {
    let session: DesktopSession
    let interactive: Bool

    var body: some View {
        if let frame = session.frame, let connection = session.connection {
            DesktopCanvas(image: frame, connection: connection, interactive: interactive)
        }
    }
}
