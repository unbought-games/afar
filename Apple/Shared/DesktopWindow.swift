import SwiftUI

@MainActor @Observable
final class DesktopWindow {
    var session: DesktopConnectionModel?
    var connectionError: (endpoint: Endpoint, report: AfarErrorReport)?

    private var retryManually: Endpoint?

    func connect(to endpoint: Endpoint, library: ComputerLibrary, control: Bool = true) {
        session?.close()
        connectionError = nil
        let id = UUID()
        let attempt = DesktopConnectionModel(id: id, endpoint: endpoint, library: library,
                                             automaticLogin: retryManually != endpoint, control: control) { [weak self] reason in
            guard let self, session?.id == id else { return }
            session?.close()
            session = nil
            retryManually = reason == nil ? nil : endpoint
            connectionError = reason.map { (endpoint, $0) }
        }
        session = attempt
        attempt.start()
    }
}
