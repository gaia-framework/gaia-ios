import GaiaSDK
import SwiftUI
import XCTest
@testable import Gaia

final class WorkflowCanvasTests: XCTestCase {
    @MainActor func testPortableTeamPickerBindsOneNodeAndClearsBothOnScopeChange() throws {
        let fixture = #"""
        {"format":"gaia.workflow.template","formatVersion":1,"name":"Review","definition":{},"slots":[
          {"id":"A","label":"Author","type":"string","path":["nodes","0","teamId"]},
          {"id":"Bv","label":"Revision","type":"number","path":["nodes","1","teamRevision"]},
          {"id":"B","label":"Review","type":"string","path":["nodes","1","teamId"]},
          {"id":"Av","label":"Revision","type":"number","path":["nodes","0","teamRevision"]},
          {"id":"M","label":"Model","type":"string","path":["nodes","0","model"]}
        ]}
        """#
        let template = try JSONDecoder().decode(GaiaWorkflowTemplate.self, from: Data(fixture.utf8))
        XCTAssertTrue(template.validTeamSlots)
        let version = try XCTUnwrap(template.teamRevisionSlot(for: template.slots[0]))
        XCTAssertEqual(version.id, "Av")
        let client = GaiaClient(endpoint: try XCTUnwrap(URL(string: "https://example.invalid/api/v1"))) { _ in "fixture" }
        var values = ["B":"review", "Bv":"3", "M":"model"]
        let fields = WorkflowTemplateBindingFields(service: client.workflows, template: template, projectId: "p",
            values: Binding(get: { values }, set: { values = $0 }))
        let selected = fields.teamBinding(template.slots[0], version)
        selected.wrappedValue = ["teamId": .string("author"), "teamRevision": .number(7)]
        XCTAssertEqual(values, ["A":"author", "Av":"7", "B":"review", "Bv":"3", "M":"model"])
        XCTAssertEqual(selected.wrappedValue["teamRevision"], .number(7))
        selected.wrappedValue = [:]
        XCTAssertEqual(values, ["B":"review", "Bv":"3", "M":"model"])
        template.clearProjectBindings(&values)
        XCTAssertEqual(values, ["M":"model"])
        let invalid = fixture.replacingOccurrences(of: #""0","teamRevision""#, with: #""1","teamRevision""#)
        XCTAssertFalse(try JSONDecoder().decode(GaiaWorkflowTemplate.self, from: Data(invalid.utf8)).validTeamSlots)
    }

    func testCenteredDiagramMapsTouchesAndKeepsZoomAnchor() {
        let size = CGSize(width: 800, height: 600)
        let extent = CGSize(width: 1600, height: 800)
        let fit = WorkflowCanvasViewport(size: size, extent: extent, zoom: 0.5, scroll: .zero)
        XCTAssertEqual(fit.graphPoint(at: CGPoint(x: 0, y: 100)), .zero)
        let anchor = CGPoint(x: 400, y: 300)
        let offset = fit.offset(keeping: anchor, at: 1)
        XCTAssertEqual(offset, CGPoint(x: 400, y: 100))
        let zoomed = WorkflowCanvasViewport(size: size, extent: extent, zoom: 1, scroll: offset)
        XCTAssertEqual(zoomed.graphPoint(at: anchor), fit.graphPoint(at: anchor))
        XCTAssertEqual(zoomed.offset(keeping: anchor, at: 0.5), .zero)
    }

    func testFitAndManualZoomCanShowEveryStepInAWideLinearWorkflow() {
        let nodes = (0..<256).map { JSONValue.object(["id": .string("s" + String($0))]) }
        let edges = (1..<256).map { JSONValue.object(["from": .string("s" + String($0 - 1)), "to": .string("s" + String($0))]) }
        let positions = WorkflowCanvasGeometry.positions(["nodes": .array(nodes), "edges": .array(edges)])
        let extent = WorkflowCanvasGeometry.bounds(origins: Array(positions.values), cardSize: WorkflowCanvasPlan.cardSize).size
        let viewport = CGSize(width: 360, height: 620)
        let scales = WorkflowCanvasZoom(viewport: viewport, extent: extent)

        XCTAssertLessThan(scales.fit, 0.005)
        XCTAssertEqual(extent.width * scales.fit, viewport.width, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(extent.height * scales.fit, viewport.height)
        XCTAssertEqual(scales.constrained(scales.fit / 2), scales.fit)
        XCTAssertEqual(scales.constrained(scales.fit * 1.1), scales.fit * 1.1)
        XCTAssertEqual(scales.constrained(3), 2.5)

        let smallGraph = WorkflowCanvasZoom(viewport: viewport, extent: CGSize(width: 200, height: 150))
        XCTAssertEqual(smallGraph.fit, 1)
        XCTAssertEqual(smallGraph.constrained(0), 0.005)
    }

    func testPendingConnectionRequiresItsOriginalEditableDocumentAndPort() throws {
        let source = #"{"entry":"gate","nodes":[{"id":"gate","kind":"decision","timeoutMs":100},{"id":"done","kind":"output"}],"edges":[]}"#
        let graph = try JSONDecoder().decode([String: JSONValue].self, from: Data(source.utf8))
        let pending = WorkflowGraphConnection(documentId: "a", from: "gate", outcome: "timeout")
        XCTAssertTrue(pending.isAvailable(in: graph, documentId: "a", editable: true))
        XCTAssertNil(pending.routedEdges(to: "done", in: graph, documentId: "b", editable: true))
        XCTAssertNil(pending.routedEdges(to: "done", in: graph, documentId: "a", editable: false))
        var replaced = graph
        replaced["nodes"] = .array([.object(["id": .string("done"), "kind": .string("output")])])
        XCTAssertNil(pending.routedEdges(to: "done", in: replaced, documentId: "a", editable: true))

        let noTimeout = source.replacingOccurrences(of: "timeoutMs", with: "priorTimeout")
        let changed = try JSONDecoder().decode([String: JSONValue].self, from: Data(noTimeout.utf8))
        XCTAssertFalse(pending.isAvailable(in: changed, documentId: "a", editable: true))
    }

    func testCompletingAConnectionChecksTheTargetAndPreservesEdgeIdentity() throws {
        let source = #"{"nodes":[{"id":"gate","kind":"condition"},{"id":"first","kind":"output"},{"id":"next","kind":"output"}],"edges":[{"id":"e","from":"gate","outcome":"true","to":"first","metadata":"keep"}]}"#
        let graph = try JSONDecoder().decode([String: JSONValue].self, from: Data(source.utf8))
        let pending = WorkflowGraphConnection(documentId: "a", from: "gate", outcome: "true")
        XCTAssertNil(pending.routedEdges(to: "unknown", in: graph, documentId: "a", editable: true))
        XCTAssertNil(pending.routedEdges(to: "gate", in: graph, documentId: "a", editable: true))
        let result = try XCTUnwrap(pending.routedEdges(to: "next", in: graph, documentId: "a", editable: true))
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.objectValue?["id"], .string("e"))
        XCTAssertEqual(result.first?.objectValue?["to"], .string("next"))
        XCTAssertEqual(result.first?.objectValue?["metadata"], .string("keep"))
    }

    func testPortraitLayoutAndDownwardConnectionUseTheCorrectPorts() throws {
        let data = Data(#"{"entry":"a","nodes":[{"id":"a"},{"id":"b"}],"edges":[{"from":"a","to":"b"}]}"#.utf8)
        let graph = try JSONDecoder().decode([String: JSONValue].self, from: data)
        let points = WorkflowCanvasGeometry.positions(graph, vertical: true)
        let a = try XCTUnwrap(points["a"])
        let b = try XCTUnwrap(points["b"])
        XCTAssertEqual(a.x, b.x)
        XCTAssertLessThan(a.y, b.y)
        let size = CGSize(width: 100, height: 60)
        let path = WorkflowCanvasGeometry.connection(from: CGPoint(x: 100, y: 50), to: CGPoint(x: 100, y: 250),
            card: size, frames: [], lane: 0, offset: 0)
        XCTAssertEqual(path.first, CGPoint(x: 100, y: 80))
        XCTAssertEqual(path.last, CGPoint(x: 100, y: 220))
    }

    func testBlankStepLabelsKeepReadableCanvasAndPickerTitles() throws {
        for label in ["", "  \n"] {
            let node: [String: JSONValue] = ["id": .string("review-1"), "kind": .string("decision"), "label": .string(label)]
            let plan = WorkflowCanvasPlan(["nodes": .array([.object(node)])], overrides: [:], compact: true)
            XCTAssertEqual(plan.indexed["review-1"]?.label, "Decision")
            XCTAssertEqual(node.workflowLabel ?? node.selfIdentifier, "review-1")
        }
    }

    func testUnpositionedStepAvoidsTheSavedPositionOfALaterStep() throws {
        let data = Data(#"{"nodes":[{"id":"new"},{"id":"saved"}],"layout":{"saved":{"x":48,"y":50}}}"#.utf8)
        let graph = try JSONDecoder().decode([String: JSONValue].self, from: data)
        for compact in [true, false] {
            let plan = WorkflowCanvasPlan(graph, overrides: [:], compact: compact)
            let saved = try XCTUnwrap(plan.indexed["saved"])
            let added = try XCTUnwrap(plan.indexed["new"])
            XCTAssertEqual(saved.origin, CGPoint(x: 48, y: 50))
            let size = WorkflowCanvasPlan.cardSize
            XCTAssertFalse(CGRect(origin: saved.origin, size: size).intersects(CGRect(origin: added.origin, size: size)))
        }
    }

    func testDecisionWiresLeaveTheCenterOfEachOutcomeAndMeetTheTargetBoundary() {
        let nodes: [JSONValue] = [
            .object(["id": .string("source"), "kind": .string("decision")]),
            .object(["id": .string("yes"), "kind": .string("output")]),
            .object(["id": .string("no"), "kind": .string("output")]),
        ]
        let edges: [JSONValue] = [("approve", "yes"), ("reject", "no")].map { outcome, to in
            .object(["from": .string("source"), "to": .string(to), "outcome": .string(outcome)])
        }
        for compact in [true, false] {
            let plan = WorkflowCanvasPlan(["nodes": .array(nodes), "edges": .array(edges)], overrides: [:], compact: compact)
            let source = plan.frames[0]
            for (index, wire) in plan.wires.enumerated() {
                let x = source.minX + source.width * (CGFloat(index) + 0.5) / 2
                XCTAssertEqual(wire.points.first, CGPoint(x: x, y: source.maxY))
                let target = plan.frames[index + 1]
                XCTAssertEqual(wire.points.last, compact ? CGPoint(x: target.midX, y: target.minY) : CGPoint(x: target.minX, y: target.midY))
                XCTAssertTrue(zip(wire.points, wire.points.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y })
            }
        }
    }

    func testPendingOutcomeIsDistinctFromStepHighlightInTheOverviewCache() throws {
        let data = Data(#"{"nodes":[{"id":"in"},{"id":"gate","kind":"decision"},{"id":"yes"},{"id":"no"}],"edges":[{"from":"in","to":"gate","outcome":"success"},{"from":"gate","to":"yes","outcome":"approve"},{"from":"gate","to":"no","outcome":"reject"}]}"#.utf8)
        let graph = try JSONDecoder().decode([String: JSONValue].self, from: data)
        let plan = WorkflowCanvasPlan(graph, overrides: [:], compact: false)
        let selected = WorkflowWireHighlight(selected: "gate", connection: nil, plan: plan)
        for (outcome, expected) in [("approve", "yes"), ("reject", "no")] {
            let connection = WorkflowGraphConnection(documentId: "doc", from: "gate", outcome: outcome)
            let pending = WorkflowWireHighlight(selected: "gate", connection: connection, plan: plan)
            XCTAssertNotEqual(pending, selected)
            XCTAssertEqual(plan.wires.filter { pending.includes($0.edge) }.map(\.edge.target), [expected])
        }
        XCTAssertTrue(plan.wires.allSatisfy { selected.includes($0.edge) })
    }

    func testCloseCardsKeepTheWireBetweenItsPortsInBothDirections() throws {
        let size = WorkflowCanvasPlan.cardSize
        let upper = CGRect(origin: .zero, size: size)
        let lower = upper.offsetBy(dx: 10, dy: size.height + 8)
        for (source, target) in [(upper, lower), (lower, upper)] {
            let points = WorkflowCanvasGeometry.connection(
                from: CGPoint(x: source.midX, y: source.midY), to: CGPoint(x: target.midX, y: target.midY),
                card: size, frames: [upper, lower], lane: 1, offset: size.width / 4, horizontal: false)
            let downward = source.minY < target.minY
            XCTAssertEqual(points.first, CGPoint(x: source.midX + size.width / 4, y: source.maxY))
            let tip = try XCTUnwrap(points.last)
            XCTAssertEqual(tip, CGPoint(x: target.midX, y: downward ? target.minY : target.maxY))
            let before = try XCTUnwrap(points.dropLast().last)
            XCTAssertEqual(before.x, tip.x)
            XCTAssertTrue(downward ? before.y < tip.y : before.y > tip.y)
            for (a, b) in zip(points, points.dropFirst()) {
                XCTAssertTrue(a.x == b.x || a.y == b.y)
                for frame in [source, target] {
                    let interior = frame.insetBy(dx: 0.01, dy: 0.01)
                    let segment = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                         width: max(0.001, abs(a.x - b.x)), height: max(0.001, abs(a.y - b.y)))
                    XCTAssertFalse(segment.intersects(interior))
                }
            }
        }
    }

    func testTouchingCardsRouteToAnExposedInlet() throws {
        let first = CGRect(x: 0, y: 0, width: 100, height: 60)
        for second in [first.offsetBy(dx: 0, dy: first.height), first.offsetBy(dx: first.width, dy: 0)] {
            let points = WorkflowCanvasGeometry.connection(
                from: CGPoint(x: first.midX, y: first.midY), to: CGPoint(x: second.midX, y: second.midY),
                card: first.size, frames: [first, second], lane: 0, offset: 0)
            let tip = try XCTUnwrap(points.last)
            let before = try XCTUnwrap(points.dropLast().last)
            XCTAssertGreaterThanOrEqual(hypot(tip.x - before.x, tip.y - before.y), 8)
            XCTAssertTrue(tip.x == second.minX || tip.x == second.maxX || tip.y == second.minY || tip.y == second.maxY)
            let midpoint = CGPoint(x: (tip.x + before.x) / 2, y: (tip.y + before.y) / 2)
            XCTAssertFalse(first.contains(midpoint) || second.contains(midpoint))
        }
    }

    func testCollapsedGroupKeepsEntryAndExternalRoutesAndCanBeRevealedLocally() throws {
        let data = Data(#"{"entry":"a","nodes":[{"id":"a"},{"id":"b"},{"id":"c"},{"id":"@group/work"}],"edges":[{"id":"ab","from":"a","outcome":"success","to":"b"},{"id":"bc","from":"b","outcome":"approve","to":"c","future":true}],"groups":[{"id":"work","label":"Review","nodeIds":["a","b"],"collapsed":true}]}"#.utf8)
        let graph = try JSONDecoder().decode([String: JSONValue].self, from: data)
        let view = WorkflowGroupProjection(graph)
        XCTAssertEqual(view.nodes.count, 3)
        XCTAssertEqual(view.members.count, 2)
        let card = try XCTUnwrap(view.members["b"])
        XCTAssertEqual(view.entry, card)
        XCTAssertNotEqual(card, "@group/work")
        XCTAssertEqual(view.edges.map { $0["from"] }, [.string(card)])
        XCTAssertEqual(view.edges.first?["future"], .bool(true))
        XCTAssertEqual(view.edges.first?["outcome"], .string("approve"))
        let expanded = WorkflowGroupProjection(graph, overrides: ["work": false])
        XCTAssertTrue(expanded.members.isEmpty)
        XCTAssertEqual(expanded.edges.count, 2)
        XCTAssertEqual(graph["groups"]?.arrayValue?.first?.objectValue?["collapsed"], .bool(true))
    }

    func testFullRegionalRenderPlanCachesAllRoutesDuringNavigation() {
        var nodes: [JSONValue] = []
        var edges: [JSONValue] = []
        var layout: [String: JSONValue] = [:]
        func node(_ id: String, _ kind: String, _ x: Double, _ y: Double) {
            nodes.append(.object(["id": .string(id), "kind": .string(kind), "label": .string(id)]))
            layout[id] = .object(["x": .number(x), "y": .number(y)])
        }
        func edge(_ from: String, _ to: String, _ outcome: String) {
            edges.append(.object(["id": .string(from + outcome), "from": .string(from), "to": .string(to), "outcome": .string(outcome)]))
        }
        func id(_ depth: Int, _ index: Int) -> String { depth == 7 ? "route-" + String(index) : "gate-" + String((1 << depth) + index) }
        node("intake", "transform", 32, 128 * 72)
        edge("intake", id(0, 0), "success")
        for depth in 0...7 {
            let breadth = 1 << depth
            for index in 0..<breadth {
                let name = id(depth, index)
                node(name, depth == 7 ? "output" : "condition", Double(32 + (depth + 1) * 340), (Double(index) + 0.5) * 128 / Double(breadth) * 144)
                if depth < 7 { edge(name, id(depth + 1, index * 2), "false"); edge(name, id(depth + 1, index * 2 + 1), "true") }
            }
        }
        let graph: [String: JSONValue] = ["entry": .string("intake"), "nodes": .array(nodes), "edges": .array(edges), "layout": .object(layout)]
        let cache = WorkflowCanvasPlanCache()
        let begin = ProcessInfo.processInfo.systemUptime
        let plan = cache.plan(for: graph, compact: true)
        let ready = ProcessInfo.processInfo.systemUptime
        XCTAssertEqual(plan.cards.count, 256)
        XCTAssertEqual(plan.wires.count, 255)
        XCTAssertEqual(plan.cards.filter { $0.kind == "output" }.count, 128)
        XCTAssertTrue(plan.wires.allSatisfy { $0.points.count >= 2 && !$0.bounds.isNull })
        XCTAssertEqual(plan.horizontal, true)
        for _ in 0..<1000 { XCTAssertTrue(cache.plan(for: graph, compact: true) === plan) }
        let cached = ProcessInfo.processInfo.systemUptime
        var moved = [Int]()
        plan.movedWires(drag: "route-127", delta: CGSize(width: -12, height: 8)) { index, wire in
            moved.append(index)
            XCTAssertEqual(wire.edge.target, "route-127")
            XCTAssertNotEqual(wire.points, plan.wires[index].points)
        }
        XCTAssertEqual(moved.count, 1)
        print("REGIONAL_PERF coldMs=\((ready-begin)*1000) cached1000Ms=\((cached-ready)*1000) incidentDragMs=\((ProcessInfo.processInfo.systemUptime-cached)*1000)")
    }


    func testReverseEdgeAndNegativeLayoutStayInsideScrollableCanvas() {
        let size = CGSize(width: 210, height: 112)
        let cards = [
            CGRect(origin: CGPoint(x: -240, y: -75), size: size),
            CGRect(origin: CGPoint(x: 18, y: -75), size: size),
            CGRect(origin: CGPoint(x: 290, y: -75), size: size),
        ]
        let bounds = WorkflowCanvasGeometry.bounds(origins: cards.map(\.origin), cardSize: size)
        let output = CGPoint(x: cards[2].maxX, y: cards[2].midY)
        let input = CGPoint(x: cards[0].minX, y: cards[0].midY)
        let path = WorkflowCanvasGeometry.route(output, input, cards, lane: 1)
        XCTAssertEqual(path.first, output)
        XCTAssertEqual(path.last, input)
        XCTAssertTrue(path.allSatisfy { bounds.contains($0) })
        for (a, b) in zip(path, path.dropFirst()) {
            XCTAssertTrue(a.x == b.x || a.y == b.y)
            let segment = CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
                                 width: max(0.1, abs(a.x - b.x)), height: max(0.1, abs(a.y - b.y)))
            XCTAssertFalse(segment.intersects(cards[1]))
        }
    }
}
