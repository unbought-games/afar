import AfarCore
import CoreGraphics
import Foundation
import os
import Network

struct DesktopFrame: Sendable {
    let image: CGImage
    let token: UInt64
}

/// A nil bitmap uses the platform's default pointer until the host supplies a shape.
final class DesktopCursor {
    let hidden: Bool
    let image: CGImage?
    private let hotspot: CGPoint

    func bitmapLayout(atViewportScale viewportScale: CGFloat) -> (image: CGImage, size: CGSize, hotspot: CGPoint)? {
        guard let image else { return nil }
        let scale = 2 * viewportScale
        return (image, CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale),
                CGPoint(x: hotspot.x * scale, y: hotspot.y * scale))
    }

    init(_ cursor: AfarCursor) {
        hidden = cursor.hidden
        hotspot = CGPoint(x: Int(cursor.hotspot_x), y: Int(cursor.hotspot_y))
        let width = Int(cursor.width), height = Int(cursor.height)
        guard let pixels = cursor.pixels,
              let provider = CGDataProvider(data: Data(bytes: pixels, count: width * height * 4) as CFData)
        else { image = nil; return }
        image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Serializes the Apple clients' access to one Rust worker and its frame queue.
@MainActor
final class RustDesktopConnection: Identifiable {
    enum Update {
        case status(Int, String)
        case failure(Int, AfarErrorReport)
        case login(peer: String, method: DesktopLoginMethod)
        case frame(DesktopFrame)
        case cursor(DesktopCursor)
    }

    // Own the opaque pointer independently of the view and its polling task.
    private final class Handle {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { afar_watch_free(pointer) }
    }
    private var handle: Handle?

    var credentialsRejected: Bool {
        handle.map { afar_desktop_reason($0.pointer) == AFAR_CREDENTIALS_REJECTED } ?? false
    }

    private var decoder: DesktopVideoWorker?
    private let monitor = NWPathMonitor()
    private var lastPath: NWPath?
    init?(endpoint: Endpoint) {
        guard let pointer = afar_desktop_connect_with_local_cursor(endpoint.host, endpoint.port) else { return nil }
        handle = Handle(pointer)
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, let handle = self.handle else { return }
                if self.lastPath.map({ $0 != path }) ?? (path.status != .satisfied) {
                    afar_desktop_path_changed(handle.pointer, path.status == .satisfied)
                }
                self.lastPath = path
            }
        }
        monitor.start(queue: DispatchQueue(label: "Afar.network-path"))
    }

    func prefer(_ mode: DisplayPreference) {
        if let handle { afar_desktop_prefer_size(handle.pointer, mode.width, mode.height, mode.backingWidth, mode.backingHeight) }
    }

    func observeBackground(_ background: Bool, seconds: Int) {
        if let handle { afar_desktop_background(handle.pointer, background, Int32(clamping: seconds)) }
    }

    var backgroundLimitReached: Bool {
        handle.map { afar_desktop_reason($0.pointer) == AFAR_BACKGROUND_LIMIT } ?? false
    }

    func observeActivity(_ active: Bool) {
        if let handle { afar_desktop_activity(handle.pointer, active) }
    }
    func close() {
        monitor.cancel()
        handle = nil
    }

    @discardableResult
    func presented(_ token: UInt64) -> Bool {
        var timing = AfarPresentation()
        guard let handle else { return false }
        guard afar_desktop_presented(handle.pointer, token, &timing) else {
            return afar_watch_status(handle.pointer, nil, 0) == AFAR_LIVE
        }
        let visit = ["cold", "resume", "reconnect"][Int(timing.visit)]
        Logger(subsystem: "com.ethanmick.vnc", category: "presentation").info("First presented frame visit=\(visit, privacy: .public) elapsed_ms=\(timing.total_ms) interaction_ms=\(timing.user_ms) ready_ms=\(timing.ready_ms)")
        return true
    }

    func confirm(_ method: DesktopLoginMethod, username: String, password: String) -> Bool {
        guard let handle, !password.utf8.contains(0) else { return false }
        switch method {
        case .appleAccount:
            guard !username.utf8.contains(0) else { return false }
            return afar_watch_confirm(handle.pointer, username, password)
        case .vncPassword:
            return afar_watch_confirm_vnc_password(handle.pointer, password)
        }
    }

    func retry() {
        if let handle { _ = afar_desktop_retry(handle.pointer) }
    }

    func releaseInput() {
        if let handle { _ = afar_desktop_release(handle.pointer) }
    }

    @discardableResult
    func send(_ event: (OpaquePointer) -> Bool) -> Bool {
        guard let handle else { return false }
        return event(handle.pointer)
    }

    func observe(_ update: (Update) -> Void) async {
        var previous: Int?
        var detail = [CChar](repeating: 0, count: 512)
        var diagnostic = [CChar](repeating: 0, count: 1024)
        while !Task.isCancelled, let pointer = handle?.pointer {
            let status = Int(afar_watch_status_report(pointer, &detail, detail.count, &diagnostic, diagnostic.count))
            if previous != status {
                let message = detail.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if status == AFAR_CONFIRM_PEER {
                    if afar_desktop_uses_video(pointer) { decoder = DesktopVideoWorker() }
                    let method: DesktopLoginMethod
                    switch Int(afar_desktop_login_method(pointer)) {
                    case AFAR_LOGIN_APPLE_ACCOUNT: method = .appleAccount
                    case AFAR_LOGIN_VNC_PASSWORD: method = .vncPassword
                    default:
                        update(.status(AFAR_CLOSED, "This sign-in method is unavailable."))
                        return
                    }
                    update(.login(peer: message, method: method))
                } else if diagnostic[0] != 0 {
                    let context = diagnostic.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                    update(.failure(status, AfarErrorReport(message: message, diagnostic: context)))
                } else {
                    update(.status(status, message))
                }
                previous = status
            }
            guard handle != nil, status != AFAR_CLOSED else { return }
            var cursor = AfarCursor()
            if afar_desktop_take_cursor(pointer, &cursor) {
                update(.cursor(DesktopCursor(cursor)))
                afar_desktop_free_cursor(cursor)
            }
            var decodeSliceFull = false
            if let decoder, [AFAR_WAITING_FRAME, AFAR_LIVE, AFAR_CHECKING, AFAR_VIDEO_PAUSED].contains(status) {
                do {
                    var batch = [DesktopVideoWorker.Unit]()
                    for _ in 0..<32 {
                        let nal = afar_video_take_nal(pointer)
                        guard let bytes = nal.bytes else { break }
                        batch.append(.init(data: Data(bytes: bytes, count: nal.len), width: nal.width,
                                           height: nal.height, source: nal.source, time: nal.time,
                                           end: nal.end, singleImage: nal.single_image, token: nal.token))
                        afar_video_free_nal(nal)
                    }
                    decodeSliceFull = batch.count == 32
                    if !batch.isEmpty {
                        let newest = try await decoder.decode(batch)
                        guard !Task.isCancelled, handle?.pointer == pointer else { return }
                        if let newest, afar_video_decoded(pointer, newest.token, UInt16(newest.image.width), UInt16(newest.image.height)) { update(.frame(newest)) }
                    }
                } catch is HEVCDesktopDecoder.Recovery {
                    if handle?.pointer == pointer { afar_video_refresh(pointer) }
                } catch {
                    update(.status(AFAR_CLOSED, error.localizedDescription))
                    return
                }
            } else if [AFAR_WAITING_FRAME, AFAR_LIVE, AFAR_CHECKING, AFAR_VIDEO_PAUSED].contains(status) {
                let frame = afar_watch_take_frame(pointer)
                if frame.pixels != nil {
                    guard let image = Self.image(frame) else {
                        update(.status(AFAR_CLOSED, "Couldn’t display the remote screen."))
                        return
                    }
                    update(.frame(DesktopFrame(image: image, token: frame.token)))
                }
            }
            if decodeSliceFull { await Task.yield(); continue }
            do { try await Task.sleep(for: .milliseconds(decoder != nil ? 8 : ([AFAR_WAITING_FRAME, AFAR_LIVE, AFAR_CHECKING, AFAR_VIDEO_PAUSED].contains(status) ? 16 : 100))) }
            catch { return }
        }
    }

    // Core Graphics retains this immutable Rust allocation until it finishes drawing.
    nonisolated private static func image(_ frame: AfarFrame) -> CGImage? {
        guard let provider = CGDataProvider(dataInfo: nil, data: frame.pixels, size: frame.length, releaseData: { @Sendable _, bytes, count in
            afar_watch_free_frame(AfarFrame(width: 0, height: 0, pixels: UnsafeMutableRawPointer(mutating: bytes).assumingMemoryBound(to: UInt8.self), length: count, token: 0))
        }) else {
            afar_watch_free_frame(frame)
            return nil
        }
        return CGImage(width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Int(frame.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
