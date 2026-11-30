import CoreVideo
import DesktopVP8
import Foundation

/// Confined to one stream reader. The decoder's output pointers are valid only until its next decode.
final class DesktopVP8Decoder {
    enum Failure: Error { case unsupported, invalidFrame, outOfMemory }
    private var context = vpx_codec_ctx_t()
    private var lastPTS: UInt64?
    private var synchronized = false
    private var pool: CVPixelBufferPool?

    init() throws {
        let attributes: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: 1280, kCVPixelBufferHeightKey: 800, kCVPixelBufferIOSurfacePropertiesKey: [:],
            kCVPixelBufferMetalCompatibilityKey: true]
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
              gaia_open_vp8(&context) == VPX_CODEC_OK.rawValue else { throw Failure.unsupported }
    }

    deinit { vpx_codec_destroy(&context) }

    func decode(_ packet: Data, pts: UInt64) throws -> CVPixelBuffer? {
        guard (3...262144).contains(packet.count), let first = packet.first else { throw Failure.invalidFrame }
        let key = first & 1 == 0
        if let previous = lastPTS, pts != previous &+ 1 { synchronized = false }
        lastPTS = pts
        if key {
            let bytes = Array(packet.prefix(10))
            guard bytes.count == 10, Array(bytes[3...5]) == [157, 1, 42],
                  (Int(bytes[6]) + (Int(bytes[7] & 63) << 8)) == 1280,
                  (Int(bytes[8]) + (Int(bytes[9] & 63) << 8)) == 800 else { throw Failure.invalidFrame }
            synchronized = true
        }
        guard synchronized else { return nil }
        let result = packet.withUnsafeBytes { raw in
            vpx_codec_decode(&context, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count), nil, 1)
        }
        guard result == VPX_CODEC_OK else { throw Failure.invalidFrame }
        var iter: vpx_codec_iter_t?
        guard let image = vpx_codec_get_frame(&context, &iter) else { return nil }
        guard image.pointee.fmt == VPX_IMG_FMT_I420, image.pointee.d_w == 1280, image.pointee.d_h == 800 else { throw Failure.invalidFrame }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.outOfMemory }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        gaia_copy_nv12(image, CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self),
                       CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                       CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self),
                       CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
        return buffer
    }
}

extension DesktopVP8Decoder {
    /// The AsyncBytes iterator runs off the main actor. A suspended reader holds at most one encoded record.
    nonisolated static func read(_ bytes: URLSession.AsyncBytes, rate: Int,
                                 deliver: @escaping @Sendable (CVPixelBuffer) async throws -> Void) async throws {
        let decoder = try DesktopVP8Decoder()
        var iterator = bytes.makeAsyncIterator()
        var firstPTS: UInt64?
        var previous: UInt64?
        var started: TimeInterval = 0
        while let first = try await iterator.next() {
            try Task.checkCancellation()
            var header = Data([first])
            for _ in 1..<12 {
                guard let byte = try await iterator.next() else { throw Failure.invalidFrame }
                header.append(byte)
            }
            let (size, pts) = try DesktopFrameReader.header(header)
            var packet = Data(capacity: size)
            for _ in 0..<size {
                guard let byte = try await iterator.next() else { throw Failure.invalidFrame }
                packet.append(byte)
            }
            let now = ProcessInfo.processInfo.systemUptime
            if firstPTS == nil || (packet.first! & 1 == 0 && pts < (previous ?? 0)) { firstPTS = pts; started = now }
            guard let firstPTS, pts >= firstPTS, pts <= 9_007_199_254_740_991,
                  abs(now - started - Double(pts - firstPTS) / Double(rate)) <= 1 else { throw Failure.invalidFrame }
            previous = pts
            if let frame = try decoder.decode(packet, pts: pts) { try await deliver(frame) }
        }
    }
}
