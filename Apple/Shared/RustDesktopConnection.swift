import AfarCore
import CoreGraphics
import Foundation

/// Serializes the Apple clients' access to one Rust worker and its frame queue.
@MainActor
final class RustDesktopConnection: Identifiable {
    enum Update {
        case status(Int, String)
        case login(peer: String, method: DesktopLoginMethod)
        case frame(CGImage)
    }

    // Own the opaque pointer independently of the view and its polling task.
    private final class Handle {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { afar_watch_free(pointer) }
    }
    private var handle: Handle?

    private var usesVideo = false
    private var decoderGeneration: UInt64?
    private var decoder: HEVCDesktopDecoder?
    #if os(iOS)
    init?(endpoint: Endpoint) {
        guard let pointer = afar_desktop_connect(endpoint.host, endpoint.port) else { return nil }
        handle = Handle(pointer)
    }
    func prefer(_ mode: DisplayPreference) {
        if let handle { afar_desktop_prefer_size(handle.pointer, mode.width, mode.height, mode.backingWidth, mode.backingHeight) }
    }
    #else
    init?(endpoint: Endpoint, control: Bool, highPerformance: Bool = false) {
        let session = highPerformance
            ? afar_desktop_start_high_performance(endpoint.host, endpoint.port, control)
            : afar_desktop_start_with_auth(endpoint.host, endpoint.port, control, Int32(AFAR_AUTH_PREFER_APPLE_ALLOW_VNC_PASSWORD))
        guard let pointer = session else { return nil }
        handle = Handle(pointer)
    }
    #endif

    func close() { handle = nil }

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

    func releaseInput() {
        if let handle { _ = afar_desktop_release(handle.pointer) }
    }

    /// A status transition can pause input between UI polls. Only a rejected
    /// event on a still-live connection requires the client to disconnect.
    @discardableResult
    func send(_ event: (OpaquePointer) -> Bool, onFailure: () -> Void) -> Bool {
        guard let handle else { return false }
        if event(handle.pointer) { return true }
        if afar_watch_status(handle.pointer, nil, 0) == AFAR_LIVE { onFailure() }
        return false
    }

    func observe(_ update: (Update) -> Void) async {
        var previous: Int?
        var detail = [CChar](repeating: 0, count: 512)
        while !Task.isCancelled, let pointer = handle?.pointer {
            let status = Int(afar_watch_status(pointer, &detail, detail.count))
            if previous != status {
                let message = detail.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if status == AFAR_CONFIRM_PEER {
                    usesVideo = afar_desktop_uses_video(pointer)
                    let method: DesktopLoginMethod
                    switch Int(afar_desktop_login_method(pointer)) {
                    case AFAR_LOGIN_APPLE_ACCOUNT: method = .appleAccount
                    case AFAR_LOGIN_VNC_PASSWORD: method = .vncPassword
                    default:
                        update(.status(AFAR_CLOSED, "This sign-in method is unavailable."))
                        return
                    }
                    update(.login(peer: message, method: method))
                } else {
                    update(.status(status, message))
                }
                previous = status
            }
            guard handle != nil, status != AFAR_CLOSED else { return }
            if usesVideo, status == AFAR_WAITING_FRAME || status == AFAR_LIVE || status == AFAR_CHECKING {
                do {
                    var newest: (CGImage, UInt64, UInt16, UInt16)?
                    for _ in 0..<64 {
                        let unit = afar_video_take_unit(pointer)
                        let nal = unit.nal
                        guard let bytes = nal.bytes else { break }
                        defer { afar_video_free_nal(nal) }
                        let data = Data(bytes: bytes, count: nal.len)
                        if decoderGeneration != unit.generation {
                            decoder = HEVCDesktopDecoder(width: Int(nal.width), height: Int(nal.height))
                            decoderGeneration = unit.generation
                            newest = nil
                        }
                        guard let decoder else { continue }
                        if let image = try decoder.consume(data, source: nal.source, time: nal.time, last: nal.end, singleImage: unit.single_image) {
                            newest = (image, unit.generation, nal.width, nal.height)
                        }
                    }
                    if let (image, round, width, height) = newest,
                       afar_video_presented_frame(pointer, round, width, height, UInt16(image.width), UInt16(image.height)) {
                        update(.frame(image))
                    }
                } catch is HEVCDesktopDecoder.Recovery {
                    afar_video_refresh(pointer)
                } catch {
                    update(.status(AFAR_CLOSED, error.localizedDescription))
                    return
                }
            } else if status == AFAR_LIVE {
                let frame = afar_watch_take_frame(pointer)
                if frame.pixels != nil {
                    guard let image = Self.image(frame) else {
                        update(.status(AFAR_CLOSED, "Couldn’t display the remote screen."))
                        return
                    }
                    update(.frame(image))
                }
            }
            do { try await Task.sleep(for: .milliseconds(usesVideo ? 8 : (status == AFAR_LIVE ? 16 : 100))) }
            catch { return }
        }
    }

    // Core Graphics retains this immutable Rust allocation until it finishes drawing.
    nonisolated private static func image(_ frame: AfarFrame) -> CGImage? {
        guard let provider = CGDataProvider(dataInfo: nil, data: frame.pixels, size: frame.length, releaseData: { @Sendable _, bytes, count in
            afar_watch_free_frame(AfarFrame(width: 0, height: 0, pixels: UnsafeMutableRawPointer(mutating: bytes).assumingMemoryBound(to: UInt8.self), length: count))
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
