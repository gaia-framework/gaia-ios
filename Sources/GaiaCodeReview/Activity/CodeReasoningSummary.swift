import SwiftUI

/// Only the provider's public summary sits inside this disclosure.
/// Progress updates and commands stay outside it in the original timeline.
struct CodeReasoningSummary: View {
    let text: String
    let position: Int?
    let count: Int
    let expanded: Bool
    let toggle: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    private var ordinal: String? {
        guard count > 1, let position else { return nil }
        return "\(position) of \(count)"
    }

    private var summaryLabel: Text {
        if let ordinal { return Text("Reasoning summary \(ordinal)") }
        return Text("Reasoning summary")
    }

    private var title: some View {
        Text("Reasoning summary")
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var heading: some View {
        if let ordinal {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    title
                    Text(ordinal).font(.caption.monospacedDigit())
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 3) {
                    title
                    Text(ordinal).font(.caption.monospacedDigit())
                }
            }
        } else {
            title
        }
    }

    private var header: some View {
        Button(action: toggle) {
            HStack(spacing: 7) {
                Image(systemName: "lightbulb")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                heading
                    .padding(.vertical, 6)
                Spacer(minLength: 2)
                ActivityChevron(expanded: expanded)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: activityHitHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textSelection(.disabled)
        .accessibilityIdentifier("code.run.reasoning")
        .accessibilityLabel(expanded ? "Hide reasoning" : "Show reasoning")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .accessibilityInputLabels([summaryLabel, Text("Reasoning summary")])
        .accessibilityHint("Toggles the model’s summary for this update.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            if expanded {
                Text(verbatim: text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("code.run.reasoning.summary")
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 34)
                    .padding(.trailing, 12)
                    .padding(.bottom, 12)
            }
        }
        .font(.callout)
        .background(Color.accentColor.opacity(expanded ? 0.09 : 0.055))
        .overlay(alignment: .leading) {
            Color.accentColor.opacity(expanded ? 0.85 : 0.5).frame(width: 3).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: 8).stroke(.secondary).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(summaryLabel)
        .accessibilityIdentifier("code.run.reasoning.group")
        #if os(macOS)
        .padding(.vertical, 4)
        #else
        .padding(.top, 6)
        .padding(.bottom, expanded ? 12 : 6)
        #endif
    }
}
