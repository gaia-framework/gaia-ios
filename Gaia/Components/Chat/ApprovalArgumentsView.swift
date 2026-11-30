import GaiaSDK
import SwiftUI
import UIKit

struct ApprovalArgumentsView: View {
    let displayArguments: RunApprovalDisplayArguments
    let labels: [String: String]
    let preferredKeyOrder: [String]
    let title: String
    let copyAccessibilityLabel: String
    let maxVisibleRows: Int?
    let showFullValues: Bool

    @State private var copyState: CopyState = .idle
    @State private var showingOverflow = false
    @State private var showingJSONDetails = false

    private enum CopyState {
        case idle
        case copied
    }

    init(
        displayArguments: RunApprovalDisplayArguments,
        title: String = "Arguments",
        copyAccessibilityLabel: String = "Copy arguments as JSON",
        maxVisibleRows: Int? = nil,
        showFullValues: Bool = false,
        preferredKeyOrder: [String] = [],
        labels: [String: String] = [:]
    ) {
        self.displayArguments = displayArguments
        self.labels = labels
        self.preferredKeyOrder = preferredKeyOrder
        self.title = title
        self.copyAccessibilityLabel = copyAccessibilityLabel
        self.maxVisibleRows = maxVisibleRows
        self.showFullValues = showFullValues
    }

    private var formattedArguments: String {
        displayArguments.value.prettyPrintedDescription ?? displayArguments.value.inlineDescription
    }

    private var redactionCount: Int {
        displayArguments.redactions.count
    }

    private var collapsedCount: Int {
        displayArguments.collapsed.count
    }

    private var visibleRows: [ArgumentRow] {
        resolvedRows.visible
    }

    private var hiddenRows: [ArgumentRow] {
        resolvedRows.hidden
    }

    private var resolvedRows: (visible: [ArgumentRow], hidden: [ArgumentRow]) {
        let rows = argumentRows

        guard let maxVisibleRows, rows.count > maxVisibleRows else {
            return (rows, [])
        }

        var visibleKeys = Set(rows.prefix(maxVisibleRows).map(\.key))

        for row in rows where row.isPriority {
            visibleKeys.insert(row.key)
        }

        return (
            rows.filter { visibleKeys.contains($0.key) },
            rows.filter { !visibleKeys.contains($0.key) }
        )
    }

    private var argumentRows: [ArgumentRow] {
        if let objectValue = displayArguments.value.objectValue {
            let keys = preferredKeyOrder + objectValue.keys.filter { !preferredKeyOrder.contains($0) }.sorted()
            return keys.compactMap { key in
                guard let value = objectValue[key] else { return nil }
                let path = "$.\(key)"
                return ArgumentRow(
                    key: key,
                    label: collapsedField(for: path)?.label ?? labels[key] ?? key,
                    value: value,
                    isRedacted: isRedacted(path: path),
                    isCollapsed: collapsedField(for: path) != nil
                )
            }
        }

        return [
            ArgumentRow(
                key: "value",
                label: "value",
                value: displayArguments.value,
                isRedacted: false,
                isCollapsed: false
            )
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    HStack(spacing: 6) {
                        if redactionCount > 0 {
                            metadataBadge("\(redactionCount) redacted")
                        }

                        if collapsedCount > 0 {
                            metadataBadge("\(collapsedCount) collapsed")
                        }
                    }
                }

                Spacer(minLength: 12)

                Button {
                    UIPasteboard.general.string = formattedArguments
                    withAnimation(.easeInOut(duration: 0.2)) {
                        copyState = .copied
                    }

                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        await MainActor.run {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                copyState = .idle
                            }
                        }
                    }
                } label: {
                    Label(copyState == .copied ? "Copied" : "Copy", systemImage: copyState == .copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .accessibilityLabel(copyState == .copied ? "Copied" : copyAccessibilityLabel)
                .buttonStyle(.plain)
                .foregroundStyle(copyState == .copied ? Color.green : Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            copyState == .copied
                                ? Color.green.opacity(0.14)
                                : Color.accentColor.opacity(0.14)
                        )
                )
            }

            VStack(spacing: 0) {
                ForEach(visibleRows) { row in
                    ArgumentRowView(row: row, showFullValues: showFullValues)

                    if row.id != visibleRows.last?.id {
                        Divider()
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.92))
            )

            if !hiddenRows.isEmpty {
                DisclosureGroup(isExpanded: $showingOverflow) {
                    VStack(spacing: 0) {
                        ForEach(hiddenRows) { row in
                            ArgumentRowView(row: row, showFullValues: showFullValues)

                            if row.id != hiddenRows.last?.id {
                                Divider()
                            }
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.92))
                    )
                    .padding(.top, 10)
                } label: {
                    Text("Show \(hiddenRows.count) more")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup(isExpanded: $showingJSONDetails) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(formattedArguments)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.92))
                )
                .padding(.top, 10)
            } label: {
                Text("JSON details")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
    }

    private func metadataBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .secondarySystemFill))
            )
    }

    private func isRedacted(path: String) -> Bool {
        displayArguments.redactions.contains { $0.path == path }
    }

    private func collapsedField(for path: String) -> RunApprovalCollapsedArgumentField? {
        displayArguments.collapsed.first { $0.path == path }
    }
}

private struct ArgumentRowView: View {
    let row: ArgumentRow
    let showFullValues: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isShowingCollapsedValue = false

    var body: some View {
        ApprovalAdaptiveRow(forceVertical: dynamicTypeSize.isAccessibilitySize, firstColumnWidth: 92, spacing: 12) {
            Text(row.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                if row.isCollapsed {
                    DisclosureGroup(isExpanded: $isShowingCollapsedValue) {
                        Text(row.value.inlineDescription)
                            .font(.subheadline)
                            .foregroundStyle(row.isRedacted ? .orange : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 8)
                    } label: {
                        Text("Show value")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                } else {
                    Text(showFullValues ? row.value.inlineDescription : row.value.summaryDescription)
                        .font(.subheadline)
                        .foregroundStyle(row.isRedacted ? .orange : .primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if row.isRedacted {
                    Text("Sensitive fields were redacted before this approval reached the app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct ArgumentRow: Identifiable {
    let key: String
    let label: String
    let value: JSONValue
    let isRedacted: Bool
    let isCollapsed: Bool

    var id: String { key }

    var isPriority: Bool {
        isRedacted || isCollapsed
    }
}

extension JSONValue {
    var inlineDescription: String {
        switch self {
        case .null:
            return "null"
        case .string(let value):
            return value
        case .number(let value):
            if let integer = Int(exactly: value) {
                return String(integer)
            }

            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .array(let value):
            return JSONValue.array(value).prettyPrintedDescription ?? "[]"
        case .object(let value):
            return JSONValue.object(value).prettyPrintedDescription ?? "{}"
        }
    }

    var summaryDescription: String {
        switch self {
        case .null:
            return "null"
        case .string(let value):
            return value
        case .number, .bool:
            return inlineDescription
        case .array(let value):
            return "\(value.count) item\(value.count == 1 ? "" : "s")"
        case .object(let value):
            return "\(value.count) field\(value.count == 1 ? "" : "s")"
        }
    }

    var prettyPrintedDescription: String? {
        guard let data = try? JSONEncoder().encode(self),
              let object = try? JSONSerialization.jsonObject(with: data),
              let previewData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }

        let preview = String(decoding: previewData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? nil : preview
    }
}