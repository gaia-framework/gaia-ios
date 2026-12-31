import GaiaSDK
import SwiftUI

public extension EnvironmentValues {
    /// Supply the active call's controls without owning audio in a review sheet.
    @Entry var codeDecisionCallBar: CodeDecisionCallBar?
}

/// Keep the environment value stable while session snapshots refresh. The
/// hosted controls observe their transport directly for mute and end events.
public struct CodeDecisionCallBar: View, Equatable {
    private let id: ObjectIdentifier
    private let controls: @MainActor @Sendable () -> AnyView

    public init<Content: View>(
        observing call: AnyObject,
        @ViewBuilder controls: @escaping @MainActor @Sendable () -> Content
    ) {
        id = ObjectIdentifier(call)
        self.controls = { AnyView(controls()) }
    }

    public nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    public var body: some View { controls() }
}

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
    private let questionDrafts: CodeQuestionDraftStorage?

    public init(
        api: CodeSessionsClient, session: CodeSession, catalog: CodeCapabilities,
        followUp: CodeFollowUpDraft? = nil, historyVisible: Bool = false,
        questionDrafts: CodeQuestionDraftStorage? = nil,
        isCurrent: @escaping () -> Bool = { true }, refresh: @escaping (CodeSession?) -> Void
    ) {
        self.api = api
        self.session = session
        self.catalog = catalog
        self.followUp = followUp
        self.questionDrafts = questionDrafts
        self.historyVisible = historyVisible
        self.isCurrent = isCurrent
        self.refresh = refresh
    }

    private var ending: Bool { session.state == "stopping" || session.state == "stopped" }
    private var showsFollowUp: Bool {
        followUp != nil && catalog.canCreate && (session.canStop || session.canContinue)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let event = session.compaction, !(ending && event.state == "compacting"), !shownInHistory(event) {
                compaction(event)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .id(event.at)
            }
            if !ending, let approval = session.approval, catalog.toolApprovals == true {
                Divider()
                CodeToolApproval(api: api, session: session, approval: approval, catalog: catalog,
                                 isCurrent: isCurrent, refresh: refresh)
                    .id(approval)
            }
            if !ending, let question = session.question, catalog.questions == true {
                Divider()
                SessionQuestion(
                    api: api, session: session, question: question, catalog: catalog, storage: questionDrafts,
                    isCurrent: isCurrent, refresh: refresh
                )
                // Preserve an answer draft as work continues, but never reuse it for a new question.
                .id([session.id, question.id])
            }
            if let followUp, showsFollowUp {
                CodeFollowUp(api: api, session: session, catalog: catalog, isCurrent: isCurrent,
                             refresh: refresh, model: followUp)
                    .id(session.id)
            }
        }
        .frame(maxWidth: 820)
        .frame(maxWidth: .infinity)
        .background {
            // Only the visible composer covers the diff under the home indicator.
            #if os(iOS)
            if showsFollowUp {
                Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .bottom)
            } else {
                Rectangle().fill(.bar)
            }
            #else
            Rectangle().fill(.bar)
            #endif
        }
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
            CodeClarificationRow(item: entries[index], resolvedAt: nil)
        }
    }
}

struct CodeClarificationRow: View {
    let item: CodeSession.Clarification
    let resolvedAt: Date?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "questionmark.bubble")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let resolvedAt {
                    Text(resolvedAt, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("code.question.resolvedAt")
                }
                // Keep VoiceOver labels separate from the selectable AppKit text.
                Text(verbatim: item.question)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityRepresentation { Text("Question: \(item.question)") }
                if let answer = item.answer {
                    Text(verbatim: answer)
                        .font(.body.weight(.semibold))
                        .textSelection(.enabled)
                        .accessibilityRepresentation { Text("You: \(answer)") }
                } else {
                    Text("Skipped").font(.callout).foregroundStyle(.secondary)
                }
            }
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

private struct SessionQuestion: View {
    @Environment(\.codeDecisionCallBar) private var callBar
    @State private var openedInCall = false
    #if os(iOS)
    // A form sheet can itself be compact even in a full-width iPad window.
    @Environment(\.horizontalSizeClass) private var windowWidth
    #endif
    let api: CodeSessionsClient
    let session: CodeSession
    let question: CodeSession.Question
    let catalog: CodeCapabilities
    let storage: CodeQuestionDraftStorage?
    let isCurrent: () -> Bool
    let refresh: (CodeSession?) -> Void

