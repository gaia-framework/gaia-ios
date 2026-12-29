import SwiftUI
import Charts

/// Local to one node in one answer. None of this state is synchronized.
@Observable
final class AnswerVisualState {
    var tab = 0
    var open = Set<Int>()
    var descending = false
    var selectedPoint: Int?
    var filter = ""
    var sort: Int?
    var page = 0
    var index = 0
    var revealed = false
    var selected = Set<Int>()

    func sort(by column: Int) {
        if sort != column {
            sort = column
            descending = false
        } else if descending {
            sort = nil
            descending = false
        } else {
            descending = true
        }
        page = 0
    }

    func showCard(_ number: Int) {
        index = number
        revealed = false
    }
}

/// Keep each label and value intact when they fit, otherwise give each its own line.
private struct AnswerPair<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                leading.fixedSize()
                Spacer(minLength: 0)
                trailing.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                leading
                trailing
            }
        }
    }
}

struct AnswerChartData {
    let values: [Double]
    let scaled: [Double]
    let total: Double

    init?(node: InteractiveAnswer.Node) {
        let values = node.items.compactMap { Double($0.value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard !values.isEmpty, values.count == node.items.count,
              values.allSatisfy({ $0.isFinite && (node.kind != .pie || $0 >= 0) }) else { return nil }
        // Sum after scaling so a pair of individually finite amounts cannot overflow the total.
        let scale = max(values.map(abs).max() ?? 0, Double.leastNormalMagnitude)
        let scaled = values.map { $0 / scale }
        self.values = values
        self.scaled = scaled
        total = scaled.reduce(0, +)
    }
}

struct AnswerChart: View {
    let node: InteractiveAnswer.Node
    @Bindable var state: AnswerVisualState = .init()
    private let colors: [Color] = [.teal, .indigo, .orange, .cyan, .pink, .purple, .green, .red, .blue, .brown]

    var body: some View {
        let data = AnswerChartData(node: node)
        AnswerPair {
            Text(verbatim: node.label.isEmpty ? "Chart" : node.label)
                .font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
        } trailing: {
            if data != nil && node.items.count > 1 {
                Toggle(node.kind == .line ? "Rank legend" : "Highest first", isOn: $state.descending)
                    .toggleStyle(.button)
            }
        }
        if node.value.count > 16 { Text(verbatim: node.value).font(.caption).foregroundStyle(.secondary) }
        if let data {
            let order = state.descending
                ? data.values.indices.sorted { data.values[$0] > data.values[$1] }
                : Array(data.values.indices)
            if node.kind == .pie && data.total == 0 {
                Text("All values are zero.").font(.footnote).foregroundStyle(.secondary)
            } else {
                chart(data, order: order)
            }
            ForEach(order, id: \.self) { i in
                legend(data, index: i)
            }
        } else {
            Text("Chart data unavailable.").font(.footnote).foregroundStyle(.secondary)
            ForEach(node.items.indices, id: \.self) { i in
                Text(verbatim: node.items[i].line).font(.subheadline)
            }
        }
    }

    private func chart(_ data: AnswerChartData, order: [Int]) -> some View {
        Chart(node.kind == .line ? Array(data.values.indices) : order, id: \.self) { i in
            let value = data.scaled[i]
            let color = colors[i % colors.count]
            let opacity = state.selectedPoint == nil || state.selectedPoint == i ? 1.0 : 0.35
            if node.kind == .pie {
                SectorMark(angle: .value("Amount", value), innerRadius: .ratio(0.6), angularInset: 1)
                    .cornerRadius(3).foregroundStyle(color).opacity(opacity)
            } else if node.kind == .line {
                LineMark(x: .value("Index", i), y: .value("Amount", value)).foregroundStyle(.teal)
                PointMark(x: .value("Index", i), y: .value("Amount", value))
                    .symbolSize(state.selectedPoint == i ? 110 : 44).foregroundStyle(color).opacity(opacity)
            } else {
                BarMark(x: .value("Amount", value), y: .value("Index", String(i)))
                    .cornerRadius(5).foregroundStyle(color).opacity(opacity)
            }
        }
        .chartXAxis(.hidden).chartYAxis(.hidden)
        .frame(height: node.kind == .bars ? CGFloat(data.values.count) * 19 : 170)
        .accessibilityHidden(true)
    }

    private func legend(_ data: AnswerChartData, index i: Int) -> some View {
        let item = node.items[i]
        let selected = state.selectedPoint == i
        let share = node.kind == .pie && data.total > 0
            ? (data.scaled[i] / data.total).formatted(.percent.precision(.fractionLength(0...1))) : nil
        return Button { state.selectedPoint = selected ? nil : i } label: {
            VStack(alignment: .leading, spacing: 4) {
                AnswerPair {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle.fill")
                            .foregroundStyle(colors[i % colors.count]).accessibilityHidden(true)
                        Text(verbatim: item.label)
                    }
                } trailing: {
                    Text(verbatim: amount(data.values[i])).bold().monospacedDigit()
                    if let share { Text(verbatim: share).font(.caption).foregroundStyle(.secondary) }
                }
                if !item.detail.isEmpty { Text(verbatim: item.detail).font(.caption).foregroundStyle(.secondary) }
            }
            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func amount(_ number: Double) -> String {
        let unit = node.value.count > 16 ? "" : node.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let currency = ["USD", "EUR", "GBP", "JPY", "INR", "CAD", "AUD", "CNY", "KRW", "BRL"].contains(unit.uppercased())
        let scientific = abs(number) >= 1e16 || (number != 0 && abs(number) < (currency ? 0.01 : 1e-6))
        if currency && !scientific {
            return number.formatted(.currency(code: unit.uppercased()).precision(.fractionLength(0...2)))
        }
        let amount = scientific ? number.formatted(.number.notation(.scientific).precision(.significantDigits(1...12)))
            : number.formatted(.number.precision(.significantDigits(1...16)))
        if ["$", "€", "£", "¥", "₹"].contains(unit) { return unit + amount }
        return amount + (unit.isEmpty || unit.hasPrefix("%") || unit.hasPrefix("°") ? "" : " ") + unit
    }
}

struct AnswerTableData {
    let title: String
    let headers: [String]
    let rows: [[String]]

    init(node: InteractiveAnswer.Node) {
        func columns(_ text: String) -> [String] {
            text.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }

        let inLabel = node.value.isEmpty && node.label.contains("|")
        title = inLabel ? "" : node.label
        let custom = columns(inLabel ? node.label : node.value)
        let expanded = node.items.map { [$0.label, $0.value] + columns($0.detail) }
        if (4...8).contains(custom.count), expanded.allSatisfy({ $0.count == custom.count }) {
            headers = custom.enumerated().map { $0.element.isEmpty ? "Column \($0.offset + 1)" : $0.element }
            rows = expanded
        } else {
            let count = custom.count >= 3 || node.items.contains { !$0.detail.isEmpty } ? 3 : 2
            var names = Array(["Item", "Value", "Details"].prefix(count))
            for i in names.indices where custom.indices.contains(i) && !custom[i].isEmpty { names[i] = custom[i] }
            if custom.count > 3 {
                let remainder = custom.dropFirst(2).filter { !$0.isEmpty }.joined(separator: " · ")
                if !remainder.isEmpty { names[2] = remainder }
            }
            headers = names
            rows = node.items.map { Array([$0.label, $0.value, $0.detail].prefix(count)) }
        }
    }

    func visible(query: String, sort: Int?, descending: Bool) -> [[String]] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = rows.filter { term.isEmpty || $0.contains(where: { $0.localizedCaseInsensitiveContains(term) }) }
        guard let sort, headers.indices.contains(sort) else { return matches }
        // Group numbers separately from text so mixed columns have a consistent ordering.
        func number(_ text: String) -> Double? {
            guard let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else { return nil }
            return value
        }
        return matches.sorted { lhs, rhs in
            let a = lhs[sort]
            let b = rhs[sort]
            switch (number(a), number(b)) {
            case let (x?, y?): return descending ? x > y : x < y
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.localizedStandardCompare(b) == (descending ? .orderedDescending : .orderedAscending)
            }
        }
    }

    func accessibilityText(for row: [String]) -> String {
        zip(headers, row).map { header, value in
            header + ", " + (value.isEmpty ? "No value" : value)
        }.joined(separator: ". ")
    }
}

struct AnswerTable: View {
    let node: InteractiveAnswer.Node
    let search: String?
    @Bindable var state: AnswerVisualState = .init()
    @Environment(\.dynamicTypeSize) private var typeSize
    private let pageSize = 6

    var body: some View {
        let data = AnswerTableData(node: node)
        let query = search ?? state.filter
        let rows = data.visible(query: query, sort: state.sort, descending: state.descending)
        let current = max(0, min(state.page, (rows.count - 1) / pageSize))
        let page = Array(rows.dropFirst(current * pageSize).prefix(pageSize))
        if !data.title.isEmpty {
            Text(verbatim: data.title).font(.headline).accessibilityAddTraits(.isHeader)
        }
        if search == nil && node.items.count >= 4 {
            HStack(spacing: 4) {
                TextField("Filter rows", text: $state.filter)
                    .accessibilityLabel("Filter rows").accessibilityIdentifier("answer.table.filter")
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                if !state.filter.isEmpty {
                    Button { state.filter = "" } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Clear filter")
                }
            }
        }
        Group {
            if page.isEmpty {
                Text("No matching rows").foregroundStyle(.secondary)
                if search != nil { Text("Change the filter above to see more rows.").font(.footnote) }
            } else if typeSize.isAccessibilitySize {
                stacked(data, rows: page)
            } else {
                grid(data, rows: page)
            }
        }.onChange(of: query) { _, _ in state.page = 0 }
        if rows.count > pageSize {
            AnswerPair {
                Text("\(current * pageSize + 1)–\(current * pageSize + page.count) of \(rows.count)").font(.caption)
            } trailing: {
                HStack {
                    Button("Previous page", systemImage: "chevron.left") { state.page = current - 1 }
                        .disabled(current == 0)
                    Button("Next page", systemImage: "chevron.right") { state.page = current + 1 }
                        .disabled((current + 1) * pageSize >= rows.count)
                }.labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private func grid(_ data: AnswerTableData, rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    ForEach(data.headers.indices, id: \.self) { col in
                        let sortDescription: LocalizedStringKey = if state.sort != col {
                            "Unsorted"
                        } else if state.descending { "Descending" } else { "Ascending" }
                        Button { state.sort(by: col) } label: {
                            HStack(spacing: 3) {
                                Text(verbatim: data.headers[col]).bold()
                                let sortSymbol: String = if state.sort == col {
                                    if state.descending {
                                        "arrow.down"
                                    } else {
                                        "arrow.up"
                                    }
                                } else {
                                    "chevron.down"
                                }
                                Image(systemName: sortSymbol)
                                    .font(.caption2).accessibilityHidden(true)
                            }.frame(minWidth: 44, maxWidth: 170, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .accessibilityValue(sortDescription)
                        .accessibilityHint("Sort by this column")
                    }
                }
                ForEach(rows.indices, id: \.self) { i in
                    GridRow {
                        ForEach(data.headers.indices, id: \.self) { col in
                            Text(verbatim: rows[i][col].isEmpty ? "—" : rows[i][col])
                                .frame(maxWidth: 170, alignment: .leading)
                                // GridRow applies accessibility modifiers to each cell.
                                // Expose the row once, including all column headers.
                                .accessibilityLabel(Text(verbatim: data.accessibilityText(for: rows[i])))
                                .accessibilityHidden(col != 0)
                        }
                    }
                }
            }.font(.subheadline).padding(.bottom, 6)
        }
    }

    @ViewBuilder private func stacked(_ data: AnswerTableData, rows: [[String]]) -> some View {
        Menu {
            ForEach(data.headers.indices, id: \.self) { col in
                Button(data.headers[col]) { state.sort(by: col) }
            }
        } label: {
            if let col = state.sort, data.headers.indices.contains(col) {
                HStack {
                    Text(verbatim: data.headers[col])
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: state.descending ? "arrow.down" : "arrow.up")
                        .font(.caption).dynamicTypeSize(...DynamicTypeSize.xxLarge).accessibilityHidden(true)
                }
                .accessibilityLabel(Text(verbatim: data.headers[col]))
                .accessibilityValue(state.descending ? "Descending" : "Ascending")
                .accessibilityHint("Sort by a different column or change the order.")
            } else {
                Label("Sort by", systemImage: "arrow.up.arrow.down")
            }
        }
        ForEach(rows.indices, id: \.self) { i in
            if i > 0 { Divider() }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(data.headers.indices, id: \.self) { col in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: data.headers[col]).font(.caption.bold()).foregroundStyle(.secondary)
                        Text(verbatim: rows[i][col].isEmpty ? "—" : rows[i][col]).font(.subheadline)
                    }
                }
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: data.accessibilityText(for: rows[i])))
        }
    }
}

