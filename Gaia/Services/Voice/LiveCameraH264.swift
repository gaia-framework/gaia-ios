import Foundation
import GaiaSDK
#if canImport(VideoToolbox)
import CoreImage
import VideoToolbox
#endif

/// VideoToolbox produces length-prefixed AVCC samples. GAIA expects one bounded
/// Annex B picture, with decoder configuration inline on each IDR.
enum LiveH264AccessUnit {
    private static let prefix = Data([0, 0, 0, 1])

    static func annexB(_ sample: Data, lengthSize: Int, sps: Data, pps: Data, requireIDR: Bool) throws -> Data {
        guard [1, 2, 4].contains(lengthSize), !sample.isEmpty,
              sample.count <= LiveVoiceProtocol.maxVideoBytes else { throw VoiceProtocolError.malformed }
        var offset = sample.startIndex
        var units = 0
        var picture: UInt8?
        var result = Data()
        while offset < sample.endIndex {
            guard offset + lengthSize <= sample.endIndex else { throw VoiceProtocolError.malformed }
            let size = sample[offset..<(offset + lengthSize)].reduce(0) { ($0 << 8) | Int($1) }
            offset += lengthSize
            guard size >= 2, size <= sample.endIndex - offset, sample[offset] & 0x80 == 0 else {
                throw VoiceProtocolError.malformed
            }
            let type = sample[offset] & 31
            switch type {
            case 1, 5:
                guard picture == nil || picture == type else { throw VoiceProtocolError.malformed }
                picture = type
            case 6, 9, 12:
                break
            default:
                throw VoiceProtocolError.incompatible
            }
            units += 1
            guard units <= 64 else { throw VoiceProtocolError.overloaded }
            result.append(prefix)
            result.append(sample[offset..<(offset + size)])
            offset += size
        }
        guard let picture, !requireIDR || picture == 5 else { throw VoiceProtocolError.malformed }
        if picture == 5 {
            guard sps.count >= 5, sps[sps.startIndex] & 31 == 7, sps[sps.startIndex + 1] == 66,
                  sps[sps.startIndex + 3] <= 31, pps.count >= 2, pps[pps.startIndex] & 31 == 8 else {
                throw VoiceProtocolError.incompatible
            }
            guard units <= 62 else { throw VoiceProtocolError.overloaded }
            result = prefix + sps + prefix + pps + result
        }
        guard result.count <= LiveVoiceProtocol.maxVideoBytes else { throw VoiceProtocolError.overloaded }
        return result
    }
}

#if canImport(VideoToolbox)
/// Owned by the serial capture queue. Only one picture may be encoding or in
/// flight on the socket. A dropped picture forces a new IDR before delivery resumes.
final class LiveCameraH264 {
    typealias Completion = @Sendable (Result<LiveCameraFrame, LiveCameraFailure>?) -> Void

    private let fps: Int
    private let context: CIContext
    private var session: VTCompressionSession?
    private var dimensions: CGSize = .zero
    private var nextSequence = 0
    private var lastIDR: Int?

    init(fps: Int, context: CIContext) {
        self.fps = fps
        self.context = context
    }

    deinit {
        if let session { VTCompressionSessionInvalidate(session) }
    }

    private func compressor(size: CGSize) throws -> VTCompressionSession {
        if let session, dimensions == size { return session }
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        lastIDR = nil

        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: Int(size.width),
            kCVPixelBufferHeightKey: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: attributes as CFDictionary,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &created
        )
        guard status == noErr, let created else { throw LiveCameraFailure.unavailable }

        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_3_1,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_AverageBitRate: min(1_400_000, max(240_000, fps * 38_000)),
            kVTCompressionPropertyKey_MaxKeyFrameInterval: max(1, fps / 2)
        ]
        guard VTSessionSetProperties(created, propertyDictionary: settings as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(created) == noErr else {
            VTCompressionSessionInvalidate(created)
            throw LiveCameraFailure.encoding
        }
        session = created
        dimensions = size
        return created
    }

    func encode(_ image: CIImage, degrees: CGFloat, timestampMs: Int, forceKeyFrame: Bool,
                completion: @escaping Completion) throws {
        let rotated = image.transformed(by: CGAffineTransform(rotationAngle: -degrees * .pi / 180))
        let bounds = rotated.extent
        guard !bounds.isEmpty, !bounds.isInfinite, (1...60).contains(fps) else { throw LiveCameraFailure.encoding }
        let scale = min(1, 640 / max(bounds.width, bounds.height))
        let size = CGSize(width: max(2, floor(bounds.width * scale / 2) * 2),
                          height: max(2, floor(bounds.height * scale / 2) * 2))
        let encoder = try compressor(size: size)
        var buffer: CVPixelBuffer?
        guard let pool = VTCompressionSessionGetPixelBufferPool(encoder),
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer else { throw LiveCameraFailure.encoding }

        // Render just the visible crop. Never pass the uncropped sensor buffer to VideoToolbox.
        let upright = rotated.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
            .transformed(by: CGAffineTransform(scaleX: size.width / bounds.width, y: size.height / bounds.height))
        context.render(upright, to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpaceCreateDeviceRGB())

        let sequence = nextSequence
        nextSequence = (sequence + 1) & Int(Int32.max)
        let key = forceKeyFrame || sequence == 0 || (lastIDR.map { timestampMs - $0 >= 500 } ?? true)
        if key { lastIDR = timestampMs }
        let properties = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let time = CMTime(value: Int64(timestampMs), timescale: 1_000)
        let status = VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid,
            frameProperties: properties, infoFlagsOut: nil
        ) { status, flags, sample in
            guard status == noErr else { completion(.failure(.encoding)); return }
            guard !flags.contains(.frameDropped), let sample else { completion(nil); return }
            do {
                let unit = try Self.accessUnit(sample, requireIDR: key)
                completion(.success(.h264(unit, timestampMs: timestampMs, sequence: sequence)))
            } catch VoiceProtocolError.overloaded {
                completion(nil)
            } catch {
                completion(.failure(.encoding))
            }
        }
        guard status == noErr else { throw LiveCameraFailure.encoding }
        // No subsequent frame is admitted until this one has finished. Flush
        // codecs that would otherwise wait for more input on the capture queue.
        _ = VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: time)
    }

    private static func accessUnit(_ sample: CMSampleBuffer, requireIDR: Bool) throws -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { throw LiveCameraFailure.encoding }
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0, size <= LiveVoiceProtocol.maxVideoBytes else { throw VoiceProtocolError.overloaded }
        var data = Data(count: size)
        let status = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let destination = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: destination)
        }
        guard status == noErr else { throw LiveCameraFailure.encoding }

        var headerLength: Int32 = 0
        func parameterSet(_ index: Int) throws -> Data {
            var pointer: UnsafePointer<UInt8>?
            var count = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &count, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &headerLength
            )
            guard status == noErr, let pointer, (1...4096).contains(count) else { throw LiveCameraFailure.encoding }
            return Data(bytes: pointer, count: count)
        }
        let sps = try parameterSet(0)
        let pps = try parameterSet(1)
        return try LiveH264AccessUnit.annexB(data, lengthSize: Int(headerLength), sps: sps, pps: pps, requireIDR: requireIDR)
    }
}
#endif
