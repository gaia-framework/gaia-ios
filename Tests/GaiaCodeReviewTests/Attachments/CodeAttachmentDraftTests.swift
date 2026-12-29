#if canImport(SwiftUI)
import GaiaSDK
import XCTest
#if os(macOS)
import AppKit
#endif
@testable import GaiaCodeReview

@MainActor
final class CodeAttachmentDraftTests: XCTestCase {
    #if os(macOS)
    func testJPEGOnlyClipboardAndTextPasteUseSeparatePaths() async throws {
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        XCTAssertTrue(clipboard.setString("Normal text", forType: .string))
        XCTAssertNil(CodeAttachmentDraft.imageData(from: clipboard))

        clipboard.clearContents()
        let bytes = Data([0xff, 0xd8, 0xff, 0xd9])
        XCTAssertTrue(clipboard.setData(bytes, forType: .init("public.jpeg")))
        XCTAssertEqual(CodeAttachmentDraft.imageData(from: clipboard), bytes)
    }
    #endif

    func testModelSwitchRetainsTheDraftAndClearsOnlyTheSubmittedFiles() async throws {
        let draft = CodeAttachmentDraft()
        let image = try CodeAttachmentFile(name: "Chart.png", mimeType: "image/png", data: Data([1]))
        let audio = try CodeAttachmentFile(name: "Speech.mp3", mimeType: "audio/mpeg", data: Data([2]))
        try draft.append([image], kinds: [.image])
        XCTAssertTrue(draft.occupied)
        XCTAssertFalse(draft.ready(for: []))
        XCTAssertThrowsError(try draft.append([audio], kinds: [.image]))
        XCTAssertEqual(draft.ids, [image.id])

        try draft.append([audio], kinds: [.image, .audio])
        XCTAssertFalse(draft.ready(for: [.image]))
        XCTAssertTrue(draft.ready(for: [.image, .audio]))
        draft.clearIfSubmitted([image])
        XCTAssertEqual(draft.ids, [image.id, audio.id])
        draft.remove(audio)
        XCTAssertTrue(draft.ready(for: [.image]))
        draft.clearIfSubmitted([image])
        XCTAssertFalse(draft.occupied)
    }

    func testFailedOrCancelledImportsNeverSendASubset() async throws {
        let draft = CodeAttachmentDraft()
        let file = try CodeAttachmentFile(name: "Speech.wav", mimeType: "audio/wav", data: Data([1]))
        let invalid = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        draft.choose([file.previewURL, invalid], kinds: [.audio])
        for _ in 0..<100 where draft.importing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(draft.error)
        XCTAssertFalse(draft.ready(for: [.audio]))
        XCTAssertTrue(draft.ids.isEmpty)
        draft.dismissError()
        XCTAssertTrue(draft.ready(for: []))

        draft.choose([file.previewURL], kinds: [.audio])
        draft.cancelImport()
        await Task.yield()
        XCTAssertFalse(draft.occupied)
    }

    func testImagePasteUsesABoundedThumbnailAndRejectsInvalidData() async throws {
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let file = try await CodeMediaImporter.paste(png)
        XCTAssertEqual(file.metadata.mimeType, "image/png")
        XCTAssertEqual(try Data(contentsOf: file.previewURL), png)
        let thumb = await CodeMediaImporter.thumbnail(file)
        XCTAssertEqual(thumb?.width, 1)

        do {
            _ = try await CodeMediaImporter.paste(Data("Text".utf8))
            XCTFail("A non-image clipboard must never become an image")
        } catch let error as CodeAttachmentError {
            guard case .invalidFile = error else { throw error }
        }
    }
}
#endif
