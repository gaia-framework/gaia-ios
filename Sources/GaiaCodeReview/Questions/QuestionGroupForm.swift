import GaiaSDK
import SwiftUI

/// Navigation only updates this draft. Submission is a distinct action
/// available after viewing the answers together.
struct QuestionGroupForm: View {
    typealias Item = CodeSession.Question.Item

    let items: [Item]
    @Binding var group: QuestionGroupDraft
    @Binding var presented: Bool
    let sending: Bool
    let needsRefresh: Bool
    let recoveryWarning: Bool
    let problem: String?
    let checkStatus: () async -> Void
    let submit: ([String: CodeSession.Question.Reply]) async -> Void

    @FocusState private var editing: Bool
    @Environment(\.codeDecisionCallBar) private var callBar
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    private var compactEditing: Bool { height == .compact && editing }
    #else
    private var compactEditing: Bool { false }
    #endif

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if recoveryWarning {
                            Label("Couldn’t save these drafts on this device. Keep this session open.",
                                  systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .fixedSize(horizontal: false, vertical: true)
                                .id(QuestionAnchor.problem)
                        }
                        if callBar != nil {
                            Text(group.reviewing
                                 ? "Submit all includes typed replies. Voice submission uses only spoken drafts."
                                 : "To include typed replies, choose Review, then Submit all.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("code.questions.voiceHint")
                        }
                        if group.reviewing {
                            review
                        } else if let item = group.current(in: items) {
                            editor(for: item)
                                .id(item.id)
                        }
                    }
                    .disabled(sending || needsRefresh)
                    .frame(maxWidth: 580, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, compactEditing ? 6 : 16)
                    .frame(maxWidth: .infinity)
                    .id(QuestionAnchor.beginning)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: group.position) { reader.scrollTo(QuestionAnchor.beginning, anchor: .top) }
                .onChange(of: group.reviewing) { reader.scrollTo(QuestionAnchor.beginning, anchor: .top) }
                .onChange(of: problem) {
                    if problem != nil { reader.scrollTo(QuestionAnchor.problem, anchor: .top) }
                }
                .onChange(of: editing) {
                    if editing { reader.scrollTo(QuestionAnchor.editor, anchor: .center) }
                }
                #if os(iOS)
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom
                } action: { before, after in
                    if editing && after > 0 && after < before {
                        reader.scrollTo(QuestionAnchor.editor, anchor: .center)
                    }
                }
                #endif
            }
            .safeAreaInset(edge: .top, spacing: 0) { callBar }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !group.reviewing && !compactEditing { navigator }
            }
            #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Text(group.reviewing ? "Review answers" : "Questions")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        close
                        confirmation
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    Divider()
                }
                .background(.bar)
            }
            #else
            .navigationTitle(group.reviewing ? "Answers" : "Questions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { close }
                ToolbarItem(placement: .confirmationAction) { confirmation }
            }
            #endif
        }
    }

    private var close: some View {
        Button("Close", systemImage: "xmark") { presented = false }
            #if os(iOS)
            .labelStyle(.iconOnly)
            #else
            .labelStyle(.titleOnly)
            #endif
            .disabled(sending)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("code.question.close")
            .accessibilityHint("Keeps all drafts in this session.")
    }

    @ViewBuilder private var confirmation: some View {
        if sending {
            ProgressView().controlSize(.small).accessibilityLabel("Submitting answers")
        } else if needsRefresh {
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await checkStatus() } }
                .accessibilityIdentifier("code.question.refresh")
        } else if group.reviewing {
            Button("Submit all") {
                guard let replies = group.submission(for: items) else { return }
                Task { await submit(replies) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(group.submission(for: items) == nil)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("code.questions.submit")
        } else if compactEditing {
            Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { editing = false }
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("code.question.hideKeyboard")
        } else {
            Button("Review") {
                editing = false
                group.reviewing = true
            }
            .accessibilityHint("Check or edit your answers before submitting.")
            .accessibilityIdentifier("code.questions.review")
        }
    }

    private func move(to index: Int) {
        editing = false
        group.select(index, in: items)
    }

    private var navigator: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button { move(to: group.position - 1) } label: {
                    arrow("chevron.backward")
                }
                .accessibilityLabel("Previous question")
                .accessibilityIdentifier("code.questions.previous")
                .disabled(group.position == 0)
                Spacer(minLength: 0)
                VStack(spacing: 5) {
                    Text("\(group.position + 1) of \(items.count)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    HStack(spacing: 4) {
                        ForEach(items) { item in
                            Capsule()
                                .fill(group.current(in: items)?.id == item.id ? Color.accentColor : Color.secondary.opacity(0.28))
                                .frame(width: 18, height: 4)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Question \(group.position + 1) of \(items.count)")
                .accessibilityValue("\(group.completed(in: items)) ready")
                .accessibilityIdentifier("code.questions.position")
                Spacer(minLength: 0)
                let last = group.position + 1 == items.count
                Button {
                    editing = false
                    if last { group.reviewing = true }
                    else { move(to: group.position + 1) }
                } label: {
                    arrow(last ? "list.bullet" : "chevron.forward")
                }
                .accessibilityLabel(last ? "Review answers" : "Next question")
                .accessibilityIdentifier("code.questions.next")
            }
            .buttonStyle(.borderless)
            .disabled(sending || needsRefresh)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .frame(maxWidth: 620)
        }
        .background(.bar)
    }

    @ViewBuilder private func editor(for item: Item) -> some View {
        let entry = Binding(get: { group[item] }, set: { group[item] = $0 })
        Text(verbatim: item.text)
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("code.question.prompt")
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        if item.draft != nil || item.skipped == true {
            voiceStatus(item)
        }
        if group[item].skipped {
            if group.hasLocalEdit(item) || item.skipped != true {
                Label("Skipped", systemImage: "forward.end")
                    .foregroundStyle(.secondary)
            }
        } else {
            QuestionFields(options: item.options, suggestion: entry.suggestion, draft: entry.draft,
                           editing: $editing, compactEditing: compactEditing, sending: sending, needsRefresh: needsRefresh) {
                // A group is submitted together from the review step.
                EmptyView()
            }
            if group[item].text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 4000 {
                Text("Use up to 4,000 characters.").font(.caption).foregroundStyle(.red)
            }
        }
        Button {
            editing = false
            group[item].skipped.toggle()
        } label: {
            Text(group[item].skipped ? "Undo skip" : "Skip question")
                .frame(minHeight: activityHitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityHint("You can change your choice before you submit all answers.")
        .accessibilityIdentifier("code.question.skip")
    }

    @ViewBuilder private func voiceStatus(_ item: Item) -> some View {
        if group.hasLocalEdit(item) {
            Button {
                editing = false
                group.useVoice(item)
            } label: {
                Label("Restore voice draft", systemImage: "waveform")
                    .frame(minHeight: activityHitHeight)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("code.questions.voice")
        } else {
            Label(item.skipped == true ? "Skipped by voice" : "Draft from voice", systemImage: "waveform")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let missing = items.firstIndex(where: { group[$0].reply == nil }) {
                Button { move(to: missing) } label: {
                    Label("Answer or skip question \(missing + 1) to continue", systemImage: "arrow.turn.down.right")
                        .font(.callout.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: activityHitHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("code.questions.unanswered")
            } else {
                Text("Check your answers before sending. If the task has finished, your replies may start a follow-up.")
            }
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                let alternate = group.voiceDifference(item)
                Button { move(to: index) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: item.text).font(.subheadline)
                            switch group[item].reply {
                            case .answer(let text):
                                Text(verbatim: text).font(.body.weight(.semibold))
                            case .skip:
                                Label("Skipped", systemImage: "forward.end").fontWeight(.medium)
                            case nil:
                                Label("Needs an answer", systemImage: "circle").foregroundStyle(.tint)
                            }
                            if let alternate {
                                Label {
                                    Text(verbatim: alternate)
                                } icon: {
                                    Image(systemName: "waveform")
                                }
                                .font(.caption.weight(.medium))
                            }
                        }
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "pencil").foregroundStyle(.tint).accessibilityHidden(true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(alternate != nil ? "Edit this answer or restore the voice draft." : "Edit this answer")
                .accessibilityIdentifier("code.questions.edit.\(index)")
            }
        }
        .font(.callout)
    }

    private func arrow(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .frame(minWidth: 44, minHeight: activityHitHeight)
            .contentShape(Rectangle())
    }
}
