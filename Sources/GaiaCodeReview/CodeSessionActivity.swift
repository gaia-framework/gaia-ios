import GaiaSDK
import SwiftUI

/// One surface for the paired workbench and the Assistant's review screen.
/// The workbench keeps the review alive while other panes are visible.
public struct CodeSessionActivity: View {
    private let api: CodeSessionsClient
    private let session: CodeSession
    private let catalog: CodeCapabilities
    private let isCurrent: () -> Bool
    private let refresh: (CodeSession?) -> Void
    private let historyVisible: Bool
    private let followUp: CodeFollowUpDraft?

    public init(
        api: CodeSessionsClient, session: CodeSession, catalog: CodeCapabilities,
        followUp: CodeFollowUpDraft? = nil, historyVisible: Bool = false,
        isCurrent: @escaping () -> Bool = { true }, refresh: @escaping (CodeSession?) -> Void
    ) {
        self.api = api
        self.session = session
        self.catalog = catalog
        self.followUp = followUp
        self.historyVisible = historyVisible
        self.isCurrent = isCurrent
        self.refresh = refresh
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let event = session.compaction, !shownInHistory(event) {
                compaction(event)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .id(event.at)
            }
            if let approval = session.approval, catalog.toolApprovals == true {
                Divider()
                CodeToolApproval(api: api, session: session, approval: approval, catalog: catalog,
                                 isCurrent: isCurrent, refresh: refresh)
                    .id(approval)
            }
            if let question = session.question, catalog.questions == true {
                Divider()
                SessionQuestion(
                    api: api, session: session, question: question, catalog: catalog,
                    isCurrent: isCurrent, refresh: refresh
                )
                // Preserve an answer draft as work continues, but never reuse it for a new question.
                .id([session.id, question.id])
            }
            if let followUp, catalog.canCreate, session.canStop || session.canContinue {
                Divider()
                CodeFollowUp(api: api, session: session, catalog: catalog, isCurrent: isCurrent,
                             refresh: refresh, model: followUp)
                    .id(session.id)
            }
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func shownInHistory(_ event: CodeSession.Compaction) -> Bool {
        guard historyVisible || followUp != nil, event.state == "compacted" else { return false }
        return session.history?.last(where: { turn in
            turn.activity?.entries.last(where: { $0.kind == "compaction" && $0.at == event.at }) != nil
        }) != nil
    }

    @ViewBuilder
    private func compaction(_ event: CodeSession.Compaction) -> some View {
        switch event.state {
        case "compacting":
            HStack {
                ProgressView().controlSize(.small)
                Text("Compacting context…")
            }
        case "compacted":
            Label("Context automatically compacted", systemImage: "checkmark.circle")
        case "failed":
            Label("Couldn’t compact context", systemImage: "exclamationmark.triangle")
        default:
            EmptyView()
        }
    }
}

public struct CodeClarifications: View {
    private let entries: [CodeSession.Clarification]

    public init(turn: CodeSession.Turn) {
        entries = turn.clarifications ?? []
    }

    public var body: some View {
        ForEach(entries.indices, id: \.self) { index in
            let item = entries[index]
            VStack(alignment: .leading, spacing: 6) {
                Label("Question", systemImage: "questionmark.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(verbatim: item.question)
                if let answer = item.answer {
                    Text(verbatim: answer)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityLabel(Text("You: \(answer)"))
                } else {
                    Text("Skipped").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct SessionQuestion: View {
    let api: CodeSessionsClient
    let session: CodeSession
    let question: CodeSession.Question
    let catalog: CodeCapabilities
    let isCurrent: () -> Bool
    let refresh: (CodeSession?) -> Void

    @State private var presented = false
    @State private var suggestion: String?
    @State private var draft = ""
    @FocusState private var editing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sending = false
    @State private var needsRefresh = false
    @State private var problem: String?

    private var answer: String { suggestion ?? draft }

    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(answer.isEmpty ? "Reply requested" : "Continue your reply")
                        .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    Text(verbatim: question.text).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrowshape.turn.up.left")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Reply")
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("code.question")
        .sheet(isPresented: $presented) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(verbatim: question.text)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if !question.options.isEmpty {
                            suggestions
                        }
                        replyEditor
                        if answer.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 4000 {
                            Text("Use up to 4,000 characters.").font(.caption).foregroundStyle(.red)
                        }
                        Text("If this task finishes first, your reply may start a follow-up.")
                            .font(.subheadline)
                            .foregroundStyle(Color.primary.opacity(0.78))
                            .fixedSize(horizontal: false, vertical: true)
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: 580, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) { actions }
                .navigationTitle("Question")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { presented = false }.disabled(sending)
                    }
                }
                #endif
            }
            .interactiveDismissDisabled(sending)
            #if os(macOS)
            .frame(minWidth: 430, idealWidth: 480, minHeight: 330, idealHeight: 400)
            #else
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(0.64), .large])
            #endif
        }
    }

    private var suggestions: some View {
        VStack(spacing: 8) {
            ForEach(question.options.indices, id: \.self) { index in
                let option = question.options[index]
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
                    .frame(minHeight: activityHitHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("code.question.custom")
            .disabled(sending || needsRefresh)
        } else {
            TextField(question.options.isEmpty ? "Your reply" : "Or write your own reply", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(2...6)
                .focused($editing)
                .padding(14)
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

    private var actions: some View {
        HStack {
            #if os(macOS)
            Button("Close") { presented = false }
                .keyboardShortcut(.cancelAction)
                .disabled(sending)
            #endif
            if sending { ProgressView().controlSize(.small) }
            Spacer()
            if needsRefresh {
                Button("Refresh question") { Task { await checkStatus() } }
                    .disabled(sending)
            } else {
                Button { Task { await submit(.skip) } } label: {
                    Text("Skip")
                        .frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
                        .contentShape(Rectangle())
                }
                    .disabled(sending)
                    .accessibilityIdentifier("code.question.skip")
                Button("Send reply") { Task { await submit(.answer(answer)) } }
                    .help("Send reply")
                    #if os(iOS)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    #endif
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sending || !CodeSession.Question.accepts(answer))
                    .accessibilityIdentifier("code.question.send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func submit(_ reply: CodeSession.Question.Reply) async {
        guard !sending, !needsRefresh, isCurrent() else { return }
        sending = true
        problem = nil
        defer { sending = false }
        do {
            let updated = try await api.answer(session, question: question, reply: reply, capabilities: catalog)
            guard isCurrent() else { return }
            if updated.question?.id == question.id {
                await reconcile()
            } else {
                finish(updated)
            }
        } catch {
            if codeDenied(error) { finish(nil) }
            else { await reconcile() }
        }
    }

    private func checkStatus() async {
        guard !sending, isCurrent() else { return }
        sending = true
        defer { sending = false }
        await reconcile()
    }

    /// A refresh is safe to repeat. An answer might already have triggered new work.
    private func reconcile() async {
        guard isCurrent() else { return }
        do {
            let current = try await api.detail(id: session.id)
            guard isCurrent() else { return }
            if current.question?.id == question.id {
                needsRefresh = false
                problem = "The question is still open. Check your reply before trying again."
            } else {
                finish(current)
            }
        } catch {
            if codeDenied(error) { finish(nil) }
            else {
                needsRefresh = true
                problem = "Couldn’t confirm the reply. Refresh to check the latest question."
            }
        }
    }

    private func finish(_ result: CodeSession?) {
        guard isCurrent() else { return }
        presented = false
        refresh(result)
    }
}
