import AfarCore
import SwiftUI

@MainActor @Observable
final class DesktopConnectionModel: Identifiable {
    let id: UUID
    let endpoint: Endpoint
    let finish: (AfarErrorReport?) -> Void
    private let library: ComputerLibrary
    let control: Bool
    private var automaticLogin: Bool
    private(set) var saved: SavedComputer?
    var username: String
    private(set) var savesPassword = false
    private var submittedComputer: SavedComputer?
    var password = ""
    private var connection: RustDesktopConnection?
    var status = AFAR_CONNECTING
    var loginMethod: DesktopLoginMethod?
    var peerAddress = ""
    var fingerprint: String?
    var desktop: DesktopSession?
    var hasFrame = false
    var recoveryMessage = ""
    var recoveryReport: AfarErrorReport?
    private(set) var signInError: AfarErrorReport?
    private var active = true
    @ObservationIgnored private var observation: Task<Void, Never>?
    var account: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(id: UUID, endpoint: Endpoint, library: ComputerLibrary, automaticLogin: Bool, control: Bool = true,
         finish: @escaping (AfarErrorReport?) -> Void) {
        self.id = id
        self.endpoint = endpoint
        self.control = control
        self.library = library
        self.automaticLogin = automaticLogin
        let computer = library.computer(at: endpoint)
        saved = computer
        username = computer?.username ?? ""
        self.finish = finish
    }

    var progressLabel: String {
        switch status {
        case AFAR_CHECKING: "Waiting for the computer…"
        case AFAR_RETRYING: "Reconnecting…"
        case AFAR_VIDEO_PAUSED: recoveryMessage
        case AFAR_AUTHENTICATING: "Signing in…"
        case AFAR_WAITING_FRAME, AFAR_LIVE: "Opening desktop…"
        default: "Connecting to \(endpoint.host)…"
        }
    }

    var needsFirstTrust: Bool { fingerprint != nil && saved?.hostKey == nil }

    func replaceKey() {
        guard var next = saved, let fingerprint else { return }
        next.hostKey = fingerprint
        next.savesPassword = false
        do {
            try library.save(next, replacing: saved)
            saved = next
            signInError = nil
            password = ""
            savesPassword = false
        } catch { finish(AfarErrorReport(message: error.localizedDescription, diagnostic: "MAC-TRUST-REPLACE · Replacing the saved host key · \(error)")) }
    }

    func selectAccount(_ method: DesktopLoginMethod) {
        let name = method == .vncPassword ? "" : account
        savesPassword = saved?.username == name && saved?.savesPassword == true
        password = savesPassword && signInError == nil
            ? SavedPassword.load(for: endpoint, username: name) ?? "" : ""
    }

    func setPasswordPreference(_ enabled: Bool) {
        if !enabled, var next = saved, next.savesPassword,
           next.username == (loginMethod == .vncPassword ? "" : account) {
            next.savesPassword = false
            do {
                try library.save(next, replacing: saved)
                saved = next
            } catch { finish(AfarErrorReport(message: error.localizedDescription, diagnostic: "MAC-PASSWORD-PREFERENCE · Removing a saved password · \(error)")); return }
        }
        savesPassword = enabled
    }

    func confirm(_ method: DesktopLoginMethod) {
        guard saved?.hostKey == nil || saved?.hostKey == fingerprint,
              method.accepts(username: account, password: password), let connection else { return }
        var computer = saved ?? SavedComputer(endpoint: endpoint)
        computer.username = method == .vncPassword ? "" : account
        computer.hostKey = fingerprint
        computer.savesPassword = savesPassword
        computer.importedLastAddress = nil
        do {
            if needsFirstTrust || savesPassword {
                // Trust and Keychain storage are explicit choices at sign-in.
                try library.save(computer, replacing: saved, password: savesPassword ? password : nil)
                saved = computer
            } else {
                try library.check(saved, for: computer)
            }
        } catch {
            finish(AfarErrorReport(message: error.localizedDescription, diagnostic: "MAC-SIGNIN-SAVE · Applying trust and password choices before sign-in · \(error)"))
            return
        }
        if connection.confirm(method, username: account, password: password) {
            signInError = nil
            submittedComputer = computer
            password = ""
            status = AFAR_AUTHENTICATING
        } else {
            finish(AfarErrorReport(message: "Couldn’t sign in. Check your login details and try again.", diagnostic: "MAC-LOGIN-SUBMIT · The session did not accept the login submission."))
        }
    }

