import GaiaSDK
import UIKit
import XCTest
@testable import Gaia

final class SavedGIFTests: XCTestCase {
    // A 1×1 GIF89a with a red frame for 100 ms, then blue for 200 ms, looping forever.
    private func animation() throws -> Data {
        try XCTUnwrap(Data(base64Encoded: "R0lGODlhAQABAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAAQABAAACAkQBACH5BAAUAAAALAAAAAABAAEAAAICTAEAOw=="))
    }

    @MainActor
    func testSavedGIFDecodesDifferentFramesAndSharesTheOriginalFile() async throws {
        let data = try animation()
        let original = try OriginalNativeImage.validated(data: data, mimeType: "image/gif",
                                                          fileName: "saved/frames.gif", allowingGIF: true)
        let frames = try SavedGIFFrames(original)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames.loopCount, 0)
        let first = try await frames.frame(at: 0)
        let second = try await frames.frame(at: 1)
        XCTAssertEqual(first.delay, .milliseconds(100))
        XCTAssertEqual(second.delay, .milliseconds(200))
        XCTAssertNotEqual(UIImage(cgImage: first.image).pngData(), UIImage(cgImage: second.image).pngData())
        let file = try NativeImageExports.write(original)
        defer { NativeImageExports.remove(file) }
        XCTAssertEqual(file.lastPathComponent, "frames.gif")
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testSingleFrameGIFHasAPosterWithoutPlaybackOrEditing() async throws {
        let data = try XCTUnwrap(Data(base64Encoded: "R0lGODlhAQABAIAAAP8AAAAA/ywAAAAAAQABAAACAkQBADs="))
        let image = try OriginalNativeImage.validated(data: data, mimeType: nil, fileName: nil, allowingGIF: true)
        XCTAssertTrue(image.isGIF)
        let poster = try await image.poster(maximumDimension: 640)
        XCTAssertEqual(poster.width, 1)
        let player = try await SavedGIFFrames.animation(for: image)
        XCTAssertNil(player)
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: data, mimeType: nil, fileName: nil))
    }

    func testSavedGIFPolicyRejectsWrongFormatAndOversizedCanvas() throws {
        var data = try animation()
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: data, mimeType: "image/gif", fileName: nil))
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: data, mimeType: "image/png", fileName: nil, allowingGIF: true))
        data.replaceSubrange(6..<10, with: [255, 255, 255, 255])
        XCTAssertThrowsError(try OriginalNativeImage.validated(data: data, mimeType: "image/gif", fileName: nil, allowingGIF: true))
        XCTAssertTrue(SavedImageReference(mediaId: "a", fileName: "saved.GIF").isGIF)
        XCTAssertTrue(SavedImageReference(mediaId: "b", mimeType: "image/GIF").isGIF)
        XCTAssertFalse(SavedImageReference(mediaId: "c", mimeType: "image/png").isGIF)
        XCTAssertFalse(NativeImageError.invalid.permitsRetry)
        XCTAssertFalse(NativeImageError.oversized.permitsRetry)
        XCTAssertTrue(NativeImageError.unavailable.permitsRetry)
    }

    @MainActor
    func testGalleryPermissionDoesNotEnableEditingTheSameGIF() async throws {
        let image = try OriginalNativeImage.validated(data: animation(), mimeType: "image/gif", fileName: nil, allowingGIF: true)
        let service = MediaLibraryService(apiClient: APIClient(configuration: APIClientConfiguration(
            baseURL: "https://example.invalid/api", apiVersion: "v1", apiKey: "")), imageLoader: { _ in image })
        let gallery = try await service.originalImage(id: "fixture", allowingGIF: true)
        XCTAssertTrue(gallery.isGIF)
        do {
            _ = try await service.originalImage(id: "fixture")
            XCTFail("An editing consumer must not receive a GIF")
        } catch {
            XCTAssertEqual(error as? NativeImageError, .invalid)
        }
    }
}
