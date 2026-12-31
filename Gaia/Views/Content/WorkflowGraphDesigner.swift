import GaiaSDK
import SwiftUI

/// Layout coordinates use the same unscaled canvas units as GAIA's web and desktop editors.
struct WorkflowGraphDesigner: View {
    let documentId: String
    @Binding var graph: [String: JSONValue]
    @Binding var selected: String
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.locale) private var locale
    let editable: Bool
    let inspect: () -> Void

    @State private var zoom: CGFloat = 1
    private struct ZoomAnchor {
        let viewport: WorkflowCanvasViewport
        let location: CGPoint
    }

    @State private var verticalLayout: Bool?
    @State private var pinchStart: ZoomAnchor?
    @State private var zoomAnchor: ZoomAnchor?
    @State private var connection: WorkflowGraphConnection?
    @State private var dragging: String?
    @State private var translation = CGSize.zero
    @State private var outlineOpen = false
    @State private var managingGroups = false
    @State private var focusSerial = 0
    @FocusState private var keyboardStep: String?
    @State private var scrollPosition = ScrollPosition(point: .zero)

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
            // Pick the initial direction once so rotating or resizing does not rearrange a draft.
            let narrow = sizeClass == .compact && viewport.size.width < 520
            let vertical = verticalLayout ?? (narrow || viewport.size.height > viewport.size.width)
            let plan = cache.plan(for: graph, overrides: viewingGroups, compact: vertical)
            let nodes = plan.cards
            let indexed = plan.indexed
            let origin = plan.bounds.origin
            let extent = plan.bounds.size
            let scales = WorkflowCanvasZoom(viewport: canvasSize == .zero ? viewport.size : canvasSize, extent: extent)
            let camera = WorkflowCanvasViewport(size: canvasSize, extent: extent, zoom: zoom, scroll: visibleRegion.origin)
            let visible = CGRect(origin: camera.graphPoint(at: .zero),
                                 size: CGSize(width: camera.size.width / zoom, height: camera.size.height / zoom))
                .insetBy(dx: -30 / zoom, dy: -30 / zoom)
            let overview = nodes.count > 64 ? zoom < 0.7 : zoom < 0.55 && !voiceOverEnabled
            let detailed = overview ? [] : nodes.filter { nodes.count <= 64 || $0.id == dragging || WorkflowCanvasPlan.frame($0, origin: origin).intersects(visible) }
            VStack(alignment: .leading, spacing: 8) {
                canvasToolbar(plan: plan, viewport: viewport.size, scales: scales, camera: camera)
                if let connection {
                    HStack {
                        Text("Choose a destination for “\(connection.outcome)”.").font(.subheadline)
                        Spacer()
                        Button("Cancel") { self.connection = nil }.buttonStyle(.bordered)
                    }
                }
                if let active = indexed[selected], active.label.count > 38 || nodes.count > 64 {
                    Text(active.label).font(.caption.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                }
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        if overview, zoom >= 0.45, editable, let active = indexed[selected], active.groupId == nil {
                            Image(systemName: "circle.grid.3x3.fill").font(.system(size: 10 / zoom))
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
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                        // Scroll after layout so the new content bounds can contain the destination.
                        if let zoomAnchor {
                            scrollPosition.scrollTo(point: zoomAnchor.viewport.offset(keeping: zoomAnchor.location, at: zoom))
                            self.zoomAnchor = nil
                        }
                    }
                    .frame(minWidth: canvasSize.width, minHeight: canvasSize.height)
                }
                .scrollPosition($scrollPosition)
                .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, rect in visibleRegion = rect }
                .background(alignment: .topLeading) { wires(plan, region: visible, overview: overview, offset: camera.origin) }
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard overview else { return }
                    let point = camera.graphPoint(at: tap.location)
                    guard let card = nodes.last(where: { WorkflowCanvasPlan.frame($0, origin: origin).contains(point) }) else { return }
                    let reveal = connection == nil && card.groupId == nil
                    choose(card)
                    if reveal {
                        zoom = 1
                        focusSerial += 1
                    }
                })
                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                    guard newSize.width > 0, newSize.height > 0 else { return }
                    if verticalLayout == nil { verticalLayout = vertical }
                    let shouldFit = canvasSize == .zero ? nodes.count > 8 : zoom == scales.fit
                    canvasSize = newSize
                    if shouldFit { zoom = WorkflowCanvasZoom(viewport: newSize, extent: extent).fit }
                }
                .accessibilityIdentifier("workflow-canvas")
                .onChange(of: focusSerial) { _, _ in focus(indexed[selected], origin: origin) }
                .simultaneousGesture(MagnifyGesture().onChanged { value in
                    let anchor = pinchStart ?? ZoomAnchor(viewport: camera, location: value.startLocation)
                    if pinchStart == nil { pinchStart = anchor }
                    setZoom(anchor.viewport.zoom * value.magnification, around: anchor, scales: scales)
                }.onEnded { _ in
                    if let pinchStart {
                        scrollPosition.scrollTo(point: pinchStart.viewport.offset(keeping: pinchStart.location, at: zoom))
                    }
                    pinchStart = nil
                })
                .onChange(of: selected) { _, id in
                    if dragging == nil { focus(indexed[id], origin: origin) }
                }
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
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

    private func canvasToolbar(plan: WorkflowCanvasPlan, viewport: CGSize, scales: WorkflowCanvasZoom, camera: WorkflowCanvasViewport) -> some View {
        let summary = Text(graphSummary(plan.visual.members.count)).font(.subheadline).foregroundStyle(.secondary)
        let navigation = HStack(spacing: 8) {
            zoomControls(scales, camera: camera)
            cameraCommands(scales, plan: plan)
            if let active = plan.indexed[selected], active.groupId == nil { stepCommands(active) }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                summary.fixedSize()
                Spacer(minLength: 8)
                diagramCommands
                Divider().frame(height: 22)
                navigation.fixedSize()
            }
            HStack(spacing: 8) {
                summary.fixedSize()
                Spacer(minLength: 4)
                diagramIcons
                navigation.fixedSize()
            }
            if dynamicTypeSize.isAccessibilitySize || viewport.height < 280 {
                compactCanvasToolbar(plan, scales: scales, camera: camera)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            summary.fixedSize()
                            Spacer(minLength: 8)
                            diagramCommands
                        }
                        HStack(spacing: 8) {
                            summary
                            Spacer(minLength: 4)
                            diagramIcons
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        navigation.fixedSize()
                        VStack(alignment: .leading, spacing: 6) {
                            zoomControls(scales, camera: camera)
                            HStack(spacing: 8) {
                                cameraCommands(scales, plan: plan)
                                if let active = plan.indexed[selected], active.groupId == nil { stepCommands(active) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func compactCanvasToolbar(_ plan: WorkflowCanvasPlan, scales: WorkflowCanvasZoom, camera: WorkflowCanvasViewport) -> some View {
        HStack(spacing: 8) {
            zoomControls(scales, camera: camera)
            Spacer(minLength: 4)
            Menu {
                Section(graphSummary(plan.visual.members.count)) {
                    diagramCommandItems
                    cameraCommands(scales, plan: plan)
                }
                if let active = plan.indexed[selected], active.groupId == nil {
                    if editable {
                        Menu("Step actions", systemImage: "ellipsis.circle") { stepCommandItems(active) }
                    } else {
                        inspectStepButton
                    }
                }
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("Canvas actions", systemImage: "slider.horizontal.3").labelStyle(.titleAndIcon).fixedSize()
                    Image(systemName: "slider.horizontal.3")
                }
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Canvas actions")
        }
    }

    private func graphSummary(_ hidden: Int) -> String {
        let steps = graph["nodes"]?.arrayValue?.count ?? 0
        let connections = graph["edges"]?.arrayValue?.count ?? 0
        return "\(steps) step" + (steps == 1 ? "" : "s") + (hidden == 0 ? "" : " · \(hidden) hidden")
            + " · \(connections) connection" + (connections == 1 ? "" : "s")
    }

    private var diagramIcons: some View {
        HStack(spacing: 8) { diagramCommandItems }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .fixedSize()
    }

    private var diagramCommands: some View {
        HStack(spacing: 8) { diagramCommandItems }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.bordered)
            .fixedSize()
    }

    @ViewBuilder private var diagramCommandItems: some View {
        Button { outlineOpen = true } label: { Label("Find step", systemImage: "magnifyingglass") }
            .help("Find a step by name or ID")
        if editable || !groups.isEmpty {
            Menu {
                if editable {
                    Section("Arrange steps") {
                        Button("Left to right") { arrange(vertical: false) }
                        Button("Top to bottom") { arrange(vertical: true) }
                    }
                }
                Section("Groups") {
                    if editable { Button("Manage groups") { managingGroups = true } }
                    ForEach(groups, id: \.selfIdentifier) { group in
                        let name = group["label"]?.stringValue ?? group.selfIdentifier
                        let collapsed = isCollapsed(group)
                        Button((collapsed ? "Expand " : "Collapse ") + name) {
                            toggle(group.selfIdentifier, collapsed: !collapsed)
                        }
                    }
                }
            } label: { Label(editable ? "Layout" : "Groups", systemImage: "square.3.layers.3d") }
            .help(editable ? "Arrange steps and manage groups" : "Expand or collapse groups")
        }
    }

    private func setZoom(_ requested: CGFloat, around anchor: ZoomAnchor, scales: WorkflowCanvasZoom) {
        let scale = scales.constrained(requested)
        guard scale != zoom else { return }
        zoomAnchor = anchor
        zoom = scale
    }

    private func zoomBy(_ delta: CGFloat, scales: WorkflowCanvasZoom, camera: WorkflowCanvasViewport) {
        let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
        setZoom(zoom + delta, around: ZoomAnchor(viewport: camera, location: center), scales: scales)
    }

    private func zoomControls(_ scales: WorkflowCanvasZoom, camera: WorkflowCanvasViewport) -> some View {
        HStack(spacing: 0) {
            Button { zoomBy(-0.25, scales: scales, camera: camera) } label: {
                Image(systemName: "minus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(zoom <= scales.range.lowerBound)
            .accessibilityLabel("Zoom out").help("Zoom out")
            Text(Double(zoom).formatted(.percent.precision(.fractionLength(zoom < 0.01 ? 1 : 0))))
                .font(.caption.monospacedDigit()).accessibilityIdentifier("workflow-zoom")
            Button { zoomBy(0.25, scales: scales, camera: camera) } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(zoom >= scales.range.upperBound)
            .accessibilityLabel("Zoom in").help("Zoom in")
        }
        .buttonStyle(.borderless)
        .background(.quaternary, in: Capsule())
        .fixedSize()
    }

    @ViewBuilder private func cameraCommands(_ scales: WorkflowCanvasZoom, plan: WorkflowCanvasPlan) -> some View {
        Button("Fit all") { zoom = scales.fit }
            .buttonStyle(.bordered).help("Show the entire workflow")
        Button("Focus") {
            for group in groups where group["nodeIds"]?.arrayValue?.contains(.string(selected)) == true {
                viewingGroups[group.selfIdentifier] = false
            }
            zoom = max(1, zoom)
            focusSerial += 1
        }
        .buttonStyle(.bordered)
        .disabled(plan.indexed[selected] == nil && plan.visual.members[selected] == nil)
        .help("Center the selected step at reading size")
        .accessibilityHint("Center the selected step at reading size")
    }

    private var inspectStepButton: some View {
        Button("Inspect step", systemImage: "info.circle", action: inspect)
    }

    @ViewBuilder private func stepCommands(_ card: Card) -> some View {
        if editable {
            Menu {
                stepCommandItems(card)
            } label: {
                Image(systemName: "ellipsis").frame(minWidth: 24, minHeight: 24)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Step actions")
            .help("Actions for " + card.label)
        } else {
            inspectStepButton.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func stepCommandItems(_ card: Card) -> some View {
        inspectStepButton
        if editable && !card.outcomes.isEmpty {
            Section("Connect an outcome") {
                ForEach(card.outcomes, id: \.self) { outcome in
                    Button(outcome.capitalized) { beginConnection(from: card.id, outcome: outcome) }
                }
            }
        }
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

    private func center(_ card: Card, origin: CGPoint) -> CGPoint {
        let offset = dragging == card.id ? translation : .zero
        return CGPoint(
            x: card.origin.x - origin.x + offset.width + cardSize.width / 2,
            y: card.origin.y - origin.y + offset.height + cardSize.height / 2)
    }

    private func focus(_ card: Card?, origin: CGPoint) {
        guard let card, canvasSize != .zero else { return }
        let point = center(card, origin: origin)
        scrollPosition.scrollTo(point: CGPoint(
            x: max(0, point.x * zoom - canvasSize.width / 2),
            y: max(0, point.y * zoom - canvasSize.height / 2)))
    }

    private func wires(_ plan: WorkflowCanvasPlan, region: CGRect, overview: Bool, offset: CGPoint) -> some View {
        let paths = drawing.paths(for: plan, drag: dragging, delta: translation)
        let highlight = WorkflowWireHighlight(selected: selected, connection: connection, plan: plan)
        let fit = overview && zoom < 0.16 && dragging == nil ? drawing.fit(plan, highlight: highlight) : nil
        return Canvas { context, _ in
            context.translateBy(x: -offset.x, y: -offset.y)
            context.scaleBy(x: zoom, y: zoom)
            if let fit {
                paintFit(fit, plan: plan, context: context)
                return
            }
            for item in paths where item.wire.bounds.intersects(region) {
                let highlighted = highlight.includes(item.wire.edge)
                let color: Color = highlighted ? .accentColor : Color(uiColor: .secondaryLabel)
                let strokeWidth: CGFloat = if highlighted {
                    2.5
                } else if overview { 0.55 } else { 1.5 }
                context.stroke(item.line, with: .color(color),
                    style: StrokeStyle(lineWidth: max(1, (strokeWidth) / zoom), lineJoin: .round))
                guard zoom >= 0.16 else { continue }
                context.fill(item.arrow, with: .color(color))
                context.fill(item.port, with: .color(color))
            }
            if overview {
                for (card, resting) in zip(plan.cards, plan.frames) {
                    let frame = card.id == dragging ? resting.offsetBy(dx: translation.width, dy: translation.height) : resting
                    guard frame.intersects(region) else { continue }
                    let path = Path(roundedRect: frame, cornerRadius: 9)
                    let ink: Color = if card.kind == "output" {
                        .green
                    } else if card.kind == "condition" { .orange } else { .accentColor }
                    let active = card.id == selected
                    context.fill(path, with: .color(active ? .accentColor.opacity(0.18) : Color(uiColor: .systemBackground)))
                    context.stroke(path, with: .color(active ? .accentColor : Color(uiColor: .secondaryLabel)),
                        lineWidth: (active ? 1.4 : 0.65) / zoom)
                    let accent = CGRect(x: frame.minX + 5, y: frame.minY + 5,
                        width: max(2.5, 0.7 / zoom), height: frame.height - 10)
                    context.fill(Path(roundedRect: accent, cornerRadius: 2), with: .color(ink))
                    if frame.width * zoom >= 32 && frame.height * zoom >= 14 {
                        drawCompactTitle(card.label, in: frame.insetBy(dx: 16, dy: 4), context: context)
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
            let ink: Color = if kind == "output" {
                .green
            } else if kind == "condition" { .orange } else { .accentColor }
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
            let height = min(frame.height, lines.height)
            clipped.draw(lines.whole, in: CGRect(x: frame.minX, y: frame.midY - height / 2,
                                                   width: frame.width, height: height))
        }
    }

    private func cardView(_ card: Card, entry: String?) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                selectionButton(card, entry: entry)
                if editable && card.groupId == nil {
                    Image(systemName: "circle.grid.3x3.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .highPriorityGesture(drag(card))
                        .help("Drag to move " + card.label)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 4)
            if !card.outcomes.isEmpty {
                Divider()
                HStack(spacing: 0) {
                    ForEach(card.outcomes, id: \.self) { outcome in
                        outcomeButton(card, outcome: outcome)
                            .overlay(alignment: .leading) {
                                if outcome != card.outcomes.first {
                                    Rectangle().fill(.separator).frame(width: 1).padding(.vertical, 10).allowsHitTesting(false)
                                }
                            }
                    }
                }
                .background(Color.accentColor.opacity(selected == card.id ? 0.10 : 0.05))
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10).stroke(
                selected == card.id ? Color.accentColor : Color.secondary.opacity(0.45),
                lineWidth: selected == card.id ? 2.5 : 1)
        )
        .contextMenu {
            if let group = card.groupId {
                Button("Expand group") { toggle(group, collapsed: false) }
            } else {
                stepActions(card)
            }
        }
    }

    private func selectionButton(_ card: Card, entry: String?) -> some View {
        let movable = editable && card.groupId == nil
        let subtitle: String
        if card.groupId != nil {
            subtitle = "\(card.memberCount) " + (card.memberCount == 1 ? "step" : "steps")
        } else {
            subtitle = entry == card.id ? "Entry · \(card.kind)" : card.kind
        }

        let interactionHint: LocalizedStringKey = if card.groupId != nil {
            "Expand this group"
        } else if connection == nil { "Select this step" } else { "Connect to this step" }
        return Button {
            choose(card)
            if movable { keyboardStep = card.id }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.label).font(.subheadline.weight(.semibold)).lineLimit(2)
                Label(subtitle, systemImage: symbol(for: card.kind)).font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(movable)
        .focused($keyboardStep, equals: card.id)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            moveWithKey(press.key, card: card)
        }
        .accessibilityLabel(card.label)
        .accessibilityIdentifier("workflow-node-" + card.id)
        .accessibilityValue(selected == card.id ? "Selected, \(card.kind)" : card.kind)
        .accessibilityHint(interactionHint)
    }

    private func moveWithKey(_ key: KeyEquivalent, card: Card) -> KeyPress.Result {
        guard editable && card.groupId == nil else { return .ignored }
        selected = card.id
        switch key {
        case .leftArrow: move(card, dx: -16, dy: 0)
        case .rightArrow: move(card, dx: 16, dy: 0)
        case .upArrow: move(card, dx: 0, dy: -16)
        case .downArrow: move(card, dx: 0, dy: 16)
        default: return .ignored
        }
        return .handled
    }

    @ViewBuilder private func outcomeButton(_ card: Card, outcome: String) -> some View {
        let pending = connection?.from == card.id && connection?.outcome == outcome
        let label = Text(outcome.capitalized)
            .font(.caption.weight(pending ? .bold : .medium))
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        if editable {
            Button {
                selected = card.id
                beginConnection(from: card.id, outcome: outcome)
            } label: {
                label
            }
            .buttonStyle(.borderless)
            .background(pending ? Color.accentColor.opacity(0.16) : Color.clear)
            .accessibilityAddTraits(pending ? .isSelected : [])
            .accessibilityLabel("Connect " + outcome + " from " + card.label)
            .accessibilityHint("Choose the destination step for this outcome")
        } else {
            label.foregroundStyle(.secondary)
                .accessibilityLabel(outcome.capitalized)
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
        if layout.isEmpty, verticalLayout == true {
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
        let height: CGFloat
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
        let font = Font.system(size: (key.bucket >= 17 ? 11 : 9) * 48 / CGFloat(key.bucket), weight: .medium)
        func resolve(_ text: String) -> GraphicsContext.ResolvedText { context.resolve(Text(text).font(font).foregroundColor(.primary)) }
        let whole = resolve(title)
        let parts = title.components(separatedBy: " · ")
        let long = parts.count > 2 && whole.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)).width > width
        let height = whole.measure(in: CGSize(width: width, height: .infinity)).height
        let lines = Lines(whole: whole, height: height, head: long ? resolve(parts.prefix(2).joined(separator: " · ")) : whole,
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
        var line = Path()
        var arrow = Path()
        var port = Path()
        if let start = route.first, let tip = route.last, route.count >= 2 {
            line.move(to: start)
            // Round only right-angle bends. Keep short stubs, port centers and arrow tips exact.
            for index in 1..<(route.count - 1) {
                let a = route[index - 1]
                let b = route[index]
                let c = route[index + 1]
                let incoming = CGVector(dx: b.x - a.x, dy: b.y - a.y)
                let outgoing = CGVector(dx: c.x - b.x, dy: c.y - b.y)
                let before = abs(incoming.dx) + abs(incoming.dy)
                let after = abs(outgoing.dx) + abs(outgoing.dy)
                let radius = min(6, before / 2, after / 2)
                guard radius > 0, incoming.dx * outgoing.dx + incoming.dy * outgoing.dy == 0 else {
                    line.addLine(to: b)
                    continue
                }
                line.addLine(to: CGPoint(x: b.x - incoming.dx * radius / before, y: b.y - incoming.dy * radius / before))
                line.addQuadCurve(to: CGPoint(x: b.x + outgoing.dx * radius / after, y: b.y + outgoing.dy * radius / after),
                                  control: b)
            }
            line.addLine(to: tip)
            let before = route[route.count - 2]
            let length = max(1, hypot(tip.x - before.x, tip.y - before.y))
            let dx = (tip.x - before.x) / length
            let dy = (tip.y - before.y) / length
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
    private var fitSelection: WorkflowWireHighlight?
    private var fitted: WorkflowFitDrawing?

    func fit(_ plan: WorkflowCanvasPlan, highlight: WorkflowWireHighlight) -> WorkflowFitDrawing {
        if let fitted, fitSelection == highlight { return fitted }
        var cards = Path()
        var wires = Path()
        var highlighted = Path()
        var rails: [String: Path] = [:]
        for (card, frame) in zip(plan.cards, plan.frames) {
            cards.addPath(Path(roundedRect: frame, cornerRadius: 9))
            rails[card.kind, default: Path()].move(to: CGPoint(x: frame.minX + 5, y: frame.minY + 5))
            rails[card.kind, default: Path()].addLine(to: CGPoint(x: frame.minX + 5, y: frame.maxY - 5))
        }
        for item in stored {
            if highlight.includes(item.wire.edge) { highlighted.addPath(item.line) }
            else { wires.addPath(item.line) }
        }
        let fit = WorkflowFitDrawing(cards: cards, rails: rails, wires: wires, highlight: highlighted)
        fitted = fit
        fitSelection = highlight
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
        var paths = stored
        plan.movedWires(drag: drag, delta: delta) { index, wire in
            paths[index] = WorkflowWireDrawing(wire)
        }
        return paths
    }
}

private struct WorkflowDiagramOutline: View {
    let graph: [String: JSONValue]
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let nodes = graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? []
        let indexed = Dictionary(nodes.map { ($0.selfIdentifier, $0.workflowLabel ?? $0.selfIdentifier) },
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
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, step type or group")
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
    @State private var memberQuery = ""
    private var groups: [[String: JSONValue]] { graph["groups"]?.arrayValue?.compactMap(\.objectValue) ?? [] }
    private var nodes: [[String: JSONValue]] { graph["nodes"]?.arrayValue?.compactMap(\.objectValue) ?? [] }
    private var matchingSteps: [[String: JSONValue]] {
        let occupied = Set(groups.filter { $0.selfIdentifier != editing }.flatMap { $0["nodeIds"]?.arrayValue?.compactMap(\.stringValue) ?? [] })
        let term = memberQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return nodes.filter { node in
            let id = node.selfIdentifier
            return !occupied.contains(id) && (term.isEmpty || id.localizedCaseInsensitiveContains(term)
                || node["label"]?.stringValue?.localizedCaseInsensitiveContains(term) == true)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let editing {
                    TextField("Group name", text: $label)
                    Button("Save group") {
                        var next = groups.first { $0.selfIdentifier == editing } ?? ["id": .string(editing), "collapsed": .bool(false)]
                        next["label"] = .string(label.trimmingCharacters(in: .whitespacesAndNewlines))
                        next["nodeIds"] = .array(nodes.map(\.selfIdentifier).filter(members.contains).map(JSONValue.string))
                        let contents = groups.contains { $0.selfIdentifier == editing }
                            ? groups.map { $0.selfIdentifier == editing ? next : $0 } : groups + [next]
                        graph["groups"] = .array(contents.map(JSONValue.object))
                        self.editing = nil
                    }.disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || label.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 160 || members.isEmpty)
                    if groups.contains(where: { $0.selfIdentifier == editing }) {
                        Button("Remove group", role: .destructive) { confirmingRemoval = true }
                    }
                    Button("Cancel edit") { self.editing = nil }
                    Section("Steps · \(members.count) selected") {
                        HStack {
                            TextField("Find steps by name or ID", text: $memberQuery)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            if !memberQuery.isEmpty {
                                Button {
                                    memberQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                        .frame(minWidth: 44, maxHeight: .infinity)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Clear step search")
                            }
                        }
                        let matches = matchingSteps
                        if matches.isEmpty { Text("No matching steps.").foregroundStyle(.secondary) }
                        ForEach(matches, id: \.selfIdentifier) { node in
                            let id = node.selfIdentifier
                            let selected = members.contains(id)
                            Button {
                                if selected { members.remove(id) } else { members.insert(id) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(node.workflowLabel ?? id)
                                        if let name = node.workflowLabel, name != id {
                                            Text(id).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("workflow-group-member-" + id)
                        }
                    }
                } else {
                    Button("Add group") { edit(nil) }.disabled(groups.count >= 64)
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
        memberQuery = ""
        label = group?["label"]?.stringValue ?? ""
        members = Set(group?["nodeIds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        editing = group?.selfIdentifier ?? UUID().uuidString
    }
}