    func start() {
        guard connection == nil else { return }
        guard let session = RustDesktopConnection(endpoint: endpoint, control: control) else {
            finish(AfarErrorReport(message: "Couldn’t start screen sharing. Try connecting again.", diagnostic: "DESKTOP-START · The Rust session could not be created."))
            return
        }
        connection = session
        desktop = DesktopSession(connection: session, control: control, finish: finish)
        observation = Task { [weak self] in
            await session.observe { [weak self] update in
                guard self?.connection === session else { return }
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
        submittedComputer = nil
        password = ""
        hasFrame = false
        status = AFAR_CONNECTING
    }

    deinit { observation?.cancel() }

    private func receiveFailure(_ code: Int, report: AfarErrorReport) {
        if connection?.credentialsRejected == true, submittedComputer != nil {
            // Negotiate a fresh challenge and verify the peer again. The next
            // credential submission belongs to the person correcting the login.
            close()
            automaticLogin = false
            signInError = report
            start()
        } else if code == AFAR_CLOSED {
            finish(report)
        } else {
            recoveryReport = report
            recoveryMessage = report.message
            desktop?.interrupted()
            status = code
        }
    }

    private func receive(_ update: RustDesktopConnection.Update) {
        switch update {
        case let .login(identity, method):
            defer { automaticLogin = false }
            submittedComputer = nil
            hasFrame = false
            desktop?.interrupted()
            let lines = identity.split(separator: "\n", maxSplits: 1)
            peerAddress = lines.first.map(String.init) ?? identity
            fingerprint = lines.count == 2 ? String(lines[1]) : nil
            let isCredentialRetry = signInError != nil && loginMethod == method
            loginMethod = method
            password = ""
            status = AFAR_CONFIRM_PEER
            if let pinned = saved?.hostKey, pinned != fingerprint { return }
            if !isCredentialRetry { selectAccount(method) }
            if automaticLogin, active, let fingerprint, saved?.hostKey == fingerprint,
               savesPassword, !password.isEmpty {
                confirm(method)
            }
        case let .failure(code, report):
            receiveFailure(code, report: report)
        case let .status(code, detail):
            recoveryReport = nil
            if code == AFAR_CLOSED || code == AFAR_AWAITING_RETRY {
                if code == AFAR_CLOSED, connection?.backgroundLimitReached == true { finish(nil); return }
                let message = detail.isEmpty ? "The connection closed. Check the computer and try again." : detail
                let diagnostic = code == AFAR_CLOSED ? "DESKTOP-CLOSED · The connection worker ended the session." : "DESKTOP-RETRY · The connection worker requested a retry."
                receiveFailure(code, report: AfarErrorReport(message: message, diagnostic: diagnostic))
                return
            }
            if code == AFAR_VIDEO_PAUSED { recoveryMessage = detail }
            if [AFAR_CHECKING, AFAR_RETRYING].contains(code) { desktop?.interrupted() }
            status = code
        case let .frame(image):
            desktop?.update(image)
            if !hasFrame {
                guard let next = submittedComputer else { return }
                do {
                    if next != saved { try library.save(next, replacing: saved) }
                    else { try library.check(saved, for: next) }
                    saved = next
                } catch {
                    password = ""
                    finish(AfarErrorReport(message: error.localizedDescription, diagnostic: "MAC-DESKTOP-SAVE · Saving the computer after its first frame · \(error)"))
                    return
                }
                submittedComputer = nil
                hasFrame = true
            }
        }
    }
}
