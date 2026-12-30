import SwiftUI

/// Shared choice and custom answer controls. Selecting a suggestion never
/// destroys an in-progress free-text answer.
struct QuestionFields<Action: View>: View {
    let options: [String]
    @Binding var suggestion: String?
    @Binding var draft: String
    @FocusState.Binding var editing: Bool
    let compactEditing: Bool
    let sending: Bool
    let needsRefresh: Bool
    @ViewBuilder let action: () -> Action

    var body: some View {
        // A short landscape sheet can fit the prompt and focused editor,
        // but the suggestions can push the reply behind the keyboard during
        // rotation. Hide keyboard restores every option without losing text.
        if !compactEditing && !options.isEmpty { suggestions }
        HStack(alignment: .center, spacing: 8) {
            replyEditor
            action()
        }
        .id(QuestionAnchor.editor)
    }

    private var suggestions: some View {
        VStack(spacing: 8) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = suggestion == option
                Button {
                    editing = false
                    suggestion = option
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .accessibilityHidden(true)
                        Text(verbatim: option)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: max(44, activityHitHeight), alignment: .leading)
                    .background(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        if selected {
                            RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .disabled(sending || needsRefresh)
    }

    @ViewBuilder
    private var replyEditor: some View {
        if suggestion != nil {
            Button {
                suggestion = nil
                editing = true
            } label: {
                Label(draft.isEmpty ? "Write your own reply" : "Continue your draft", systemImage: "pencil")
                    .foregroundStyle(.tint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("code.question.custom")
            .disabled(sending || needsRefresh)
        } else {
            TextField(options.isEmpty ? "Your reply" : "Or write your own reply", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(compactEditing ? 1...2 : 2...6)
                .focused($editing)
                .padding(.horizontal, 14)
                .padding(.vertical, compactEditing ? 8 : 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(editing ? Color.accentColor : Color.secondary.opacity(0.35),
                                      lineWidth: editing ? 1.5 : 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onTapGesture { editing = true }
                .accessibilityLabel("Your reply")
                .accessibilityIdentifier("code.question.answer")
                .disabled(sending || needsRefresh)
        }
    }
}

enum QuestionAnchor {
    case editor
    case problem
    case beginning
}
