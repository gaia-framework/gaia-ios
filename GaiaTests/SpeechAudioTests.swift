import GaiaSDK
import Foundation
import XCTest
@testable import Gaia

final class SpeechAudioTests: XCTestCase {
    func testNativeLengthGuardIntegerTypes() {
        let responseLength: Int64 = Int64(SpeechAudioResult.maximumBytes)
        XCTAssertTrue(responseLength <= SpeechAudioResult.maximumBytes)
        XCTAssertFalse(responseLength + 1 <= SpeechAudioResult.maximumBytes)
        let resourceValues = URLResourceValues()
        let fileSize: Int = resourceValues.fileSize ?? 0
        XCTAssertTrue(fileSize <= SpeechAudioResult.maximumBytes)
    }

    func testWaveWithAdditionalChunksPreservesBytes() throws {
        let audio = try SpeechAudioResult(data: wave(), declaredType: "audio/mpeg")
        XCTAssertEqual(audio.mimeType, "audio/wav")
        XCTAssertEqual(audio.fileExtension, "wav")
        XCTAssertEqual(audio.data, wave())
    }

    func testTaglessMP3AndLegacyWrongExtensionAreDetected() throws {
        let audio = try SpeechAudioResult(data: Data([0xff, 0xfb, 0x90, 0x64]), declaredType: "audio/wav")
        XCTAssertEqual(audio.mimeType, "audio/mpeg")
        XCTAssertEqual(audio.fileExtension, "mp3")
    }

    func testLegacyWaveExportPreservesOriginalAndUsesDetectedExtension() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("old-clip.mp3")
        let data = wave()
        try data.write(to: original)
        let exported = try SpeechAudioResult.exportURL(for: original)
        defer { try? FileManager.default.removeItem(at: exported) }
        XCTAssertEqual(exported.pathExtension, "wav")
        XCTAssertEqual(try Data(contentsOf: original), data)
        XCTAssertEqual(try Data(contentsOf: exported), data)
        XCTAssertEqual(try SpeechAudioResult.exportURL(for: exported), exported)
    }

    func testEmptyTruncatedAndOversizedAudioFail() {
        XCTAssertThrowsError(try SpeechAudioResult(data: Data()))
        XCTAssertThrowsError(try SpeechAudioResult(data: wave().dropLast()))
        XCTAssertThrowsError(try SpeechAudioResult(data: Data(repeating: 0, count: SpeechAudioResult.maximumBytes + 1)))
    }

    func testUnknownBytesAreNotNamedMP3() throws {
        XCTAssertEqual(try SpeechAudioResult(data: Data([1, 2, 3])).fileExtension, "bin")
    }

    func testBothModelsDecodeUnknownOptionalFieldsAndStayOutOfChat() throws {
        for name in ["gemini-3.8-flash-lite-tts", "gemini-3.8-flash-tts"] {
            let json = """
            {"id":"google/\(name)","provider":"google","displayName":"Google TTS","type":"text_to_speech","supportsInstructions":true,"future":42}
            """
            let model = try JSONDecoder().decode(SpeechModelInfo.self, from: Data(json.utf8))
            XCTAssertEqual(model.id, "google/\(name)")
            XCTAssertEqual(model.type, "text_to_speech")
            XCTAssertEqual(model.supportsInstructions, true)
        }
    }

    func testProviderPreferencesAreIndependentAndDefaultOmitsModel() {
        let name = "gaia-tts-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        SpeechModelPreferences.select("openai/tts-1", for: "openai", defaults: defaults)
        SpeechModelPreferences.select("google/gemini-3.8-flash-tts", for: "google", defaults: defaults)
        XCTAssertEqual(SpeechModelPreferences.selected(for: "openai", defaults: defaults), "openai/tts-1")
        SpeechModelPreferences.select("openai/tts-1", for: "google", defaults: defaults)
        XCTAssertEqual(SpeechModelPreferences.selected(for: "google", defaults: defaults), "google/gemini-3.8-flash-tts")
        SpeechModelPreferences.select("", for: "google", defaults: defaults)
        XCTAssertNil(SpeechModelPreferences.selected(for: "google", defaults: defaults))
    }

    private func wave() -> Data {
        var bytes = [UInt8](repeating: 0, count: 60)
        func text(_ value: String, _ offset: Int) { for (index, byte) in value.utf8.enumerated() { bytes[offset + index] = byte } }
        text("RIFF", 0); bytes[4] = 52; text("WAVEfmt ", 8); bytes[16] = 16
        bytes[20] = 1; bytes[22] = 1; bytes[24] = 0xc0; bytes[25] = 0x5d
        bytes[28] = 0x80; bytes[29] = 0xbb; bytes[32] = 2; bytes[34] = 16
        text("JUNK", 36); bytes[40] = 4; text("data", 48); bytes[52] = 4; bytes[56] = 100
        return Data(bytes)
    }
}
