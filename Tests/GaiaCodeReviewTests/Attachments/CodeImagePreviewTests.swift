import XCTest
@testable import GaiaCodeReview

@MainActor
final class CodeImagePreviewTests: XCTestCase {
    func testWideScreenshotInPortraitDoesNotScrollIntoEmptyVerticalSpace() {
        let extent = CodeImagePreview.displaySize(
            image: CGSize(width: 1600, height: 900),
            viewport: CGSize(width: 400, height: 800), zoom: 2)

        XCTAssertEqual(extent, CGSize(width: 800, height: 450))
    }

    func testTallScreenshotInLandscapeDoesNotScrollIntoEmptyHorizontalSpace() {
        let extent = CodeImagePreview.displaySize(
            image: CGSize(width: 600, height: 1200),
            viewport: CGSize(width: 800, height: 400), zoom: 2)

        XCTAssertEqual(extent, CGSize(width: 400, height: 800))
    }
}