    @State private var presented = false
    @State private var suggestion: String?
    @State private var draft = ""
    @State private var group = QuestionGroupDraft()
    @State private var restored = false
    @State private var recoveryWarning = false
    @State private var persistence: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase
    @State private var sending = false
    @State private var needsRefresh = false
    @State private var problem: String?

    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var heightClass
    #endif

    private var answer: String { suggestion ?? draft }
    private var hasReply: Bool { !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var compact: Bool {
        #if os(iOS)
        heightClass == .compact
        #else
        false
        #endif
    }

    private var needsRoom: Bool {
        if let items = question.items {
            return typeSize >= .xLarge || items.count > 3 || items.contains {
                $0.text.count > 85 || $0.text.contains(where: \.isNewline)
                    || $0.options.count > 2 || $0.options.contains { $0.count > 36 }
            }
        }
        return typeSize >= .xxLarge || question.options.count > 2
            || question.text.contains(where: \.isNewline) || question.text.count > 90
    }

    #if os(macOS)
    private var formHeight: CGFloat {
        if needsRoom { return 540 }
        if question.items != nil { return openedInCall ? 475 : 410 }
        return min(540, (openedInCall ? 310 : 240) + 52 * CGFloat(question.options.count))
    }
    #endif

    private var preview: QuestionGroupDraft {
        guard !presented, let items = question.items else { return group }
        return group.preview(in: items)
    }

    private var selection: CodeSession.Question.Item? {
        question.items.flatMap { preview.current(in: $0) }
    }

    private var caption: String {
        if let items = question.items {
            let count = group.completed(in: items)
            if preview.reviewing { return "Review answers · \(count) of \(items.count) ready" }
            return "Question \(preview.position + 1) of \(items.count) · \(count) ready"
        }
        return hasReply ? "Continue your reply" : "Reply requested"
    }

    private var replyNote: String {
        if session.approval != nil { return "Answering won’t approve the action." }
        if session.state == "review" { return "Your reply starts a follow-up." }
        return "If the task finishes first, your reply starts a follow-up."
    }

    private var questionHint: String {
        if let items = question.items {
            if preview.reviewing { return "Review and submit your answers." }
            return group.completed(in: items) > 0 ? "Continue your answers." : "Open the first question."
        }
        return hasReply ? "Continue your reply" : "Open question and reply"
    }

    private var prompt: some View {
        Text(verbatim: selection?.text ?? question.text)
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Short questions size the row naturally. A long prompt can be read in
    /// place without pushing the composer or a simultaneous approval offscreen.
    private var pendingPrompt: some View {
        #if os(macOS)
        // Eight lines of the standard macOS body font.
        let limit: CGFloat = 128
        #else
        let regularLimit: CGFloat = typeSize.isAccessibilitySize ? 130 : 108
        let limit: CGFloat = compact ? 64 : regularLimit
        #endif
        return ViewThatFits(in: .vertical) {
            prompt
            ScrollView { prompt }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(height: limit)
        }
        .frame(maxHeight: limit)
        .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        Button {
            // Keep the enlarged sheet steady if the user hangs up while editing.
            openedInCall = callBar != nil
            if let items = question.items { group.open(in: items) }
            presented = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "questionmark.bubble").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: caption)
                        .font(.caption.weight(.semibold)).foregroundStyle(.tint)
                    pendingPrompt
                }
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
        .accessibilityLabel(Text(verbatim: selection?.text ?? question.text))
        .accessibilityValue(Text(verbatim: caption))
        .accessibilityHint(questionHint)
        .task { await restore() }
        .onChange(of: group) { save() }
        .onChange(of: phase) {
            if phase != .active { save(immediately: true) }
        }
        .onChange(of: presented) {
            if !presented { save(immediately: true) }
        }
        .onDisappear { save(immediately: true) }
        .sheet(isPresented: $presented) {
            form
                .interactiveDismissDisabled(sending)
                #if os(macOS)
                .frame(minWidth: 430, idealWidth: 480, minHeight: question.items == nil ? 240 : 355,
                       idealHeight: formHeight)
                #else
                .presentationBackground(Color(uiColor: .systemBackground))
                .modifier(QuestionSheetSize(optionCount: question.options.count, regularWidth: windowWidth == .regular,
                                            needsRoom: needsRoom, grouped: question.items != nil, openedInCall: openedInCall))
                #endif
        }
    }

    private func restore() async {
        guard !restored, question.validGroup, let items = question.items, let storage else { return }
        do {
            if let data = try await storage.read() {
                let restoredDraft = try JSONDecoder().decode(QuestionGroupDraft.self, from: data)
                guard !Task.isCancelled else { return }
                if restoredDraft.matches(items) {
                    group = restoredDraft

                    // A tap can present the progress indicator while storage
                    // resolves. Reconcile once, then preserve that editor.
                    if presented { group.open(in: items) }
                }
            }
        } catch {
            recoveryWarning = true
        }
        restored = true
    }

