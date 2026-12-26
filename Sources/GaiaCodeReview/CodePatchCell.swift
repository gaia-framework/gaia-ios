import GaiaSDK
import SwiftUI

/// The same line rendering for read-only operation patches and actionable workspace reviews.
struct CodePatchCell<Actions: View>: View {
    let cell: CodePatch.Cell
    let gutters: CodePatch.Gutters
    var wraps = true
    var split = false
    @ViewBuilder let actions: () -> Actions
    @ScaledMetric(relativeTo: .caption) private var gutterWidth: CGFloat = 30
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let line = cell.line
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 5))
        return layout {
            if line.kind != .header {
                if typeSize.isAccessibilitySize {
                    lineLabel(line).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else {
                    if gutters != .new { gutter(line.before, old: true) }
                    if gutters != .old { gutter(line.after, old: false) }
                    Text(mark(line.kind)).foregroundStyle(.secondary)
                }
            }
            sourceText(cell)
                .fixedSize(horizontal: !wraps, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            actions()
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 5).padding(.vertical, 4)
        .background(split && line.kind != .header ? .clear : line.kind.background(contrast))
    }

    private func sourceText(_ cell: CodePatch.Cell) -> Text {
        let text = cell.line.text
        guard let range = cell.highlight else { return Text(verbatim: text.isEmpty ? " " : text) }
        var emphasized = AttributedString(text[range])
        let tint = cell.line.kind == .addition ? Color.green : Color.red
        emphasized.backgroundColor = tint.opacity(contrast == .increased ? 0.4 : 0.26)
        return Text(AttributedString(text[..<range.lowerBound]) + emphasized + AttributedString(text[range.upperBound...]))
    }

    private func lineLabel(_ line: CodePatch.Line) -> Text {
        switch (line.before, line.after) {
        case (let old?, let new?): Text("Old \(old) · New \(new)")
        case (let old?, nil): Text("− Removed line \(old)")
        case (nil, let new?): Text("+ Added line \(new)")
        case (nil, nil): Text("")
        }
    }

    private func gutter(_ number: Int?, old: Bool) -> some View {
        Text(number.map(String.init) ?? "")
            .frame(minWidth: gutterWidth, alignment: .trailing)
            .foregroundStyle(.secondary)
            .accessibilityLabel(old ? "Old line \(number ?? 0)" : "New line \(number ?? 0)")
            .accessibilityHidden(number == nil)
    }

    private func mark(_ kind: CodePatch.Line.Kind) -> String {
        switch kind {
        case .addition: "+"
        case .deletion: "−"
        default: " "
        }
    }

}

extension CodePatch.Line.Kind {
    func background(_ contrast: ColorSchemeContrast) -> Color {
        switch self {
        case .header: .accentColor.opacity(0.1)
        case .deletion: .red.opacity(contrast == .increased ? 0.22 : 0.13)
        case .addition: .green.opacity(contrast == .increased ? 0.22 : 0.13)
        case .context: .secondary.opacity(0.04)
        }
    }
}
