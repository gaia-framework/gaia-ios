import SwiftUI

/// AppKit converts a wrapped Menu label to a single title. Keep the field name
/// outside that menu so the current selection stays visible on macOS.
struct TaskFormMenu<Content: View>: View {
    let title: LocalizedStringKey
    let value: String
    let identifier: String
    var icon: String?
    var warning = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        LabeledContent(title) {
            Menu(content: content) {
                Text(verbatim: value)
            }
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(value)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityIdentifier(identifier)
        }
        #else
        Menu(content: content) {
            TaskFormLabel(title: title, value: value, icon: icon, warning: warning)
        }
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier(identifier)
        #endif
    }
}

/// Keep menu and sheet triggers visually consistent with native form fields.
/// In particular, a Menu inside an iOS Form otherwise tints the entire row.
struct TaskFormLabel: View {
    let title: LocalizedStringKey
    let value: String
    var icon: String?
    var warning = false
    var indicator = "chevron.up.chevron.down"

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                label.fixedSize()
                Spacer(minLength: 0)
                detail.fixedSize()
                disclosure
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    label
                    Spacer(minLength: 4)
                    disclosure
                }
                detail.fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: value))
    }

    private var label: some View {
        Text(title).foregroundStyle(Color.primary)
    }

    private var detail: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let icon { Image(systemName: icon).font(.callout) }
            Text(verbatim: value)
        }
        .foregroundStyle(warning ? Color.orange : Color.primary.opacity(0.72))
    }

    private var disclosure: some View {
        Image(systemName: indicator).font(.caption2.weight(.semibold))
            .foregroundStyle(Color.secondary).accessibilityHidden(true)
    }
}
