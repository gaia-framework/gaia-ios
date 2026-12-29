import Foundation
import GaiaSDK

struct WorkflowGroupProjection {
    let nodes: [[String: JSONValue]]
    let edges: [[String: JSONValue]]
    let members: [String: String]
    let groupsByCard: [String: String]
    let entry: String?

    init(_ graph: [String: JSONValue], overrides: [String: Bool] = [:]) {
        let nodes = graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let edges = graph["edges"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let groups = graph["groups"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let indexed = Set(nodes.compactMap { $0["id"]?.stringValue })
        var occupied = indexed
        var members: [String: String] = [:]
        var lookup: [String: String] = [:]
        var cards: [[String: JSONValue]] = []
        for group in groups {
            guard let id = group["id"]?.stringValue, overrides[id] ?? group["collapsed"]?.boolValue ?? false else { continue }
            let ids = (group["nodeIds"]?.arrayValue?.compactMap(\.stringValue) ?? []).filter { indexed.contains($0) && members[$0] == nil }
            guard let first = ids.first else { continue }
            var key = "@group/" + id
            while occupied.contains(key) { key += "/" }
            occupied.insert(key)
            lookup[key] = id
            ids.forEach { members[$0] = key }
            cards.append(["id": .string(key), "kind": .string("Group"), "label": group["label"] ?? .string(id),
                "originId": .string(first), "count": .number(Double(ids.count))])
        }
        self.nodes = nodes.filter { members[$0["id"]?.stringValue ?? ""] == nil } + cards
        self.edges = edges.compactMap { edge in
            guard let source = edge["from"]?.stringValue, let target = edge["to"]?.stringValue else { return nil }
            let from = members[source] ?? source
            let to = members[target] ?? target
            guard from != to else { return nil }
            return edge.merging(["from": .string(from), "to": .string(to)]) { _, projected in projected }
        }
        self.members = members
        self.groupsByCard = lookup
        self.entry = graph["entry"]?.stringValue.map { members[$0] ?? $0 }
    }
}

/// Scroll offsets are in points. Frames and connector routes use unscaled graph coordinates.
struct WorkflowCanvasViewport {
    let size: CGSize
    let extent: CGSize
    let zoom: CGFloat
    let scroll: CGPoint

    var origin: CGPoint {
        CGPoint(x: scroll.x - max(0, (size.width - extent.width * zoom) / 2),
                y: scroll.y - max(0, (size.height - extent.height * zoom) / 2))
    }

    func graphPoint(at location: CGPoint) -> CGPoint {
        CGPoint(x: (location.x + origin.x) / zoom, y: (location.y + origin.y) / zoom)
    }

    func offset(keeping location: CGPoint, at scale: CGFloat) -> CGPoint {
        let point = graphPoint(at: location)
        return CGPoint(x: max(0, point.x * scale - location.x),
                       y: max(0, point.y * scale - location.y))
    }
}

struct WorkflowCanvasZoom {
    let fit: CGFloat
    var range: ClosedRange<CGFloat> { min(0.005, fit)...2.5 }

    init(viewport: CGSize, extent: CGSize) {
        let ratio = min(viewport.width / extent.width, viewport.height / extent.height)
        fit = ratio.isFinite && ratio > 0 ? min(1, ratio) : 1
    }

    func constrained(_ proposed: CGFloat) -> CGFloat {
        min(range.upperBound, max(range.lowerBound, proposed))
    }
}

enum WorkflowCanvasGeometry {
    /// Leave room for reverse edges and for panning past a node at the edge of the layout.
    static func bounds(origins: [CGPoint], cardSize: CGSize) -> CGRect {
        let margin: CGFloat = 44
        let x = min(0, (origins.map(\.x).min() ?? margin) - margin)
        let y = min(0, (origins.map(\.y).min() ?? margin) - margin)
        return CGRect(x: x, y: y,
            width: max(360, (origins.map(\.x).max() ?? 0) + cardSize.width + margin - x),
            height: max(180, (origins.map(\.y).max() ?? 0) + cardSize.height + margin - y))
    }

    static func positions(_ graph: [String: JSONValue], vertical: Bool = false) -> [String: CGPoint] {
        let ids = graph["nodes"]?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue } ?? []
        var degree = Dictionary(ids.map { ($0, 0) }, uniquingKeysWith: { first, _ in first })
        var children: [String: [String]] = [:]
        for edge in graph["edges"]?.arrayValue ?? [] {
            guard let source = edge.objectValue?["from"]?.stringValue, let target = edge.objectValue?["to"]?.stringValue,
                  degree[source] != nil, degree[target] != nil, !children[source, default: []].contains(target) else { continue }
            children[source, default: []].append(target)
            degree[target, default: 0] += 1
        }
        let entry = graph["entry"]?.stringValue
        var order = ids.filter { $0 == entry && degree[$0] == 0 } + ids.filter { $0 != entry && degree[$0] == 0 }
        var levels: [String: Int] = [:]
        var index = 0
        while index < order.count {
            let id = order[index]
            index += 1
            for child in children[id] ?? [] {
                levels[child] = max(levels[child] ?? 0, (levels[id] ?? 0) + 1)
                degree[child, default: 0] -= 1
                if degree[child] == 0 { order.append(child) }
            }
        }
        let visited = Set(order)
        order.append(contentsOf: ids.filter { !visited.contains($0) })
        let columns = Dictionary(grouping: order) { levels[$0] ?? 0 }
        let tallest = columns.values.map(\.count).max() ?? 0
        var result: [String: CGPoint] = [:]
        for (column, items) in columns {
            for (row, id) in items.enumerated() {
                let offset = CGFloat(tallest - items.count) / 2 + CGFloat(row)
                result[id] = vertical
                    ? CGPoint(x: 48 + 258 * offset, y: CGFloat(50 + 166 * column))
                    : CGPoint(x: CGFloat(48 + 348 * column), y: 50 + 206 * offset)
            }
        }
        return result
    }

    static func connection(from center: CGPoint, to target: CGPoint, card: CGSize, frames: [CGRect],
        lane: CGFloat, offset: CGFloat, horizontal: Bool? = nil) -> [CGPoint] {
        let dx = target.x - center.x
        let dy = target.y - center.y
        let across = horizontal ?? (abs(dx) / card.width >= abs(dy) / card.height)
        let source = CGPoint(x: center.x + offset, y: center.y + card.height / 2)
        let direction = across ? CGVector(dx: dx >= 0 ? 1 : -1, dy: 0) : CGVector(dx: 0, dy: dy >= 0 ? 1 : -1)
        func path(entering side: CGVector) -> [CGPoint] {
            let inlet = CGPoint(x: target.x - side.dx * card.width / 2, y: target.y - side.dy * card.height / 2)
            return route(source, inlet, frames, lane: lane, exit: CGVector(dx: 0, dy: 1), entry: side)
        }
        let preferred = path(entering: direction)
        guard preferred.count >= 2, preferred.last == preferred.dropLast().last else { return preferred }
        // A touching card covers the inlet. Use an exposed side so the arrow has room to point into the target.
        let perpendicular = CGVector(dx: -direction.dy, dy: direction.dx)
        for side in [perpendicular, CGVector(dx: -perpendicular.dx, dy: -perpendicular.dy),
                     CGVector(dx: -direction.dx, dy: -direction.dy)] {
            let alternate = path(entering: side)
            if alternate.count >= 2, alternate.last != alternate.dropLast().last { return alternate }
        }
        return preferred
    }

    static func route(_ output: CGPoint, _ input: CGPoint, _ cards: [CGRect], lane: CGFloat,
                      exit: CGVector = CGVector(dx: 1, dy: 0), entry: CGVector = CGVector(dx: 1, dy: 0)) -> [CGPoint] {
        let preferredClearance = 15 + lane * 4
        // Leave room for the bend on each side of a narrow gap between cards.
        func stubLength(from port: CGPoint, toward direction: CGVector) -> CGFloat {
            cards.reduce(preferredClearance) { length, rect in
                let gap: CGFloat
                if direction.dx != 0 {
                    guard (rect.minY...rect.maxY).contains(port.y) else { return length }
                    gap = direction.dx > 0 ? rect.minX - port.x : port.x - rect.maxX
                } else {
                    guard (rect.minX...rect.maxX).contains(port.x) else { return length }
                    gap = direction.dy > 0 ? rect.minY - port.y : port.y - rect.maxY
                }
                return gap >= 0 ? min(length, gap / 2) : length
            }
        }
        let outbound = stubLength(from: output, toward: exit)
        let inbound = stubLength(from: input, toward: CGVector(dx: -entry.dx, dy: -entry.dy))
        let padding = min(9, outbound, inbound)
        let obstacles = cards.map { $0.insetBy(dx: -padding, dy: -padding) }
        let start = CGPoint(x: output.x + exit.dx * outbound, y: output.y + exit.dy * outbound)
        let end = CGPoint(x: input.x - entry.dx * inbound, y: input.y - entry.dy * inbound)
        func clear(_ a: CGPoint, _ b: CGPoint) -> Bool {
            !obstacles.contains { rect in
                if a.x == b.x {
                    return a.x > rect.minX && a.x < rect.maxX && max(a.y, b.y) > rect.minY && min(a.y, b.y) < rect.maxY
                }
                return a.y > rect.minY && a.y < rect.maxY && max(a.x, b.x) > rect.minX && min(a.x, b.x) < rect.maxX
            }
        }
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let across = [start, CGPoint(x: middle.x, y: start.y), CGPoint(x: middle.x, y: end.y), end]
        let down = [start, CGPoint(x: start.x, y: middle.y), CGPoint(x: end.x, y: middle.y), end]
        for path in (entry.dx == 0 ? [down, across] : [across, down]) {
            if zip(path, path.dropFirst()).allSatisfy({ clear($0.0, $0.1) }) { return [output] + path + [input] }
        }
        let xs = Set(obstacles.flatMap { [$0.minX, $0.maxX] } + [start.x, end.x]).sorted()
        let ys = Set(obstacles.flatMap { [$0.minY, $0.maxY] } + [start.y, end.y]).sorted()
        guard let x = xs.firstIndex(of: start.x), let y = ys.firstIndex(of: start.y) else { return [] }
        let first = y * xs.count + x
        var previous = [first: first]
        var pending = [first]
        var index = 0
        func point(_ cell: Int) -> CGPoint { CGPoint(x: xs[cell % xs.count], y: ys[cell / xs.count]) }
        while index < pending.count {
            let cell = pending[index]
            index += 1
            let position = point(cell)
            if position == end {
                var path = [input, end]
                var current = cell
                while current != first, let prior = previous[current] {
                    path.append(point(prior))
                    current = prior
                }
                path.append(output)
                return Array(path.reversed())
            }
            let column = cell % xs.count
            let row = cell / xs.count
            for (nx, ny) in [(column + 1, row), (column - 1, row), (column, row - 1), (column, row + 1)]
                where xs.indices.contains(nx) && ys.indices.contains(ny) {
                let next = ny * xs.count + nx
                guard previous[next] == nil, clear(position, point(next)) else { continue }
                previous[next] = cell
                pending.append(next)
            }
        }
        return []
    }
}

func stepPorts(_ node: [String: JSONValue]) -> [String] {
    switch node["kind"]?.stringValue {
    case "output": return []
    case "condition": return ["true", "false"]
    case "decision": return node["timeoutMs"] == nil ? ["approve", "reject"] : ["approve", "reject", "timeout"]
    default: return ["success"]
    }
}

struct WorkflowGraphConnection {
    let documentId: String
    let from: String
    let outcome: String

