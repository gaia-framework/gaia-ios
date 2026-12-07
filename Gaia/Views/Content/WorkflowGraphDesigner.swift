import GaiaSDK
import SwiftUI

/// Layout coordinates use the same unscaled canvas units as GAIA's web and desktop editors.
struct WorkflowGraphDesigner: View {
    let documentId: String
    @Binding var graph: [String: JSONValue]
    @Binding var selected: String
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    let editable: Bool
    let inspect: () -> Void

    @State private var zoom: CGFloat = 1
    @State private var pinchStart: CGFloat?
    @State private var connection: WorkflowGraphConnection?
    @State private var dragging: String?
    @State private var translation = CGSize.zero
    @State private var outlineOpen = false
    @State private var managingGroups = false
    @State private var focusSerial = 0

    private typealias Card = WorkflowRenderCard
    private let cardSize = WorkflowCanvasPlan.cardSize
    @State private var cache = WorkflowCanvasPlanCache()
    @State private var drawing = WorkflowWireDrawingCache()
    @State private var compactTitles = WorkflowOverviewTitles()
    @State private var visibleRegion = CGRect.zero
    @State private var canvasSize = CGSize.zero

    @State private var viewingGroups: [String: Bool] = [:]

    private var groups: [[String: JSONValue]] {
        graph["groups"]?.arrayValue?.compactMap(\.objectValue) ?? []
    }

    private func isCollapsed(_ group: [String: JSONValue]) -> Bool {
        viewingGroups[group["id"]?.stringValue ?? ""] ?? group["collapsed"]?.boolValue ?? false
    }

    private var stepNodes: [[String: JSONValue]] { graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? [] }

    private func toggle(_ id: String, collapsed: Bool) {
        if editable {
            viewingGroups.removeValue(forKey: id)
            let updated = groups.map { group -> JSONValue in
                guard group["id"]?.stringValue == id else { return .object(group) }
                var changed = group
                changed["collapsed"] = .bool(collapsed)
                return .object(changed)
            }
            graph["groups"] = .array(updated)
        } else {
            viewingGroups[id] = collapsed
        }
    }