struct AnswerList: View {
    let node: InteractiveAnswer.Node
    let bits: String?
    let change: (String) -> Void
    @Bindable var state: AnswerVisualState = .init()
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !node.label.isEmpty {
            Text(verbatim: node.label).font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
        }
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
            AnswerPair {
                Text("\(count) of \(node.items.count) done").font(.footnote).foregroundStyle(.secondary)
            } trailing: {
                Button { change(String(repeating: "0", count: node.items.count)) } label: {
                    Text("Reset checklist").font(.footnote).frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(count == 0)
            }
            ProgressView(value: Double(count), total: Double(node.items.count)).accessibilityHidden(true)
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
        let i = min(max(0, state.index), node.items.count - 1)
        if node.items.indices.contains(i) {
            let item = node.items[i]
            let answer = [item.value, item.detail].filter { !$0.isEmpty }.joined(separator: " · ")
            Text("Card \(i + 1) of \(node.items.count)").font(.caption).foregroundStyle(.secondary)
            Text(verbatim: item.label).bold()
            if state.revealed { Text(verbatim: answer.isEmpty ? "No answer provided." : answer) }
            let previous = Button("Previous card", systemImage: "chevron.left") { state.showCard(i - 1) }
                .labelStyle(.iconOnly).disabled(i == 0)
            let reveal = Button(state.revealed ? "Hide answer" : "Reveal answer") { state.revealed.toggle() }
            let next = Button("Next card", systemImage: "chevron.right") { state.showCard(i + 1) }
                .labelStyle(.iconOnly).disabled(i + 1 == node.items.count)
            ViewThatFits(in: .horizontal) {
                HStack {
                    previous.fixedSize()
                    Spacer(minLength: 0)
                    reveal.fixedSize()
                    Spacer(minLength: 0)
                    next.fixedSize()
                }
                VStack(alignment: .leading) {
                    reveal
                    HStack { previous; next }
                }
            }.buttonStyle(.bordered).controlSize(.large)
        }
    }

