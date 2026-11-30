import SwiftUI

struct SettingsItemView: View {
    let title: String
    let selectedValue: String
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack {
                Text(selectedValue)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.\(title.lowercased().replacingOccurrences(of: " ", with: "."))")
        .accessibilityHint("Opens \(title.lowercased())")
    }
}

#Preview {
    SettingsItemView(
        title: "DEFAULT MODEL",
        selectedValue: "gpt-4",
        action: {}
    )
    .previewLayout(.sizeThatFits)
}