    var body: some View {
        GeometryReader { viewport in
            let plan = cache.plan(for: graph, overrides: viewingGroups, compact: sizeClass == .compact)
            let nodes = plan.cards, indexed = plan.indexed
            let origin = plan.bounds.origin, extent = plan.bounds.size
            let visible = visibleWorld(viewport.size)
            let overview = nodes.count > 64 && zoom < 0.7
            let detailed = overview ? [] : nodes.filter { nodes.count <= 64 || $0.id == dragging || WorkflowCanvasPlan.frame($0, origin: origin).intersects(visible) }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(graphSummary(plan.visual.members.count)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Find step") { outlineOpen = true }
                    Menu("Groups") {
                        if editable { Button("Manage groups") { managingGroups = true } }
                        ForEach(groups, id: \.selfIdentifier) { group in
                            let name = group["label"]?.stringValue ?? group.selfIdentifier
                            let collapsed = isCollapsed(group)
                            Button((collapsed ? "Expand " : "Collapse ") + name) {
                                toggle(group.selfIdentifier, collapsed: !collapsed)
                            }
                        }
                    }.disabled(groups.isEmpty && !editable)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        controls(viewport.size, extent)
                        connectionControl(indexed[selected])
                        Spacer()
                    }
                    VStack(alignment: .leading) {
                        controls(viewport.size, extent)
                        connectionControl(indexed[selected])
                    }
                }
                if let connection { Text("Choose the destination for “\(connection.outcome)”.").font(.caption) }
                if let active = indexed[selected], active.label.count > 38 || nodes.count > 64 {
                    Text(active.label).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                }
                ScrollViewReader { reader in
                    ScrollView([.horizontal, .vertical]) {
                        ZStack(alignment: .topLeading) {
                            if let active = indexed[selected] {
                                Color.clear.frame(width: 1, height: 1)
                                    .position(center(active, origin: origin))
                                    .id(active.id)
                                    .accessibilityHidden(true)
                            }
                            if overview, zoom >= 0.2, editable, let active = indexed[selected], active.groupId == nil {
                                Image(systemName: "line.3.horizontal").font(.system(size: 10 / zoom))
                                    .padding(4 / zoom).background(.regularMaterial, in: Capsule())
                                    .position(x: center(active, origin: origin).x + cardSize.width / 2 - 9 / zoom,
                                              y: center(active, origin: origin).y - cardSize.height / 2)
                                    .highPriorityGesture(drag(active)).accessibilityLabel("Move " + active.label)
                            }
                            ForEach(detailed) { card in
                                cardView(card, entry: plan.visual.entry)
                                    .frame(width: cardSize.width, height: cardSize.height)
                                    .position(center(card, origin: origin))
                            }
                        }
                        .frame(width: extent.width, height: extent.height, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .scaleEffect(zoom, anchor: .topLeading)
                        .frame(width: extent.width * zoom, height: extent.height * zoom, alignment: .topLeading)
                    }
                    .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in visibleRegion = rect }
                    .background(alignment: .topLeading) { wires(plan, region: visible, overview: overview) }
                    .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                        guard overview else { return }
                        let point = CGPoint(x: (tap.location.x + visibleRegion.minX) / zoom, y: (tap.location.y + visibleRegion.minY) / zoom)
                        if let card = nodes.last(where: { WorkflowCanvasPlan.frame($0, origin: origin).contains(point) }) { choose(card) }
                    })
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                        canvasSize = newSize
                    }
                    .accessibilityIdentifier("workflow-canvas")
                    .onChange(of: focusSerial) { _, _ in reader.scrollTo(selected, anchor: .center) }
                    .onAppear {
                        if nodes.count > 8 { zoom = fitScale(viewport.size, extent) }
                    }
                    .simultaneousGesture(MagnifyGesture().onChanged { value in
                        let initial = pinchStart ?? zoom
                        pinchStart = initial
                        zoom = max(0.005, min(2.5, initial * value.magnification))
                    }.onEnded { _ in pinchStart = nil })
                    .onChange(of: selected) { _, id in
                        if dragging == nil { reader.scrollTo(id, anchor: .center) }
                    }
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .sheet(isPresented: $outlineOpen) {
                WorkflowDiagramOutline(graph: graph) { id in
                    for group in groups where group["nodeIds"]?.arrayValue?.contains(.string(id)) == true {
                        viewingGroups[group.selfIdentifier] = false
                    }
                    selected = id
                    zoom = max(0.85, zoom)
                    focusSerial += 1
                    outlineOpen = false
                }
            }
            .sheet(isPresented: $managingGroups) { WorkflowDiagramGroups(graph: $graph) }
            .onChange(of: connection?.isAvailable(in: graph, documentId: documentId, editable: editable)) { _, available in
                if available == false { connection = nil }
            }
        }
    }

    private func graphSummary(_ hidden: Int) -> String {
        let steps = stepNodes.count, connections = graph["edges"]?.arrayValue?.count ?? 0
        return "\(steps) step" + (steps == 1 ? "" : "s") + (hidden == 0 ? "" : " · \(hidden) hidden")
            + " · \(connections) connection" + (connections == 1 ? "" : "s")
    }

    private func fitScale(_ viewport: CGSize, _ extent: CGSize) -> CGFloat {
        let area = canvasSize == .zero ? CGSize(width: viewport.width, height: max(100, viewport.height - 95)) : canvasSize
        return max(0.005, min(1, min(area.width / extent.width, area.height / extent.height)))
    }

    private func controls(_ viewport: CGSize, _ extent: CGSize) -> some View {
        HStack(spacing: 4) {
            Button {
                zoom = max(0.005, zoom - 0.25)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .accessibilityLabel("Zoom out")
            Text(Double(zoom).formatted(.percent.precision(.fractionLength(0)))).font(.caption.monospacedDigit())
            Button {
                zoom = min(2.5, zoom + 0.25)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel("Zoom in")
            if editable {
                Menu("Arrange") {
                    Button("Left to right") { arrange(vertical: false) }
                    Button("Top to bottom") { arrange(vertical: true) }
                }
            }
            Button("Fit") { zoom = fitScale(viewport, extent) }
            Button("Focus") {
                for group in groups where group["nodeIds"]?.arrayValue?.contains(.string(selected)) == true {
                    viewingGroups[group.selfIdentifier] = false
                }
                zoom = max(1, zoom)
                focusSerial += 1
            }.disabled(!stepNodes.contains { $0.selfIdentifier == selected })
            .accessibilityHint("Center the selected step at reading size")
        }
        .buttonStyle(.borderless)
    }

    private func arrange(vertical: Bool) {
        var layout = graph["layout"]?.objectValue ?? [:]
        for (id, point) in WorkflowCanvasGeometry.positions(graph, vertical: vertical) {
            var position = layout[id]?.objectValue ?? [:]
            position["x"] = .number(Double(point.x))
            position["y"] = .number(Double(point.y))
            layout[id] = .object(position)
        }
        graph["layout"] = .object(layout)
    }

    @ViewBuilder private func connectionControl(_ selectedCard: Card?) -> some View {
        if connection != nil {
            Button("Cancel connection") { connection = nil }
        } else if let card = selectedCard {
            HStack {
                Button("Inspect", action: inspect)
                if editable && !card.outcomes.isEmpty {
                    Menu("Connect") {
                        ForEach(card.outcomes, id: \.self) { outcome in
                            Button(outcome.capitalized) { beginConnection(from: card.id, outcome: outcome) }
                        }
                    }
                }
            }
            .buttonStyle(.borderless)
        }
    }

    private func center(_ card: Card, origin: CGPoint) -> CGPoint {
        let offset = dragging == card.id ? translation : .zero
        return CGPoint(
            x: card.origin.x - origin.x + offset.width + cardSize.width / 2,
            y: card.origin.y - origin.y + offset.height + cardSize.height / 2)
    }

    private func visibleWorld(_ viewport: CGSize) -> CGRect {
        let area = visibleRegion.isEmpty ? CGRect(origin: .zero, size: viewport) : visibleRegion
        return CGRect(x: area.minX / zoom, y: area.minY / zoom, width: area.width / zoom, height: area.height / zoom)
            .insetBy(dx: -30 / zoom, dy: -30 / zoom)
    }

    private func wires(_ plan: WorkflowCanvasPlan, region: CGRect, overview: Bool) -> some View {
        let paths = drawing.paths(for: plan, drag: dragging, delta: translation)
        let fit = overview && zoom < 0.16 && dragging == nil ? drawing.fit(plan, selected: selected) : nil
        return Canvas { context, _ in
            context.translateBy(x: -visibleRegion.minX, y: -visibleRegion.minY)
            context.scaleBy(x: zoom, y: zoom)
            if let fit {
                paintFit(fit, plan: plan, context: context)
                return
            }
            for item in paths where item.wire.bounds.intersects(region) {
                let highlighted = item.wire.edge.source == selected || item.wire.edge.target == selected
                let color: Color = highlighted ? .accentColor : Color(uiColor: .secondaryLabel)
                context.stroke(item.line, with: .color(color),
                    style: StrokeStyle(lineWidth: max(1, (highlighted ? 2.5 : (overview ? 0.55 : 1.5)) / zoom), lineJoin: .round))
                guard zoom >= 0.16 else { continue }
                context.fill(item.arrow, with: .color(color))
                context.fill(item.port, with: .color(color))
            }
            if overview {
                for (card, resting) in zip(plan.cards, plan.frames) {
                    let frame = card.id == dragging ? resting.offsetBy(dx: translation.width, dy: translation.height) : resting
                    guard frame.intersects(region) else { continue }
                    let path = Path(roundedRect: frame, cornerRadius: 9)
                    let ink: Color = card.kind == "output" ? .green : (card.kind == "condition" ? .orange : .accentColor)
                    let active = card.id == selected
                    context.fill(path, with: .color(active ? .accentColor.opacity(0.18) : Color(uiColor: .systemBackground)))
                    context.stroke(path, with: .color(active ? .accentColor : Color(uiColor: .secondaryLabel)),
                        lineWidth: (active ? 1.4 : 0.65) / zoom)
                    let accent = CGRect(x: frame.minX + 5, y: frame.minY + 5,
                        width: max(2.5, 0.7 / zoom), height: frame.height - 10)
                    context.fill(Path(roundedRect: accent, cornerRadius: 2), with: .color(ink))
                    if frame.width * zoom >= 32 && frame.height * zoom >= 14 {
                        drawCompactTitle(card.label, in: frame.insetBy(dx: 10, dy: 4), context: context)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func paintFit(_ fit: WorkflowFitDrawing, plan: WorkflowCanvasPlan, context: GraphicsContext) {
        let outline = Color(uiColor: .secondaryLabel)
        context.stroke(fit.wires, with: .color(outline), lineWidth: 0.55 / zoom)
        context.stroke(fit.highlight, with: .color(.accentColor), lineWidth: 2 / zoom)
        context.fill(fit.cards, with: .color(Color(uiColor: .systemBackground)))
        context.stroke(fit.cards, with: .color(outline), lineWidth: 0.65 / zoom)
        for (kind, rail) in fit.rails {
            let ink: Color = kind == "output" ? .green : (kind == "condition" ? .orange : .accentColor)
            context.stroke(rail, with: .color(ink), lineWidth: 0.7 / zoom)
        }
        if let active = plan.indexed[selected] {
            let frame = WorkflowCanvasPlan.frame(active, origin: plan.bounds.origin)
            let path = Path(roundedRect: frame, cornerRadius: 9)
            context.fill(path, with: .color(.accentColor.opacity(0.18)))
            context.stroke(path, with: .color(.accentColor), lineWidth: 1.4 / zoom)
        }
    }

    private func drawCompactTitle(_ title: String, in frame: CGRect, context: GraphicsContext) {
        var clipped = context
        clipped.clip(to: Path(frame))
        let lines = compactTitles.resolve(title, width: frame.width, zoom: zoom, dark: colorScheme == .dark,
            locale: locale.identifier, context: context)
        if let tail = lines.tail, frame.height * zoom >= 23 {
            let upper = CGRect(x: frame.minX, y: frame.midY - 10.5 / zoom, width: frame.width, height: 11 / zoom)
            let lower = CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: 11 / zoom)
            clipped.draw(lines.head, in: upper)
            clipped.draw(tail, in: lower)
        } else {
            clipped.draw(lines.whole, in: frame)
        }
    }

    private func cardView(_ card: Card, entry: String?) -> some View {
        HStack(spacing: 4) {
            Button {
                choose(card)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Label(card.label, systemImage: symbol(for: card.kind)).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(card.groupId == nil ? (entry == card.id ? "Entry · \(card.kind)" : card.kind)
                        : "\(card.memberCount) " + (card.memberCount == 1 ? "step" : "steps"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
                guard editable && card.groupId == nil else { return .ignored }
                selected = card.id
                switch key.key {
                case .leftArrow: move(card, dx: -16, dy: 0)
                case .rightArrow: move(card, dx: 16, dy: 0)
                case .upArrow: move(card, dx: 0, dy: -16)
                case .downArrow: move(card, dx: 0, dy: 16)
                default: return .ignored
                }
                return .handled
            }
            .accessibilityLabel(card.label)
            .accessibilityIdentifier("workflow-node-" + card.id)
            .accessibilityValue(selected == card.id ? "Selected, \(card.kind)" : card.kind)
            .accessibilityHint(connection == nil ? "Select this step" : "Connect to this step")
            if editable && card.groupId == nil {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .highPriorityGesture(drag(card))
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, card.outcomes.isEmpty ? 8 : 55)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(
                selected == card.id ? Color.accentColor : Color.secondary.opacity(0.45),
                lineWidth: selected == card.id ? 2.5 : 1)
        )
        .overlay(alignment: .trailing) {
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(card.outcomes, id: \.self) { outcome in
                    Button(outcome.capitalized) {
                        selected = card.id
                        beginConnection(from: card.id, outcome: outcome)
                    }
                    .font(.caption2.weight(.medium))
                    .frame(height: 26)
                    .buttonStyle(.borderless)
                    .disabled(!editable)
                    .accessibilityLabel("Connect " + outcome + " from " + card.label)
                }
            }
            .padding(.trailing, 8)
        }
        .contextMenu {
            if let group = card.groupId {
                Button("Expand group") { toggle(group, collapsed: false) }
            } else {
                stepActions(card)
            }
        }
    }

    @ViewBuilder private func stepActions(_ card: Card) -> some View {
        Button("Inspect step") {
            selected = card.id
            inspect()
        }
        if editable {
            ForEach(card.outcomes, id: \.self) { outcome in
                Button("Connect \(outcome)") {
                    selected = card.id
                    beginConnection(from: card.id, outcome: outcome)
                }
            }
            Button("Move left") { move(card, dx: -32, dy: 0) }
            Button("Move right") { move(card, dx: 32, dy: 0) }
            Button("Move up") { move(card, dx: 0, dy: -32) }
            Button("Move down") { move(card, dx: 0, dy: 32) }
        }
    }

    private func symbol(for kind: String) -> String {
        let symbols = ["agent": "sparkles", "tool": "wrench.and.screwdriver", "device": "sensor",
            "condition": "arrow.triangle.branch", "decision": "person.badge.shield.checkmark",
            "timer": "timer", "notification": "bell", "parallel": "arrow.triangle.branch",
            "forEach": "repeat", "subworkflow": "point.3.connected.trianglepath.dotted",
            "Group": "folder", "output": "checkmark.circle"]
        return symbols[kind] ?? "arrow.left.arrow.right"
    }

    private func beginConnection(from source: String, outcome: String) {
        connection = WorkflowGraphConnection(documentId: documentId, from: source, outcome: outcome)
    }

    private func choose(_ card: Card) {
        if let group = card.groupId {
            toggle(group, collapsed: false)
            return
        }
        if let pending = connection {
            if let edges = pending.routedEdges(to: card.id, in: graph, documentId: documentId, editable: editable) {
                graph["edges"] = .array(edges)
            } else if pending.isAvailable(in: graph, documentId: documentId, editable: editable) {
                return
            }
            connection = nil
        }
        selected = card.id
    }

    private func drag(_ card: Card) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .onChanged { value in
                dragging = card.id
                translation = CGSize(width: value.translation.width / zoom, height: value.translation.height / zoom)
            }
            .onEnded { value in
                defer {
                    dragging = nil
                    translation = .zero
                }
                move(card, dx: value.translation.width / zoom, dy: value.translation.height / zoom)
            }
    }

    private func move(_ card: Card, dx: CGFloat, dy: CGFloat) {
        guard editable, card.groupId == nil else { return }
        let x = (card.origin.x + dx).rounded()
        let y = (card.origin.y + dy).rounded()
        guard card.origin.x != x || card.origin.y != y else { return }
        var layout = graph["layout"]?.objectValue ?? [:]
        if layout.isEmpty, sizeClass == .compact {
            for (id, point) in WorkflowCanvasGeometry.positions(graph, vertical: true) {
                layout[id] = .object(["x": .number(Double(point.x)), "y": .number(Double(point.y))])
            }
        }
        var position = layout[card.id]?.objectValue ?? [:]
        position["x"] = .number(Double(x))
        position["y"] = .number(Double(y))
        layout[card.id] = .object(position)
        graph["layout"] = .object(layout)
    }
}
private final class WorkflowOverviewTitles {
    struct Lines {
        let whole: GraphicsContext.ResolvedText
        let head: GraphicsContext.ResolvedText
        let tail: GraphicsContext.ResolvedText?
    }

    private struct Key: Hashable {
        let title: String
        let bucket: Int
        let dark: Bool
        let locale: String
    }

    private var cache: [Key: Lines] = [:]

    func resolve(_ title: String, width: CGFloat, zoom: CGFloat, dark: Bool, locale: String, context: GraphicsContext) -> Lines {
        let key = Key(title: title, bucket: max(1, Int((zoom * 48).rounded())), dark: dark, locale: locale)
        if let lines = cache[key] { return lines }
        let font = Font.system(size: 9 * 48 / CGFloat(key.bucket), weight: .medium)
        func resolve(_ text: String) -> GraphicsContext.ResolvedText { context.resolve(Text(text).font(font).foregroundColor(.primary)) }
        let whole = resolve(title)
        let parts = title.components(separatedBy: " · ")
        let long = parts.count > 2 && whole.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)).width > width
        let lines = Lines(whole: whole, head: long ? resolve(parts.prefix(2).joined(separator: " · ")) : whole,
            tail: long ? resolve("… " + (parts.last ?? title)) : nil)
        if cache.count >= 2048 { cache.removeAll(keepingCapacity: true) }
        cache[key] = lines
        return lines
    }
}

private struct WorkflowWireDrawing {
    let wire: WorkflowRenderWire
    let line: Path
    let arrow: Path
    let port: Path

    init(_ wire: WorkflowRenderWire) {
        self.wire = wire
        let route = wire.points
        var line = Path(), arrow = Path(), port = Path()
        if let start = route.first, let tip = route.last, route.count >= 2 {
            line.move(to: start)
            for point in route.dropFirst() { line.addLine(to: point) }
            let before = route[route.count - 2]
            let length = max(1, hypot(tip.x - before.x, tip.y - before.y))
            let dx = (tip.x - before.x) / length, dy = (tip.y - before.y) / length
            arrow.move(to: tip)
            arrow.addLine(to: CGPoint(x: tip.x - 8 * dx + 4 * dy, y: tip.y - 8 * dy - 4 * dx))
            arrow.addLine(to: CGPoint(x: tip.x - 8 * dx - 4 * dy, y: tip.y - 8 * dy + 4 * dx))
            arrow.closeSubpath()
            port = Path(ellipseIn: CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6))
        }
        self.line = line
        self.arrow = arrow
        self.port = port
    }
}

private struct WorkflowFitDrawing {
    let cards: Path
    let rails: [String: Path]
    let wires: Path
    let highlight: Path
}

private final class WorkflowWireDrawingCache {
    private weak var owner: WorkflowCanvasPlan?
    private var stored: [WorkflowWireDrawing] = []
    private var fitSelection: String?
    private var fitted: WorkflowFitDrawing?

    func fit(_ plan: WorkflowCanvasPlan, selected: String) -> WorkflowFitDrawing {
        if let fitted, fitSelection == selected { return fitted }
        var cards = Path(), wires = Path(), highlighted = Path()
        var rails: [String: Path] = [:]
        for (card, frame) in zip(plan.cards, plan.frames) {
            cards.addPath(Path(roundedRect: frame, cornerRadius: 9))
            rails[card.kind, default: Path()].move(to: CGPoint(x: frame.minX + 5, y: frame.minY + 5))
            rails[card.kind, default: Path()].addLine(to: CGPoint(x: frame.minX + 5, y: frame.maxY - 5))
        }
        for item in stored {
            if item.wire.edge.source == selected || item.wire.edge.target == selected { highlighted.addPath(item.line) }
            else { wires.addPath(item.line) }
        }
        let fit = WorkflowFitDrawing(cards: cards, rails: rails, wires: wires, highlight: highlighted)
        fitted = fit
        fitSelection = selected
        return fit
    }

    func paths(for plan: WorkflowCanvasPlan, drag: String?, delta: CGSize) -> [WorkflowWireDrawing] {
        if owner !== plan {
            owner = plan
            stored = plan.wires.map(WorkflowWireDrawing.init)
            fitted = nil
            fitSelection = nil
        }
        guard let drag else { return stored }
        return zip(stored, plan.wires(drag: drag, delta: delta)).map { drawing, moved in
            moved.edge.source == drag || moved.edge.target == drag ? WorkflowWireDrawing(moved) : drawing
        }
    }
}

private struct WorkflowDiagramOutline: View {
    let graph: [String: JSONValue]
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let nodes = graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let indexed = Dictionary(nodes.map { ($0.selfIdentifier, $0["label"]?.stringValue ?? $0.selfIdentifier) },
            uniquingKeysWith: { first, _ in first })
        let routes = Dictionary(grouping: graph["edges"]?.arrayValue?.compactMap(\.objectValue) ?? []) { $0["from"]?.stringValue ?? "" }
        let groups = graph["groups"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let match = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = nodes.filter { node in
            let group = groups.first { $0["nodeIds"]?.arrayValue?.contains(.string(node.selfIdentifier)) == true }
            return match.isEmpty || [node.selfIdentifier, node["label"]?.stringValue, node["kind"]?.stringValue,
                group?["label"]?.stringValue].compactMap { $0 }.joined(separator: " ").localizedCaseInsensitiveContains(match)
        }
        NavigationStack {
            List {
                if rows.isEmpty { Text("No matching steps.").foregroundStyle(.secondary) }
                ForEach(rows, id: \.selfIdentifier) { node in
                    Button { choose(node.selfIdentifier) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(indexed[node.selfIdentifier] ?? node.selfIdentifier).font(.headline)
                            Text(node["kind"]?.stringValue ?? node.selfIdentifier).font(.caption)
                            ForEach(routes[node.selfIdentifier] ?? [], id: \.selfIdentifier) { edge in
                                let dest = edge["to"]?.stringValue ?? ""
                                Text((edge["outcome"]?.stringValue ?? "") + " → " + (indexed[dest] ?? dest))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "Name, step type or group")
            .navigationTitle("Step outline").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct WorkflowDiagramGroups: View {
    @Binding var graph: [String: JSONValue]
    @Environment(\.dismiss) private var dismiss
    @State private var editing: String?
    @State private var label = ""
    @State private var members = Set<String>()
    @State private var confirmingRemoval = false
    private var groups: [[String: JSONValue]] { graph["groups"]?.arrayValue?.compactMap(\.objectValue) ?? [] }
    private var nodes: [[String: JSONValue]] { graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? [] }
    private var occupied: Set<String> {
        Set(groups.filter { $0.selfIdentifier != editing }.flatMap { $0["nodeIds"]?.arrayValue?.compactMap(\.stringValue) ?? [] })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let editing {
                    TextField("Group name", text: $label)
                    Section("Steps") {
                        ForEach(nodes.filter { !occupied.contains($0.selfIdentifier) }, id: \.selfIdentifier) { node in
                            let id = node.selfIdentifier
                            Toggle(node["label"]?.stringValue ?? id, isOn: Binding(
                                get: { members.contains(id) },
                                set: { included in if included { members.insert(id) } else { members.remove(id) } }))
                        }
                    }
                    Button("Save group") {
                        var next = groups.first { $0.selfIdentifier == editing } ?? ["id": .string(editing), "collapsed": .bool(false)]
                        next["label"] = .string(label.trimmingCharacters(in: .whitespacesAndNewlines))
                        next["nodeIds"] = .array(nodes.map(\.selfIdentifier).filter(members.contains).map(JSONValue.string))
                        let contents = groups.contains { $0.selfIdentifier == editing }
                            ? groups.map { $0.selfIdentifier == editing ? next : $0 } : groups + [next]
                        graph["groups"] = .array(contents.map(JSONValue.object))
                        self.editing = nil
                    }.disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || members.isEmpty)
                    if groups.contains(where: { $0.selfIdentifier == editing }) {
                        Button("Remove group", role: .destructive) { confirmingRemoval = true }
                    }
                    Button("Cancel edit") { self.editing = nil }
                } else {
                    Button("Add group") { edit(nil) }
                    ForEach(groups, id: \.selfIdentifier) { group in
                        Button(group["label"]?.stringValue ?? group.selfIdentifier) { edit(group) }
                    }
                }
            }
            .navigationTitle("Workflow groups").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Remove this group? Its steps stay in the workflow.", isPresented: $confirmingRemoval) {
                Button("Remove group", role: .destructive) {
                    graph["groups"] = .array(groups.filter { $0.selfIdentifier != editing }.map(JSONValue.object))
                    editing = nil
                }
            }
        }
    }

    private func edit(_ group: [String: JSONValue]?) {
        label = group?["label"]?.stringValue ?? ""
        members = Set(group?["nodeIds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        editing = group?.selfIdentifier ?? UUID().uuidString
    }
}
