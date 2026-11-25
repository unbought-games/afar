import AfarCore
import SwiftUI

@MainActor @Observable
final class DesktopConnectionModel: Identifiable {
    let id: UUID
    let endpoint: Endpoint
    let finish: (String?) -> Void
    private let library: ComputerLibrary
    private var automaticLogin: Bool
    private(set) var saved: SavedComputer?
    var username: String
    private(set) var savesPassword = false
    // Only retain a submitted password until the first frame if saving was requested.
    private var submitted: (account: String, passwordToSave: String?)?
    var password = ""
    private var connection: RustDesktopConnection?
    var status = AFAR_CONNECTING
    var loginMethod: DesktopLoginMethod?
    var peerAddress = ""
    var fingerprint: String?
    var desktop: DesktopSession?
    var hasFrame = false
    var recoveryMessage = ""
    private var active = true
    @ObservationIgnored private var observation: Task<Void, Never>?
    var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(id: UUID, endpoint: Endpoint, library: ComputerLibrary, automaticLogin: Bool,
         finish: @escaping (String?) -> Void) {
        self.id = id
        self.endpoint = endpoint
        self.library = library
        self.automaticLogin = automaticLogin
        let computer = library.computer(at: endpoint)
        saved = computer
        username = computer?.username ?? ""
        self.finish = finish
    }

    var needsFirstTrust: Bool { fingerprint != nil && saved?.hostKey == nil }

    func replaceKey() {
        guard var next = saved, let fingerprint else { return }
        next.hostKey = fingerprint
        next.savesPassword = false
        do {
            try library.save(next, replacing: saved)
            saved = next
            password = ""
            savesPassword = false
        } catch { finish(error.localizedDescription) }
    }

    func selectAccount(_ method: DesktopLoginMethod) {
        let name = method == .vncPassword ? "" : account
        savesPassword = saved?.username == name && saved?.savesPassword == true
        password = savesPassword && !needsFirstTrust
            ? SavedPassword.load(for: endpoint, username: name) ?? "" : ""
    }

    func setPasswordPreference(_ enabled: Bool) {
        if !enabled, var next = saved, next.savesPassword,
           next.username == (loginMethod == .vncPassword ? "" : account) {
            next.savesPassword = false
            do {
                try library.save(next, replacing: saved)
                saved = next
            } catch { finish(error.localizedDescription); return }
        }
        savesPassword = enabled
    }

    func confirm(_ method: DesktopLoginMethod) {
        guard saved?.hostKey == nil || saved?.hostKey == fingerprint,
              method.accepts(username: account, password: password), let connection else { return }
        var computer = saved ?? SavedComputer(endpoint: endpoint)
        do {
            if needsFirstTrust {
                // The user verified this key even if the password is rejected or
                // the first frame never arrives. Future attempts must honor it.
                computer.hostKey = fingerprint
                computer.username = account
                computer.savesPassword = false
                try library.save(computer, replacing: saved)
                saved = computer
            } else {
                try library.check(saved, for: computer)
            }
        } catch {
            finish(error.localizedDescription)
            return
        }
        if connection.confirm(method, username: account, password: password) {
            submitted = (method == .vncPassword ? "" : account, savesPassword ? password : nil)
            password = ""
            status = AFAR_AUTHENTICATING
        } else {
            finish("Couldn’t sign in. Check your login details and try again.")
        }
    }

    func start() {
        guard connection == nil else { return }
        guard let session = RustDesktopConnection(endpoint: endpoint) else {
            finish("Couldn’t start screen sharing. Try connecting again.")
            return
        }
        connection = session
        desktop = DesktopSession(connection: session, finish: finish)
        observation = Task { [weak self] in
            await session.observe { [weak self] update in
                self?.receive(update)
            }
            if self?.connection === session { self?.close() }
        }
    }

    func retry() { connection?.retry() }

    func observeActivity(active: Bool, background: Bool, seconds: Int) {
        self.active = active
        connection?.observeBackground(background, seconds: seconds)
        connection?.observeActivity(active)
        if !active { desktop?.interrupted() }
    }

    func close() {
        observation?.cancel()
        observation = nil
        desktop?.detach()
        desktop = nil
        connection?.close()
        connection = nil
        submitted = nil
        password = ""
        hasFrame = false
        status = AFAR_CONNECTING
    }

    deinit { observation?.cancel() }

    private func receive(_ update: RustDesktopConnection.Update) {
        switch update {
        case let .login(identity, method):
            defer { automaticLogin = false }
            submitted = nil
            hasFrame = false
            desktop?.interrupted()
            let lines = identity.split(separator: "\n", maxSplits: 1)
            peerAddress = lines.first.map(String.init) ?? identity
            fingerprint = lines.count == 2 ? String(lines[1]) : nil
            loginMethod = method
            password = ""
            status = AFAR_CONFIRM_PEER
            if let pinned = saved?.hostKey, pinned != fingerprint { return }
            selectAccount(method)
            if automaticLogin, active, let fingerprint, saved?.hostKey == fingerprint,
               savesPassword, !password.isEmpty {
                confirm(method)
            }
        case let .status(code, detail):
            if code == AFAR_CLOSED {
                let message = detail.isEmpty ? "The connection closed. Check the computer and try again." : detail
                finish(connection?.backgroundLimitReached == true ? nil : message)
                return
            }
            if code == AFAR_AWAITING_RETRY || code == AFAR_VIDEO_PAUSED { recoveryMessage = detail }
            if [AFAR_CHECKING, AFAR_RETRYING, AFAR_AWAITING_RETRY].contains(code) { desktop?.interrupted() }
            status = code
        case let .frame(image):
            desktop?.update(image)
            if !hasFrame {
                var next = saved ?? SavedComputer(endpoint: endpoint)
                guard let submitted else { return }
                next.importedLastAddress = nil
                next.username = submitted.account
                next.hostKey = fingerprint
                next.savesPassword = submitted.passwordToSave != nil
                do {
                    try library.save(next, replacing: saved, password: submitted.passwordToSave)
                    saved = next
                } catch {
                    password = ""
                    finish(error.localizedDescription)
                    return
                }
                self.submitted = nil
                hasFrame = true
            }
        }
    }
}
