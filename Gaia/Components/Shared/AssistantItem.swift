import GaiaSDK
import SwiftUI

struct AssistantItem: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let assistant: Assistant
    let isEditing: Bool
    let isSelected: Bool
    let toggleSelection: () -> Void
    let isActive: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if isEditing {
                Button(action: toggleSelection) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundColor(isSelected ? .blue : .gray)
                        .padding(.trailing, 8)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(assistant.name)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if isActive {
                        Text("Selected")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.gaiaAccentBlue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.gaiaAccentBlue.opacity(0.14))
                            )
                    }
                }

                if !assistant.description.isEmpty {
                    Text(assistant.description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if !assistant.instructions.isEmpty {
                    Text(assistant.instructions)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))) {
                    assistantMetaChip(label: assistant.model)
                    if let toolCount = assistant.tools?.count, toolCount > 0 {
                        assistantMetaChip(label: "\(toolCount) \(toolCount == 1 ? "tool" : "tools")")
                    }
                }
            }
            Spacer()

            if !isEditing {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 10)
    }

    private func assistantMetaChip(label: String) -> some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(uiColor: .secondarySystemFill))
            )
    }
}