    func isAvailable(in graph: [String: JSONValue], documentId: String, editable: Bool) -> Bool {
        guard editable, documentId == self.documentId,
              let source = node(from, in: graph) else { return false }
        return stepPorts(source).contains(outcome)
    }

    func routedEdges(to target: String, in graph: [String: JSONValue], documentId: String, editable: Bool) -> [JSONValue]? {
        guard target != from, node(target, in: graph) != nil,
              isAvailable(in: graph, documentId: documentId, editable: editable) else { return nil }
        var edges = graph["edges"]?.arrayValue ?? []
        let index = edges.firstIndex {
            $0.objectValue?["from"] == .string(from) && $0.objectValue?["outcome"] == .string(outcome)
        }
        var edge = index.flatMap { edges[$0].objectValue } ?? ["id": .string(UUID().uuidString)]
        edge["from"] = .string(from)
        edge["to"] = .string(target)
        edge["outcome"] = .string(outcome)
        if let index { edges[index] = .object(edge) } else { edges.append(.object(edge)) }
        return edges
    }

    private func node(_ id: String, in graph: [String: JSONValue]) -> [String: JSONValue]? {
        graph["nodes"]?.arrayValue?.first { $0.objectValue?["id"] == .string(id) }?.objectValue
    }
}

struct WorkflowRenderCard: Identifiable {
    let id: String
    let label: String
    let kind: String
    let outcomes: [String]
    let origin: CGPoint
    let groupId: String?
    let memberCount: Int
}

struct WorkflowRenderEdge {
    let source: String
    let target: String
    let lane: CGFloat
    let offset: CGFloat
}

enum WorkflowWireHighlight: Equatable {
    case step(String)
    case outcome(source: String, lane: Int?)