    private func save(immediately: Bool = false) {
        guard restored, question.validGroup, let storage else { return }
        persistence?.cancel()
        let snapshot = group
        persistence = Task {
            do {
                if !immediately { try await Task.sleep(for: .milliseconds(260)) }
                try Task.checkCancellation()
                try await storage.write(JSONEncoder().encode(snapshot))
                if !Task.isCancelled { recoveryWarning = false }
            } catch {
                if !Task.isCancelled { recoveryWarning = true }
            }
        }
    }

    @ViewBuilder private var form: some View {
        if let items = question.items {
            if question.validGroup && storage != nil && !restored {
                ProgressView("Restoring replies…")
            } else if question.validGroup && catalog.groupedQuestions == true {
                QuestionGroupForm(items: items, group: $group, presented: $presented, sending: sending,
                                  needsRefresh: needsRefresh, recoveryWarning: recoveryWarning,
                                  problem: problem, checkStatus: checkStatus) { replies in
                    await submit {
                        try await api.answerAll(session, question: question, replies: replies, capabilities: catalog)
                    }
                }
            } else {
                VStack(spacing: 16) {
                    Text("These questions are unavailable. Refresh the session and try again.")
                    Button("Close") { presented = false }
                }
                .padding()
            }
        } else {
            QuestionForm(question: question, replyNote: replyNote, presented: $presented,
                         suggestion: $suggestion, draft: $draft,
                         sending: sending, needsRefresh: needsRefresh, problem: problem, submit: { reply in
                await submit {
                    try await api.answer(session, question: question, reply: reply, capabilities: catalog)
                }
            }, checkStatus: checkStatus)
        }
    }

    private func submit(_ operation: () async throws -> CodeSession) async {
        guard !sending, !needsRefresh, isCurrent() else { return }
        sending = true
        problem = nil
        defer { sending = false }
        do {
            let updated = try await operation()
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
        if let storage, let result, result.question?.id != question.id {
            persistence?.cancel()
            restored = false
            Task { await storage.clear() }
        }
        presented = false
        refresh(result)
    }
}

private struct QuestionForm: View {
    @Environment(\.codeDecisionCallBar) private var callBar
    let question: CodeSession.Question
    let replyNote: String
    @Binding var presented: Bool
    @Binding var suggestion: String?
    @Binding var draft: String
    let sending: Bool
    let needsRefresh: Bool
    let problem: String?
    let submit: (CodeSession.Question.Reply) async -> Void
    let checkStatus: () async -> Void

    private typealias Target = QuestionAnchor

    @State private var confirmingSkip = false
    @FocusState private var editing: Bool
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    private var compactEditing: Bool { height == .compact && editing }
    #else
    private var compactEditing: Bool { false }
    #endif

