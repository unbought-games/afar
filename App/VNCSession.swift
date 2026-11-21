import CoreGraphics
import Observation
import os
@preconcurrency import RoyalVNCKit

struct Credentials: Sendable {
    let username: String
    let password: String
}

struct RemoteCursor {
    let image: CGImage
    let size: CGSize
    let hotspot: CGPoint
}

@MainActor
@Observable
final class VNCSession {
    enum Status: Equatable {
        case connecting
        case connected
        case disconnected(reason: String?)
    }

    let endpoint: Endpoint
    private(set) var status: Status = .connecting
    private(set) var cursor: RemoteCursor?
    /// Remote pointer position, in framebuffer pixels.
    private(set) var pointer: CGPoint = .zero
    /// One-shot modifiers applied to the next key press.
    private(set) var heldModifiers: Set<Modifier> = []

    private var framebuffer: VNCFramebuffer?
    @ObservationIgnored private let connection: VNCConnection
    @ObservationIgnored private nonisolated let credentials: Credentials
    @ObservationIgnored private nonisolated let hasNewFrame = OSAllocatedUnfairLock(initialState: false)

    var framebufferSize: CGSize { framebuffer?.cgSize ?? .zero }

    init(endpoint: Endpoint, credentials: Credentials) {
        self.endpoint = endpoint
        self.credentials = credentials
        connection = VNCConnection(settings: .init(
            isDebugLoggingEnabled: false,
            hostname: endpoint.host,
            port: endpoint.port,
            isShared: true,
            isScalingEnabled: false,
            useDisplayLink: false,
            inputMode: .forwardKeyboardShortcutsEvenIfInUseLocally,
            isClipboardRedirectionEnabled: false,
            colorDepth: .depth24Bit,
            frameEncodings: .default
        ))
        connection.delegate = self
        connection.connect()
    }

    func disconnect() {
        connection.disconnect()
    }

    /// The latest framebuffer image, or nil if nothing changed since the last call.
    func takeFrame() -> CGImage? {
        let isDirty = hasNewFrame.withLock { flag in
            defer { flag = false }
            return flag
        }
        return isDirty ? framebuffer?.cgImage : nil
    }

    // MARK: Pointer

    func movePointer(to point: CGPoint) {
        pointer = point
        connection.mouseMove(x: pointerX, y: pointerY)
    }

    func setButton(_ button: VNCMouseButton, isDown: Bool) {
        if isDown {
            connection.mouseButtonDown(button, x: pointerX, y: pointerY)
        } else {
            connection.mouseButtonUp(button, x: pointerX, y: pointerY)
        }
    }

    func click(_ button: VNCMouseButton) {
        setButton(button, isDown: true)
        setButton(button, isDown: false)
    }

    func scroll(_ wheel: VNCMouseWheel, steps: Int) {
        for _ in 0..<steps {
            connection.mouseWheel(wheel, x: pointerX, y: pointerY, steps: 1)
            // RoyalVNCKit sends only the wheel press; a move carries the release.
            connection.mouseMove(x: pointerX, y: pointerY)
        }
    }

    private var pointerX: UInt16 { UInt16(clamping: Int(pointer.x.rounded())) }
    private var pointerY: UInt16 { UInt16(clamping: Int(pointer.y.rounded())) }

    // MARK: Keyboard

    func toggle(_ modifier: Modifier) {
        heldModifiers.formSymmetricDifference([modifier])
    }

    func press(_ key: VNCKeyCode, modifiers: [Modifier] = []) {
        let all = Modifier.allCases.filter { heldModifiers.contains($0) || modifiers.contains($0) }
        heldModifiers = []
        for stroke in Keys.strokes(for: key, modifiers: all) {
            if stroke.isDown {
                connection.keyDown(stroke.key)
            } else {
                connection.keyUp(stroke.key)
            }
        }
    }

    func type(_ text: String) {
        for key in Keys.keyCodes(forText: text) {
            press(key)
        }
    }

    // MARK: Connection events

    private func connectionDidChange(_ status: VNCConnection.Status, reason: String?) {
        switch status {
        case .connecting: self.status = .connecting
        case .connected: self.status = .connected
        case .disconnecting: break
        case .disconnected: self.status = .disconnected(reason: reason)
        @unknown default: break
        }
    }

    private func framebufferDidChange(_ framebuffer: VNCFramebuffer) {
        self.framebuffer = framebuffer
        pointer = CGPoint(x: framebuffer.cgSize.width / 2, y: framebuffer.cgSize.height / 2)
    }
}

extension VNCSession: VNCConnectionDelegate {
    nonisolated func connection(_ connection: VNCConnection, stateDidChange connectionState: VNCConnection.ConnectionState) {
        let status = connectionState.status
        let reason = connectionState.error.flatMap(Self.userFacingReason)
        Task { @MainActor in connectionDidChange(status, reason: reason) }
    }

    nonisolated func connection(
        _ connection: VNCConnection,
        credentialFor authenticationType: VNCAuthenticationType,
        completion: @escaping (VNCCredential?) -> Void
    ) {
        if authenticationType.requiresUsername {
            completion(VNCUsernamePasswordCredential(username: credentials.username, password: credentials.password))
        } else {
            completion(VNCPasswordCredential(password: credentials.password))
        }
    }

    nonisolated func connection(_ connection: VNCConnection, didCreateFramebuffer framebuffer: VNCFramebuffer) {
        Task { @MainActor in framebufferDidChange(framebuffer) }
    }

    nonisolated func connection(_ connection: VNCConnection, didResizeFramebuffer framebuffer: VNCFramebuffer) {
        Task { @MainActor in framebufferDidChange(framebuffer) }
    }

    nonisolated func connection(
        _ connection: VNCConnection,
        didUpdateFramebuffer framebuffer: VNCFramebuffer,
        x: UInt16, y: UInt16, width: UInt16, height: UInt16
    ) {
        hasNewFrame.withLock { $0 = true }
    }

    nonisolated func connection(_ connection: VNCConnection, didUpdateCursor cursor: VNCCursor) {
        let remoteCursor = cursor.cgImage.map {
            RemoteCursor(image: $0, size: cursor.cgSize, hotspot: cursor.cgHotspot)
        }
        Task { @MainActor in self.cursor = remoteCursor }
    }

    private nonisolated static func userFacingReason(_ error: Error) -> String? {
        if let error = error as? VNCError, !error.shouldDisplayToUser { return nil }
        return error.localizedDescription
    }
}