    init(selected: String, connection: WorkflowGraphConnection?, plan: WorkflowCanvasPlan) {
        if let connection {
            self = .outcome(source: connection.from, lane: plan.indexed[connection.from]?.outcomes.firstIndex(of: connection.outcome))
        } else {
            self = .step(selected)
        }
    }

    func includes(_ edge: WorkflowRenderEdge) -> Bool {
        switch self {
        case .step(let id): return edge.source == id || edge.target == id
        case let .outcome(source, lane): return edge.source == source && lane == Int(edge.lane)
        }
    }
}

struct WorkflowRenderWire {
    let edge: WorkflowRenderEdge
    let points: [CGPoint]
    let bounds: CGRect
}

final class WorkflowCanvasPlan {
    static let cardSize = CGSize(width: 210, height: 112)
    let visual: WorkflowGroupProjection
    let cards: [WorkflowRenderCard]
    let indexed: [String: WorkflowRenderCard]
    let bounds: CGRect
    let frames: [CGRect]
    let wires: [WorkflowRenderWire]
    let horizontal: Bool?
    private let cardIndices: [String: Int]
    private let incident: [String: [Int]]

    init(_ graph: [String: JSONValue], overrides: [String: Bool], compact: Bool) {
        let visual = WorkflowGroupProjection(graph, overrides: overrides)
        self.visual = visual
        let origins = Self.cardOrigins(graph, compact: compact)
        let memberCounts = Dictionary(grouping: visual.members.values, by: { $0 }).mapValues(\.count)
        let cards: [WorkflowRenderCard] = visual.nodes.compactMap { node in
            guard let id = node["id"]?.stringValue else { return nil }
            let key = node["originId"]?.stringValue ?? id
            let kind = node["kind"]?.stringValue ?? "Unknown"
            guard let origin = origins[key] else { return nil }
            return WorkflowRenderCard(id: id, label: node.workflowStepTitle, kind: kind,
                outcomes: visual.groupsByCard[id] == nil ? stepPorts(node) : [], origin: origin,
                groupId: visual.groupsByCard[id], memberCount: memberCounts[id] ?? 0)
        }
        self.cards = cards
        cardIndices = Dictionary(cards.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let indexed = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.indexed = indexed
        let bounds = WorkflowCanvasGeometry.bounds(origins: cards.map(\.origin), cardSize: Self.cardSize)
        self.bounds = bounds
        let frames = cards.map { Self.frame($0, origin: bounds.origin) }
        self.frames = frames
        let edges: [WorkflowRenderEdge] = visual.edges.compactMap { item in
            guard let from = indexed[item["from"]?.stringValue ?? ""], let to = indexed[item["to"]?.stringValue ?? ""] else { return nil }
            let lane = CGFloat(from.outcomes.firstIndex(of: item["outcome"]?.stringValue ?? "") ?? 0)
            let count = max(1, from.outcomes.count)
            let offset = ((lane + 0.5) / CGFloat(count) - 0.5) * Self.cardSize.width
            return WorkflowRenderEdge(source: from.id, target: to.id, lane: lane, offset: offset)
        }
        let horizontal = Self.preferredAxis(edges, indexed: indexed)
        self.horizontal = horizontal
        var incident: [String: [Int]] = [:]
        for (index, edge) in edges.enumerated() {
            incident[edge.source, default: []].append(index)
            if edge.source != edge.target { incident[edge.target, default: []].append(index) }
        }
        self.incident = incident
        self.wires = edges.map { edge in
            Self.route(edge, indexed: indexed, origin: bounds.origin, frames: frames, horizontal: horizontal)
        }
    }

    private static func cardOrigins(_ graph: [String: JSONValue], compact: Bool) -> [String: CGPoint] {
        let ids = graph["nodes"]?.arrayValue?.compactMap { $0.objectValue?["id"]?.stringValue } ?? []
        let layout = graph["layout"]?.objectValue ?? [:]
        var origins: [String: CGPoint] = [:]
        for id in ids {
            let raw = layout[id]?.objectValue
            if let x = number(raw?["x"]), let y = number(raw?["y"]) {
                origins[id] = CGPoint(x: x, y: y)
            }
        }
        let missing = ids.filter { origins[$0] == nil }
        guard !missing.isEmpty else { return origins }
        let fallback = WorkflowCanvasGeometry.positions(graph, vertical: layout.isEmpty && compact)
        guard !layout.isEmpty else { return fallback }

        // Reserve saved positions first, even for steps that come later in the document.
        var occupied = origins.values.map { CGRect(origin: $0, size: cardSize) }
        for id in missing {
            guard var point = fallback[id] else { continue }
            let raw = layout[id]?.objectValue
            let savedY = number(raw?["y"])
            point.x = number(raw?["x"]) ?? point.x
            point.y = savedY ?? point.y
            var frame = CGRect(origin: point, size: cardSize)
            let ordered = occupied.sorted { savedY == nil ? $0.maxY < $1.maxY : $0.maxX < $1.maxX }
            for obstacle in ordered where obstacle.intersects(frame) {
                if savedY == nil {
                    frame.origin.y = obstacle.maxY + 24
                } else {
                    frame.origin.x = obstacle.maxX + 24
                }
            }
            origins[id] = frame.origin
            occupied.append(frame)
        }
        return origins
    }

    private static func number(_ value: JSONValue?) -> CGFloat? {
        guard case .number(let value) = value, value.isFinite else { return nil }
        return CGFloat(value)
    }

    private static func preferredAxis(_ edges: [WorkflowRenderEdge], indexed: [String: WorkflowRenderCard]) -> Bool? {
        guard edges.count >= 4 else { return nil }
        var right = 0
        var down = 0
        for edge in edges {
            guard let a = indexed[edge.source], let b = indexed[edge.target] else { continue }
            if b.origin.x - a.origin.x >= cardSize.width { right += 1 }
            if b.origin.y - a.origin.y >= cardSize.height { down += 1 }
        }
        if right > down && right * 100 >= edges.count * 85 { return true }
        if down > right && down * 100 >= edges.count * 85 { return false }
        return nil
    }

    static func frame(_ card: WorkflowRenderCard, origin: CGPoint) -> CGRect {
        CGRect(x: card.origin.x - origin.x, y: card.origin.y - origin.y, width: cardSize.width, height: cardSize.height)
    }

    private static func route(_ edge: WorkflowRenderEdge, indexed: [String: WorkflowRenderCard], origin: CGPoint,
        frames: [CGRect], horizontal: Bool?, drag: String? = nil, delta: CGSize = .zero) -> WorkflowRenderWire {
        func center(_ id: String) -> CGPoint {
            let p = indexed[id]?.origin ?? .zero
            return CGPoint(x: p.x - origin.x + cardSize.width / 2 + (id == drag ? delta.width : 0),
                           y: p.y - origin.y + cardSize.height / 2 + (id == drag ? delta.height : 0))
        }
        let points = WorkflowCanvasGeometry.connection(from: center(edge.source), to: center(edge.target), card: cardSize,
            frames: frames, lane: edge.lane, offset: edge.offset, horizontal: horizontal)
        let bounds = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1))) }
        return WorkflowRenderWire(edge: edge, points: points, bounds: bounds)
    }

    /// Recalculate only the paths that follow the moving card. Other paths stay cached.
    func movedWires(drag: String, delta: CGSize, update: (Int, WorkflowRenderWire) -> Void) {
        guard let index = cardIndices[drag], let affected = incident[drag], delta != .zero else { return }
        var obstacles = frames
        obstacles[index] = obstacles[index].offsetBy(dx: delta.width, dy: delta.height)
        for i in affected {
            update(i, Self.route(wires[i].edge, indexed: indexed, origin: bounds.origin, frames: obstacles,
                                 horizontal: horizontal, drag: drag, delta: delta))
        }
    }
}

final class WorkflowCanvasPlanCache {
    private var previous: [String: JSONValue]?
    private var overrides: [String: Bool] = [:]
    private var compact: Bool?
    private var cached: WorkflowCanvasPlan?

    func plan(for graph: [String: JSONValue], overrides: [String: Bool] = [:], compact: Bool = false) -> WorkflowCanvasPlan {
        if let cached, self.compact == compact, self.overrides == overrides, previous == graph { return cached }
        let plan = WorkflowCanvasPlan(graph, overrides: overrides, compact: compact)
        previous = graph
        self.overrides = overrides
        self.compact = compact
        cached = plan
        return plan
    }
}