    private var answer: String { suggestion ?? draft }
    private var hasReply: Bool { !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(verbatim: question.text)
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("code.question.prompt")
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        fields
                        if answer.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 4000 {
                            Text("Use up to 4,000 characters.").font(.caption).foregroundStyle(.red)
                        }
                        if let problem {
                            Label(problem, systemImage: "exclamationmark.triangle")
                                .fixedSize(horizontal: false, vertical: true)
                                .id(Target.problem)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: replyNote)
                                .accessibilityIdentifier("code.question.note")
                                .font(.subheadline)
                                .foregroundStyle(Color.primary.opacity(0.76))
                                .fixedSize(horizontal: false, vertical: true)
                            if !needsRefresh {
                                skipButton
                            }
                        }
                    }
                    .frame(maxWidth: 580, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, compactEditing ? 6 : 16)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: editing) {
                    if editing { reader.scrollTo(Target.editor, anchor: .center) }
                }
                .onChange(of: suggestion) {
                    if suggestion != nil { reader.scrollTo(Target.editor, anchor: .center) }
                }
                #if os(iOS)
                .onChange(of: compactEditing) {
                    // Restoring the choices adds rows above the reply. Keep the
                    // editor and Send together when dismissing a landscape keyboard.
                    if !compactEditing { reader.scrollTo(Target.editor, anchor: .center) }
                }
                // Rotation can shrink the editor's viewport without changing focus.
                // Move only for a shrinking viewport, never during an ordinary swipe.
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
                } action: { before, after in
                    if editing && after > 0 && after < before {
                        reader.scrollTo(Target.editor, anchor: .center)
                    }
                }
                #endif
                .onChange(of: problem) {
                    if problem != nil { reader.scrollTo(Target.problem, anchor: .bottom) }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { callBar }
            .navigationTitle("Question")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { presented = false }
                        #if os(iOS)
                        .labelStyle(.iconOnly)
                        #else
                        .labelStyle(.titleOnly)
                        #endif
                        .keyboardShortcut(.cancelAction)
                        .disabled(sending)
                        .accessibilityIdentifier("code.question.close")
                        .accessibilityHint("Keeps this question and your draft open in the session.")
                }
                #if os(iOS)
                if compactEditing {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Hide keyboard", systemImage: "keyboard.chevron.compact.down") { editing = false }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("code.question.hideKeyboard")
                    }
                }
                #endif
            }
        }
    }

    @ViewBuilder
    private var replyAction: some View {
        if sending {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Updating question")
        } else if needsRefresh {
            Button {
                Task { await checkStatus() }
            } label: {
                replyIcon("Refresh question", symbol: "arrow.clockwise", enabled: true)
            }
            .buttonStyle(.plain)
            .help("Refresh question")
            .accessibilityIdentifier("code.question.refresh")
        } else {
            let canSend = CodeSession.Question.accepts(answer)
            Button {
                let reply = answer
                Task { await submit(.answer(reply)) }
            } label: {
                replyIcon("Send reply", symbol: "arrow.up", enabled: canSend)
            }
            .buttonStyle(.plain)
            .help("Send reply")
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSend)
            .accessibilityIdentifier("code.question.send")
        }
    }

    private func replyIcon(_ title: LocalizedStringKey, symbol: String, enabled: Bool) -> some View {
        #if os(iOS)
        // A floating sheet can scale a 44 pt target below 44 onscreen.
        let target: CGFloat = 48
        let diameter: CGFloat = 36
        #else
        let target: CGFloat = activityHitHeight
        let diameter: CGFloat = 28
        #endif
        return Label(title, systemImage: symbol)
            .labelStyle(.iconOnly)
            .font(.body.weight(.bold))
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(width: target, height: target)
            .foregroundStyle(enabled ? Color.white : Color.secondary)
            .background {
                Circle().fill(enabled ? Color.accentColor : Color.secondary.opacity(0.14))
                    .frame(width: diameter, height: diameter)
            }
            .contentShape(Rectangle())
    }

    private var skipButton: some View {
        Button {
            if hasReply { confirmingSkip = true }
            else { Task { await submit(.skip) } }
        } label: {
            Text("Skip question")
                .frame(minHeight: activityHitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.tint)
        .disabled(sending)
        .accessibilityIdentifier("code.question.skip")
        .accessibilityHint("Dismisses this question without sending a reply.")
        .confirmationDialog("Skip this question?", isPresented: $confirmingSkip, titleVisibility: .visible) {
            Button("Skip question", role: .destructive) { Task { await submit(.skip) } }
                .accessibilityIdentifier("code.question.discard")
            Button("Keep editing", role: .cancel) { /* SwiftUI dismisses the alert without applying changes. */ }
        } message: {
            Text("Your reply will be discarded. Close the sheet instead to keep it for later.")
        }
    }

    private var fields: some View {
        QuestionFields(options: question.options, suggestion: $suggestion, draft: $draft, editing: $editing,
                       compactEditing: compactEditing, sending: sending, needsRefresh: needsRefresh) {
            replyAction.frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
        }
    }
}

#if os(iOS)
private struct QuestionSheetSize: ViewModifier {
    let optionCount: Int
    let regularWidth: Bool
    let needsRoom: Bool
    let grouped: Bool
    let openedInCall: Bool
    @ScaledMetric(relativeTo: .body) private var baseHeight: CGFloat = 300

    private var formHeight: CGFloat {
        if needsRoom { return 640 }
        if grouped { return openedInCall ? 555 : 506 }
        return min(640, baseHeight + (openedInCall ? 70 : 0) + 52 * CGFloat(optionCount))
    }

    func body(content: Content) -> some View {
        if regularWidth {
            // Center a form on iPad. Reserve a stable row for each short option
            // so selecting an answer doesn't move the toolbar or the next row.
            content
                .frame(idealHeight: formHeight)
                .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            let single: PresentationDetent = optionCount == 0 ? .height(baseHeight) : .medium
            let short: PresentationDetent = grouped ? .height(492) : single
            content.presentationDetents(needsRoom || openedInCall ? [.large] : [short, .large])
        }
    }
}
#endif
