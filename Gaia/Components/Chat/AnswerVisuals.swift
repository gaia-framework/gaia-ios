import SwiftUI
import Charts

struct AnswerChart: View {
    let node: InteractiveAnswer.Node
    @State private var descending = false
    @State private var selected: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    private let colors: [Color] = [.teal, .indigo, .orange, .cyan, .pink, .purple, .green, .red, .blue, .brown]

    var body: some View {
        let values = node.items.compactMap { Double($0.value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let total = values.reduce(0, +)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout())
        layout {
            Text(verbatim: node.label).font(.subheadline.bold())
            if !typeSize.isAccessibilitySize { Spacer() }
            Toggle(node.kind == .line ? "Rank legend" : "Highest first", isOn: $descending)
                .toggleStyle(.button)
        }
        if node.value.count > 16 { Text(verbatim: node.value).font(.caption).foregroundStyle(.secondary) }
        if values.count != node.items.count || !total.isFinite ||
            values.contains(where: { !$0.isFinite || (node.kind == .pie && $0 < 0) }) {
            Text("Chart data unavailable.").foregroundStyle(.secondary)
        } else {
            let order = descending ? values.indices.sorted { values[$0] > values[$1] } : Array(values.indices)
            let scale = max(values.map(abs).max() ?? 0, Double.leastNormalMagnitude)
            if node.kind != .pie || total > 0 {
                Chart(node.kind == .line ? Array(values.indices) : order, id: \.self) { i in
                    let value = values[i] / scale
                    let color = colors[i % colors.count]
                    if node.kind == .pie {
                        SectorMark(angle: .value("Amount", value), innerRadius: .ratio(0.6), angularInset: 1)
                            .cornerRadius(3).foregroundStyle(color).opacity(opacity(i))
                    } else if node.kind == .line {
                        LineMark(x: .value("Index", i), y: .value("Amount", value)).foregroundStyle(.teal)
                        PointMark(x: .value("Index", i), y: .value("Amount", value))
                            .symbolSize(selected == i ? 110 : 44).foregroundStyle(color).opacity(opacity(i))
                    } else {
                        BarMark(x: .value("Amount", value), y: .value("Index", String(i)))
                            .cornerRadius(5).foregroundStyle(color).opacity(opacity(i))
                    }
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
                .frame(height: node.kind == .bars ? CGFloat(values.count) * 19 : 170)
                .accessibilityHidden(true)
            }
            ForEach(order, id: \.self) { i in
                let item = node.items[i]
                Button { selected = selected == i ? nil : i } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        layout {
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: selected == i ? "checkmark.circle.fill" : "circle.fill")
                                    .foregroundStyle(colors[i % colors.count]).accessibilityHidden(true)
                                Text(verbatim: item.label)
                            }
                            if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: amount(values[i])).bold().monospacedDigit()
                                if node.kind == .pie && total > 0 {
                                    Text((values[i] / total).formatted(.percent.precision(.fractionLength(0...1))))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if !item.detail.isEmpty { Text(verbatim: item.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selected == i ? .isSelected : [])
            }
        }
    }

    private func opacity(_ index: Int) -> Double { selected == nil || selected == index ? 1 : 0.35 }

    private func amount(_ number: Double) -> String {
        let unit = node.value.count > 16 ? "" : node.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["USD","EUR","GBP","JPY","INR","CAD","AUD","CNY","KRW","BRL"].contains(unit.uppercased()) {
            return number.formatted(.currency(code: unit.uppercased()).precision(.fractionLength(0...2)))
        }
        let amount = number.formatted(.number.precision(.significantDigits(1...12)))
        if ["$", "€", "£", "¥", "₹"].contains(unit) { return unit + amount }
        return amount + (unit.isEmpty || unit.hasPrefix("%") || unit.hasPrefix("°") ? "" : " ") + unit
    }
}

struct AnswerTable: View {
    let node: InteractiveAnswer.Node
    let search: String?
    @State private var filter = ""
    @State private var sort: Int?
    @State private var descending = false
    @State private var page = 0

    private var table: (title: String, headers: [String], rows: [[String]]) {
        let inLabel = node.value.isEmpty && node.label.contains("|")
        let title = inLabel ? "" : node.label
        let custom = columns(inLabel ? node.label : node.value)
        let expanded = node.items.map { [$0.label, $0.value] + columns($0.detail) }
        if (4...8).contains(custom.count), expanded.allSatisfy({ $0.count == custom.count }) {
            return (title, custom, expanded)
        }
        let count = custom.count >= 3 || node.items.contains { !$0.detail.isEmpty } ? 3 : 2
        var headers = Array(["Item", "Value", "Details"].prefix(count))
        for i in headers.indices where custom.indices.contains(i) && !custom[i].isEmpty { headers[i] = custom[i] }
        if custom.count > 3 { headers[2] = custom.dropFirst(2).joined(separator: " · ") }
        return (title, headers, node.items.map { Array([$0.label, $0.value, $0.detail].prefix(count)) })
    }

    private func columns(_ text: String) -> [String] {
        text.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func visible(_ all: [[String]]) -> [[String]] {
        let query = (search ?? filter).trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = all.filter { query.isEmpty || $0.contains(where: { $0.localizedCaseInsensitiveContains(query) }) }
        guard let sort, rows.first?.indices.contains(sort) == true else { return rows }
        return rows.sorted { lhs, rhs in
            let a = lhs[sort], b = rhs[sort]
            if let x = Double(a), let y = Double(b), x.isFinite, y.isFinite { return descending ? x > y : x < y }
            return a.localizedStandardCompare(b) == (descending ? .orderedDescending : .orderedAscending)
        }
    }

    var body: some View {
        let data = table
        let rows = visible(data.rows)
        let current = min(page, max(0, (rows.count - 1) / 6))
        if !data.title.isEmpty { Text(verbatim: data.title).font(.headline) }
        if search == nil && node.items.count >= 4 {
            TextField("Filter rows", text: $filter).textFieldStyle(.roundedBorder).autocorrectionDisabled()
        }
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    ForEach(data.headers.indices, id: \.self) { col in
                        Button {
                            if sort != col { sort = col; descending = false }
                            else if descending { sort = nil; descending = false }
                            else { descending = true }
                            page = 0
                        } label: {
                            HStack(spacing: 3) {
                                Text(verbatim: data.headers[col]).bold()
                                Image(systemName: sort == col ? (descending ? "arrow.down" : "arrow.up") : "chevron.down")
                                    .font(.caption2).accessibilityHidden(true)
                            }.frame(minWidth: 44, maxWidth: 170, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .accessibilityValue(sort != col ? "Unsorted" : (descending ? "Descending" : "Ascending"))
                        .accessibilityHint("Sort by this column")
                    }
                }
                ForEach(Array(rows.indices.dropFirst(current * 6).prefix(6)), id: \.self) { row in
                    GridRow {
                        ForEach(data.headers.indices, id: \.self) { col in
                            Text(verbatim: rows[row][col]).frame(maxWidth: 170, alignment: .leading)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }.font(.subheadline).padding(.bottom, 6)
        }
        .onChange(of: search ?? filter) { _, _ in page = 0 }
        if rows.isEmpty { Text("No matching rows").foregroundStyle(.secondary) }
        if rows.count > 6 {
            HStack {
                Text("\(current * 6 + 1)–\(min(rows.count, current * 6 + 6)) of \(rows.count)").font(.caption)
                Spacer()
                Button("Previous page", systemImage: "chevron.left") { page = current - 1 }.disabled(current == 0)
                Button("Next page", systemImage: "chevron.right") { page = current + 1 }.disabled((current + 1) * 6 >= rows.count)
            }.labelStyle(.iconOnly).buttonStyle(.bordered)
        }
    }
}

struct AnswerList: View {
    let node: InteractiveAnswer.Node
    let bits: String?
    let change: (String) -> Void
    @State private var index = 0
    @State private var revealed = false
    @State private var selected = Set<Int>()

    var body: some View {
        Text(verbatim: node.label).font(.subheadline.bold())
        switch node.kind {
        case .checklist: checklist
        case .quiz: quiz
        case .comparison: comparison
        default: steps
        }
    }

    private var checklist: some View {
        let checks = Array(bits ?? String(repeating: "0", count: node.items.count))
        let count = checks.filter { $0 == "1" }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(count) of \(node.items.count) done").font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("Reset checklist") { change(String(repeating: "0", count: node.items.count)) }
                    .font(.footnote).disabled(count == 0)
            }
            ProgressView(value: Double(count), total: Double(node.items.count))
            ForEach(node.items.indices, id: \.self) { i in
                let item = node.items[i]
                let checked = checks.indices.contains(i) && checks[i] == "1"
                Button {
                    guard checks.indices.contains(i) else { return }
                    var next = checks
                    next[i] = checked ? "0" : "1"
                    change(String(next))
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(.tint).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.label).strikethrough(checked)
                            if !item.detail.isEmpty { Text(verbatim: item.detail).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(checked ? "Checked" : "Unchecked")
            }
        }
    }

    @ViewBuilder private var quiz: some View {
        let i = min(index, node.items.count - 1)
        let item = node.items[i]
        Text("Card \(i + 1) of \(node.items.count)").font(.caption).foregroundStyle(.secondary)
        Text(verbatim: item.label).bold()
        if revealed { Text(verbatim: [item.value, item.detail].filter { !$0.isEmpty }.joined(separator: " · ")) }
        HStack {
            Button("Previous card", systemImage: "chevron.left") { index = i - 1; revealed = false }
                .labelStyle(.iconOnly).disabled(i == 0)
            Spacer()
            Button(revealed ? "Hide answer" : "Reveal answer") { revealed.toggle() }
            Spacer()
            Button("Next card", systemImage: "chevron.right") { index = i + 1; revealed = false }
                .labelStyle(.iconOnly).disabled(i + 1 == node.items.count)
        }.buttonStyle(.bordered)
    }

    @ViewBuilder private var comparison: some View {
        if node.items.count > 3 {
            ScrollView(.horizontal) {
                HStack {
                    Button("Show all") { selected.removeAll() }.disabled(selected.isEmpty)
                    ForEach(node.items.indices, id: \.self) { i in
                        Toggle(node.items[i].label, isOn: Binding(get: { selected.contains(i) }, set: {
                            if $0 { selected.insert(i) } else { selected.remove(i) }
                        })).toggleStyle(.button)
                    }
                }
            }
        }
        ForEach(node.items.indices, id: \.self) { i in
            if selected.isEmpty || selected.contains(i) {
                let item = node.items[i]
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.label).bold()
                    Text(verbatim: item.value).foregroundStyle(.tint)
                    Text(verbatim: item.detail).font(.footnote).foregroundStyle(.secondary)
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var steps: some View {
        ForEach(node.items.indices, id: \.self) { i in
            let item = node.items[i]
            VStack(alignment: .leading, spacing: 6) {
                Button { index = i == index ? -1 : i } label: {
                    HStack {
                        Image(systemName: "\(i + 1).circle.fill").foregroundStyle(.tint)
                        Text(verbatim: item.label).bold()
                        Spacer()
                        if node.kind == .timeline { Text(verbatim: item.value).font(.caption).foregroundStyle(.secondary) }
                        Image(systemName: i == index ? "chevron.up" : "chevron.down").font(.caption).accessibilityHidden(true)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(i == index ? "Expanded" : "Collapsed")
                if index == i {
                    if !item.detail.isEmpty { Text(verbatim: item.detail).font(.subheadline) }
                    if node.kind == .diagram {
                        let next = item.value.isEmpty ? i + 1 : node.items.firstIndex { $0.label == item.value } ?? -1
                        if node.items.indices.contains(next) {
                            Button(node.items[next].label, systemImage: "arrow.turn.down.right") { index = next }
                        } else if !item.value.isEmpty { Text(verbatim: item.value) }
                    }
                }
            }
        }
    }
}
