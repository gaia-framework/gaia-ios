import SwiftUI
import XCTest
@testable import Gaia

final class AnswerPresentationTests: XCTestCase {
    typealias Node = InteractiveAnswer.Node

    private func tree(_ nodes: [Node], inputs: [String: String] = [:],
                      presentation: AnswerPresentation = .init()) -> AnswerTree {
        AnswerTree(answer: .init(version: 2, title: "Trip", revises: false, nodes: nodes, bytes: 0),
                   inputs: inputs, change: { _, _ in /* This fixture does not observe the callback. */ }, presentation: presentation) { _, _ in AnyView(EmptyView()) }
    }

    func testTextFollowsResolvedChoicesAndProgress() {
        let card = tree([
            Node(id: "stay", parent: "", kind: .options, label: "Stay", value: "110", items: [
                .init(label: "Inn", value: "110", detail: ""), .init(label: "Ryokan", value: "180", detail: "per night")
            ]),
            Node(id: "total", parent: "", kind: .metric, label: "Lodging", value: "={stay}*4", items: []),
            Node(id: "bag", parent: "", kind: .checklist, label: "Pack", value: "", items: [
                .init(label: "Passport", value: "true", detail: ""), .init(label: "Charger", value: "charger", detail: "")
            ]),
            Node(id: "food", parent: "", kind: .checkbox, label: "Meals", value: "true", items: [])
        ], inputs: ["stay": "180", "bag": "10", "food": "false"])
        XCTAssertEqual(card.textSections.map(\.lines), [
            ["Selected · Ryokan · 180", "per night"], ["720"], ["1 of 2 done", "Done · Passport", "To do · Charger"], ["Unchecked"]
        ])
    }

    func testPlainReadingDoesNotDiscloseQuizAnswerOrToolNames() {
        let card = tree([
            Node(id: "quiz", parent: "", kind: .quiz, label: "Quiz", value: "", items: [
                .init(label: "Brightest star?", value: "Sirius", detail: "Canis Major")
            ]),
            Node(id: "remind", parent: "", kind: .button, label: "Review", value: "create_tasks", items: [])
        ])
        let lines = card.textSections.flatMap(\.lines)
        XCTAssertEqual(lines.first, "• Brightest star?")
        XCTAssertFalse(lines.joined().contains("Sirius"))
        XCTAssertFalse(lines.joined().contains("create_tasks"))
    }

    func testTransientControlsSurviveRerenderOnlyForThisCardAndNode() {
        let presentation = AnswerPresentation()
        let saved = tree([], presentation: presentation).visualState(for: "survey")
        saved.tab = 1
        saved.open.insert(2)
        saved.filter = "Sirius"
        saved.revealed = true
        XCTAssertTrue(tree([], presentation: presentation).visualState(for: "survey") === saved)
        XCTAssertTrue(tree([], presentation: presentation).visualState(for: "other").filter.isEmpty)
        XCTAssertFalse(tree([]).visualState(for: "survey").revealed)
    }

    func testTableKeepsHeadingsSearchAndNumericSort() {
        let table = AnswerTableData(node: Node(id: "stars", parent: "", kind: .table, label: "Stars",
            value: "Star|Magnitude|Distance|Type", items: [
                .init(label: "Other", value: "N/A", detail: "|"),
                .init(label: "Polaris", value: "2.1", detail: "430|F"),
                .init(label: "Sirius", value: "-1.46", detail: "8.6|A")
            ]))
        XCTAssertEqual(table.accessibilityText(for: table.rows[2]), "Star, Sirius. Magnitude, -1.46. Distance, 8.6. Type, A")
        XCTAssertEqual(table.visible(query: "", sort: 1, descending: true).map { $0[1] }, ["2.1", "-1.46", "N/A"])
        XCTAssertEqual(table.visible(query: " SIRIUS ", sort: nil, descending: false), [table.rows[2]])
        XCTAssertTrue(table.visible(query: "Vega", sort: 0, descending: false).isEmpty)
    }

    func testTextUsesTheCurrentTableFilterAndSortOrder() {
        let stars = Node(id: "stars", parent: "", kind: .table, label: "Stars", value: "Star|Magnitude", items: [
            .init(label: "Sirius", value: "-1.46", detail: ""), .init(label: "Rigel", value: "0.13", detail: ""),
            .init(label: "Vega", value: "0.03", detail: ""), .init(label: "Polaris", value: "2.1", detail: "")
        ])
        let card = tree([stars])
        let state = card.visualState(for: stars.id)
        state.filter = "ri"
        state.sort(by: 1)
        state.sort(by: 1)
        XCTAssertEqual(card.textSections.first?.lines, [
            "Showing 3 of 4 rows", "Star, Polaris. Magnitude, 2.1", "Star, Rigel. Magnitude, 0.13",
            "Star, Sirius. Magnitude, -1.46"
        ])
        state.filter = "zzzz"
        XCTAssertEqual(card.textSections.first?.lines, ["No matching rows"])
        let search = Node(id: "filter", parent: "", kind: .input, label: "Filter", value: "", items: [])
        let linked = tree([search, stars], inputs: ["filter": "Rigel"])
        XCTAssertEqual(linked.textSections.last?.lines, ["Showing 1 of 4 rows", "Star, Rigel. Magnitude, 0.13"])
    }

    func testFixedEstimateNoticeDoesNotFlagLiveFormulas() {
        let nights = Node(id: "nights", parent: "", kind: .slider, label: "Nights", value: "4|1|7|1", items: [])
        func cost(_ value: String) -> Node {
            Node(id: "price", parent: "", kind: .metric, label: "Price", value: value, items: [])
        }
        XCTAssertTrue(tree([nights, cost("=440")]).hasFixedEstimates)
        XCTAssertFalse(tree([nights, cost("=110*{nights}")]).hasFixedEstimates)
        XCTAssertFalse(tree([cost("=440")]).hasFixedEstimates)
    }

    func testReminderReviewBelongsToItsNodeAndCard() {
        let card = AnswerPresentation()
        let row = card.reminder(for: "first").item(at: 1)
        row.text = "Practice"
        XCTAssertTrue(card.reminder(for: "first").item(at: 1) === row)
        XCTAssertNil(card.reminder(for: "second").item(at: 1).text)
        XCTAssertNil(card.reminder(for: "first").item(at: 0).text)
        XCTAssertNil(AnswerPresentation().reminder(for: "first").item(at: 1).text)
    }

    func testVeryLargePieDoesNotOverflow() {
        func pie(_ value: String) -> AnswerChartData? {
            AnswerChartData(node: Node(id: "pie", parent: "", kind: .pie, label: "Pie", value: "",
                items: ["First", "Second"].map { .init(label: $0, value: value, detail: "") }))
        }
        XCTAssertEqual(pie("1e308")?.scaled, [1, 1])
        XCTAssertEqual(pie("1e308")?.total, 2)
        XCTAssertNil(pie("-1"))
        XCTAssertNil(pie("NaN"))
    }
}