    @ViewBuilder private var comparison: some View {
        if node.items.count > 3 {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading) { comparisonFilters }
            } else {
                ScrollView(.horizontal) { HStack { comparisonFilters } }
            }
        }
        ForEach(node.items.indices, id: \.self) { i in
            if state.selected.isEmpty || state.selected.contains(i) {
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

    @ViewBuilder private var comparisonFilters: some View {
        Button("Show all") { state.selected.removeAll() }.disabled(state.selected.isEmpty)
        ForEach(node.items.indices, id: \.self) { i in
            Toggle(node.items[i].label, isOn: Binding(get: { state.selected.contains(i) }, set: {
                if $0 { state.selected.insert(i) } else { state.selected.remove(i) }
            })).toggleStyle(.button)
        }
    }

    private var steps: some View {
        ForEach(node.items.indices, id: \.self) { i in
            let item = node.items[i]
            VStack(alignment: .leading, spacing: 6) {
                Button { state.index = i == state.index ? -1 : i } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "\(i + 1).circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                        AnswerPair {
                            Text(verbatim: item.label).bold()
                        } trailing: {
                            if node.kind == .timeline && !item.value.isEmpty {
                                Text(verbatim: item.value).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: i == state.index ? "chevron.up" : "chevron.down")
                            .font(.caption).accessibilityHidden(true)
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(i == state.index ? "Expanded" : "Collapsed")
                if state.index == i {
                    if !item.detail.isEmpty { Text(verbatim: item.detail).font(.subheadline) }
                    if node.kind == .diagram {
                        let next = item.value.isEmpty ? i + 1 : node.items.firstIndex { $0.label == item.value } ?? -1
                        if node.items.indices.contains(next) {
                            Button(node.items[next].label, systemImage: "arrow.turn.down.right") { state.index = next }
                        } else if !item.value.isEmpty { Text(verbatim: item.value) }
                    }
                }
            }
        }
    }
}
