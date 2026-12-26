import GaiaCodeReview
import XCTest

final class CodeModelNameTests: XCTestCase {
    @MainActor
    func testTitlesRefreshWhenProvidersChange() async {
        let index = CodeModelTitles()
        let sol = "openai/gpt-6.2-sol"
        let alias = "other/gpt-6.2-sol"
        XCTAssertEqual(index.titles(for: [sol])[sol], "GPT-6.2 Sol")
        XCTAssertEqual(index.titles(for: [sol, alias]), [sol: sol, alias: alias])
        XCTAssertEqual(index.titles(for: [alias]), [alias: "GPT-6.2 Sol"])
        XCTAssertTrue(index.titles(for: []).isEmpty)
    }

    func testMenuTitlesDistinguishProviderAliases() {
        let sol = "openai/gpt-6.2-sol"
        let flash = "google/gemini-3.5-flash"
        XCTAssertEqual(CodeModelName.menuTitle(sol, choices: [sol, flash]), "GPT-6.2 Sol")
        XCTAssertEqual(CodeModelName.menuTitle(flash, choices: [sol, flash]), "Gemini 3.5 Flash")
        let alias = "other/gpt-6.2-sol"
        XCTAssertEqual(CodeModelName.menuTitle(sol, choices: [sol, alias]), sol)
        XCTAssertEqual(CodeModelName.menuTitle(alias, choices: [sol, alias]), alias)
    }
}
