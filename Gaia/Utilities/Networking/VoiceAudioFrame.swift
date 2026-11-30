import GaiaSDK
import Foundation

struct VoiceAudioFrame: Equatable {
    let sequence: UInt32
    let sampleOffset: UInt64
    let capturedAtMs: Double
    let pcm: Data

    func encoded() throws -> Data {
        guard !pcm.isEmpty, pcm.count <= 4_800, pcm.count % 2 == 0,
              sampleOffset <= 9_007_199_254_740_991, capturedAtMs.isFinite, capturedAtMs >= 0 else {
            throw VoiceProtocolError.malformed
        }
        var data = Data()
        data.appendVoiceInteger(UInt32(0x56494147))
        data.append(contentsOf: [1, 0])
        data.appendVoiceInteger(UInt16(32))
        data.appendVoiceInteger(sequence)
        data.appendVoiceInteger(Double(sampleOffset).bitPattern)
        data.appendVoiceInteger(capturedAtMs.bitPattern)
        data.appendVoiceInteger(UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    static func decode(_ data: Data) throws -> VoiceAudioFrame {
        guard data.count >= 34, data.count <= 4_832 else { throw VoiceProtocolError.malformed }
        let magic: UInt32 = data.voiceInteger(at: 0)
        let header: UInt16 = data.voiceInteger(at: 6)
        let length: UInt32 = data.voiceInteger(at: 28)
        let offset = Double(bitPattern: data.voiceInteger(at: 12) as UInt64)
        guard magic == 0x56494147, data[4] == 1, data[5] == 0, header == 32,
              length == data.count - 32, offset.isFinite, offset >= 0, offset.rounded() == offset,
              offset <= 9_007_199_254_740_991 else { throw VoiceProtocolError.malformed }
        let result = VoiceAudioFrame(sequence: data.voiceInteger(at: 8), sampleOffset: UInt64(offset),
            capturedAtMs: Double(bitPattern: data.voiceInteger(at: 20) as UInt64), pcm: data.subdata(in: 32..<data.count))
        _ = try result.encoded()
        return result
    }
}

private extension Data {
    mutating func appendVoiceInteger<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
    func voiceInteger<T: FixedWidthInteger>(at offset: Int) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}
