import Foundation

enum SpeechModelPreferences {
    static let key = "ttsModelsByProvider"
    static func selected(for provider: String, defaults: UserDefaults = .standard) -> String? {
        guard let model = defaults.dictionary(forKey: key)?[provider] as? String,
              model.hasPrefix(provider + "/") else { return nil }
        return model
    }
    static func select(_ model: String, for provider: String, defaults: UserDefaults = .standard) {
        guard model.isEmpty || model.hasPrefix(provider + "/") else { return }
        var values = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        values[provider] = model
        defaults.set(values, forKey: key)
    }
}

struct SpeechAudioResult {
    static let maximumBytes = 32 * 1024 * 1024
    let data: Data
    let mimeType: String
    let fileExtension: String

    init(data: Data, declaredType: String? = nil) throws {
        guard !data.isEmpty, data.count <= Self.maximumBytes else { throw SpeechAudioError.invalidAudio }
        let format = Self.detect(data, declaredType: declaredType)
        if format.1 == "wav" { try Self.validateWave(data) }
        self.data = data
        mimeType = format.0
        fileExtension = format.1
    }

    static func detect(_ data: Data, declaredType: String? = nil) -> (String, String) {
        let header = Array(data.prefix(64))
        func has(_ text: String, at offset: Int = 0) -> Bool {
            let bytes = Array(text.utf8)
            return header.count >= offset + bytes.count && Array(header[offset..<offset + bytes.count]) == bytes
        }
        if has("RIFF"), has("WAVE", at: 8) { return ("audio/wav", "wav") }
        if has("ID3") || (header.count >= 2 && header[0] == 0xff && header[1] & 0xe0 == 0xe0) { return ("audio/mpeg", "mp3") }
        if has("OggS") { return ("audio/ogg", "ogg") }
        if has("fLaC") { return ("audio/flac", "flac") }
        if has("ftyp", at: 4) { return ("audio/mp4", "m4a") }
        switch declaredType?.split(separator: ";").first?.lowercased() {
        case "audio/wav", "audio/x-wav": return ("audio/wav", "wav")
        case "audio/mpeg", "audio/mp3": return ("audio/mpeg", "mp3")
        default: return ("application/octet-stream", "bin")
        }
    }

    static func exportURL(for source: URL) throws -> URL {
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= SpeechAudioResult.maximumBytes else { throw SpeechAudioError.invalidAudio }
        let audio = try SpeechAudioResult(data: Data(contentsOf: source))
        guard source.pathExtension.lowercased() != audio.fileExtension else { return source }
        // Repair only the explicit export copy; preserve all legacy history records and originals.
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("gaia-speech-\(UUID().uuidString).\(audio.fileExtension)")
        try audio.data.write(to: destination, options: .atomic)
        return destination
    }

    private static func validateWave(_ data: Data) throws {
        let bytes = Array(data)
        func uint32(_ offset: Int) -> Int {
            Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
        }
        guard bytes.count >= 44, String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE", uint32(4) + 8 == bytes.count else { throw SpeechAudioError.invalidAudio }
        var offset = 12
        var format = false
        var samples = 0
        while offset < bytes.count {
            guard offset + 8 <= bytes.count else { throw SpeechAudioError.invalidAudio }
            let length = uint32(offset + 4)
            let start = offset + 8
            guard length <= bytes.count - start else { throw SpeechAudioError.invalidAudio }
            let name = String(bytes: bytes[offset..<offset + 4], encoding: .ascii)
            if name == "fmt " { format = length >= 16 }
            if name == "data" { samples += length }
            offset = start + length + length % 2
        }
        guard offset == bytes.count, format, samples > 0 else { throw SpeechAudioError.invalidAudio }
    }
}

enum SpeechAudioError: LocalizedError {
    case invalidAudio
    var errorDescription: String? { "GAIA returned empty, invalid, or oversized speech audio." }
}
