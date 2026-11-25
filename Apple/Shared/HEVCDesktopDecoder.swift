import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox
import os

/// Decodes a one-display SDR offer. The format description owns copies of the VPS/SPS/PPS.
final class HEVCDesktopDecoder {
    private var parameters = [UInt8: Data]()
    private var format: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?
    private var picture = Data()
    private var timestamp: UInt32?
    private var baseSource: UInt32?
    private var strips = [UInt32: CIImage]()
    private let compositor = CIContext(options: [.cacheIntermediates: false])
    private var canvas: CGSize

    init(width: Int = 1280, height: Int = 720) {
        canvas = CGSize(width: width, height: height)
    }
    private var waitingForSync = true


    enum Recovery: Error { case needsSyncPicture }

    func resetPictures() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
        format = nil
        picture.removeAll(keepingCapacity: true)
        timestamp = nil
        strips.removeAll()
        baseSource = nil
        waitingForSync = true
    }

    func configureCanvas(width: UInt16, height: UInt16) {
        let next = CGSize(width: Int(width), height: Int(height))
        guard next != canvas else { return }
        canvas = next
        strips.removeAll()
        baseSource = nil
        waitingForSync = true
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func consume(_ nal: Data, source: UInt32, time: UInt32, last: Bool, singleImage: Bool) throws -> CIImage? {
        guard nal.count >= 2 else { throw Failure(message: "Truncated Mac video unit.") }
        let kind = (nal[0] >> 1) & 63
        if (32...34).contains(kind) {
            if parameters[kind] != nal {
                parameters[kind] = nal
                if let decoder { VTDecompressionSessionInvalidate(decoder) }
                strips.removeAll()
                decoder = nil
                format = nil
                waitingForSync = true
                picture.removeAll(keepingCapacity: true)
            }
            return nil
        }
        guard kind <= 31 else { return nil }
        if (16...21).contains(kind) {
            if baseSource != source { strips.removeAll() }
            baseSource = source
        }
        if timestamp != time {
            picture.removeAll(keepingCapacity: true)
            timestamp = time
        }
        if waitingForSync && !(16...21).contains(kind) { return nil }
        if decoder == nil { try configure() }
        guard let decoder, let format else { return nil }
        waitingForSync = false
        guard picture.count + nal.count < 8 * 1024 * 1024 else { throw Failure(message: "Mac video frame is too large.") }
        var length = UInt32(nal.count).bigEndian
        withUnsafeBytes(of: &length) { picture.append(contentsOf: $0) }
        picture.append(nal)
        if !last { return nil }
        defer { picture.removeAll(keepingCapacity: true) }
        var block: CMBlockBuffer?
        try check(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: picture.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: picture.count, flags: 0, blockBufferOut: &block))
        guard let block else { throw Failure(message: "Couldn’t allocate a video frame.") }
        try picture.withUnsafeBytes { bytes in
            try check(CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: bytes.count))
        }
        var sample: CMSampleBuffer?
        var size = picture.count
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: Int64(time), timescale: 90_000), decodeTimeStamp: .invalid)
        try check(CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample))
        guard let sample else { throw Failure(message: "Couldn’t create a video sample.") }
        let output = OSAllocatedUnfairLock(initialState: (status: noErr, image: Optional<CIImage>.none))
        try check(VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [],
            infoFlagsOut: nil, outputHandler: { status, _, buffer, _, _ in
                let image = buffer.map { CIImage(cvPixelBuffer: $0) }
                output.withLock { $0 = (status, image) }
        }))
        let result = output.withLock { $0 }
        try check(result.status)
        guard let image = result.image else { return nil }
        let width = Int(image.extent.width), height = Int(image.extent.height)
        if singleImage || (width == Int(canvas.width) && height == Int(canvas.height)) { return image }
        guard let baseSource else { return nil }
        let slot = source &- baseSource
        let rows = (Int(canvas.height) + 3) / 4
        guard slot < 4, width == Int(canvas.width), height >= rows, height <= ((rows + 63) / 64) * 64 else {
            throw Failure(message: "The Mac selected an unsupported HEVC display geometry.")
        }
        let top = Int(slot) * rows
        let visible = min(rows, Int(canvas.height) - top)
        let slice = image.cropped(to: CGRect(x: 0, y: height - visible, width: width, height: visible))
        strips[slot] = slice.transformed(by: CGAffineTransform(translationX: 0, y: canvas.height - CGFloat(top + height)))
        guard strips.count == 4, var desktop = strips[0] else { return nil }
        for index: UInt32 in 1...3 {
            if let strip = strips[index] { desktop = strip.composited(over: desktop) }
        }
        return desktop.cropped(to: CGRect(origin: .zero, size: canvas))
    }

    func render(_ image: CIImage) -> CGImage? {
        compositor.createCGImage(image, from: image.extent)
    }

    private func configure() throws {
        guard let vps = parameters[32], let sps = parameters[33], let pps = parameters[34] else { return }
        let status = vps.withUnsafeBytes { v in sps.withUnsafeBytes { s in pps.withUnsafeBytes { p in
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: nil, parameterSetCount: 3,
                parameterSetPointers: [v.bindMemory(to: UInt8.self).baseAddress!, s.bindMemory(to: UInt8.self).baseAddress!,
                                       p.bindMemory(to: UInt8.self).baseAddress!],
                parameterSetSizes: [v.count, s.count, p.count], nalUnitHeaderLength: 4, extensions: nil,
                formatDescriptionOut: &format)
        } } }
        try check(status)
        guard let format else { throw Failure(message: "Mac HEVC format unavailable.") }
        let dims = CMVideoFormatDescriptionGetDimensions(format)
        guard dims.width > 0, dims.height > 0, Int64(dims.width) * Int64(dims.height) <= 3840 * 2160 else {
            throw Failure(message: "Mac video exceeds the display budget.")
        }
        try check(VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
            imageBufferAttributes: [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            outputCallback: nil, decompressionSessionOut: &decoder))
    }

    private func check(_ status: OSStatus) throws {
        if status == kVTVideoDecoderBadDataErr || status == kVTInvalidSessionErr { throw Recovery.needsSyncPicture }
        if status != noErr { throw Failure(message: "VideoToolbox could not decode the Mac display (\(status)).") }
    }

    deinit { if let decoder { VTDecompressionSessionInvalidate(decoder) } }
}


// Keep VideoToolbox and strip composition off the main actor. Materialize
// only the newest coherent canvas in a batch of queued codec units.
actor DesktopVideoWorker {
    struct Unit: Sendable {
        let data: Data
        let width, height: UInt16
        let source, time: UInt32
        let end, singleImage: Bool
        let token: UInt64
    }

    private let decoder = HEVCDesktopDecoder()
    private var epoch: UInt64?

    func decode(_ batch: [Unit]) throws -> DesktopFrame? {
        var newest: (CIImage, UInt64)?
        for unit in batch {
            let next = unit.token >> 32
            if epoch != next {
                decoder.resetPictures()
                epoch = next
                newest = nil
            }
            decoder.configureCanvas(width: unit.width, height: unit.height)
            if let image = try decoder.consume(unit.data, source: unit.source, time: unit.time, last: unit.end, singleImage: unit.singleImage) {
                newest = (image, unit.token)
            }
        }
        guard let (canvas, token) = newest, let image = decoder.render(canvas) else { return nil }
        return DesktopFrame(image: image, token: token)
    }
}
