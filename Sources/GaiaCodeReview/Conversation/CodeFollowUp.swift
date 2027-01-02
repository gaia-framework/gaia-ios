import GaiaSDK
import SwiftUI

/// Keeping request state with the draft prevents a tab change from enabling duplicate submissions.
@MainActor @Observable
public final class CodeFollowUpDraft {
    public var text = ""
    var focusRequest: UUID?
    fileprivate var selectedModel: String?
    fileprivate var reasoning = CodeReasoningPreferences()
    fileprivate let media = CodeAttachmentDraft()
    fileprivate var submitting = false
    fileprivate var unconfirmed = false
    fileprivate var sentPrompt: String?
    fileprivate var previousTurns = 0

    public init() {}
}

/// Continues a conversation without giving the composer any repository or publication controls.
struct CodeFollowUp: View {
    let api: CodeSessionsClient
    let session: CodeSession
    let catalog: CodeCapabilities
    let isCurrent: () -> Bool
    let refresh: (CodeSession?) -> Void
    @Bindable var model: CodeFollowUpDraft
    @State private var confirmingStop: CodeSession?
    @FocusState private var composing: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    @State private var expanded = false
    @FocusState private var editingExpanded: Bool
    #endif

    private var queueing: Bool { session.state == "running" }
    private var acceptsInput: Bool { catalog.allowsQueue(session) || session.canContinue }
    private var locked: Bool { model.submitting || model.unconfirmed }
    private var prompt: LocalizedStringKey { queueing ? "Queue a follow-up" : "Ask for a follow-up" }
    private var chosenModel: String {
        guard let selection = model.selectedModel, catalog.selectableTurnModels.contains(selection) else {
            return session.model
        }
        return selection
    }
    private var hasSettings: Bool {
        acceptsInput && (!catalog.selectableTurnModels.isEmpty || !catalog.reasoningLevels(for: chosenModel).isEmpty)
    }
    private var canSend: Bool {
        acceptsInput && !model.submitting && !model.unconfirmed && CodeSession.Question.accepts(model.text)
            && model.media.ready(for: mediaKinds)
    }

    private var mediaKinds: Set<CodeAttachment.Kind> { catalog.attachmentKinds(for: chosenModel) }

    @State private var allowDebug = false

    private var canDebug: Bool {
        api.isPaired && !queueing && catalog.allowsAgentDebug(targetId: session.targetId, task: session)
    }

    private var settings: some View {
        HStack(spacing: 8) {
            if acceptsInput && catalog.offersMedia {
                CodeAttachmentPicker(draft: model.media, kinds: mediaKinds, beforePicking: dismissKeyboard)
            }
            if hasSettings {
                CodeModelPicker(
                    model: Binding(get: { chosenModel }, set: { model.selectedModel = $0 }),
                    models: catalog.selectableTurnModels, choices: $model.reasoning, catalog: catalog,
                    previous: session, identifier: "code.followup.model", compact: true,
                    allowsKeepingCurrent: true, onPresent: dismissKeyboard)
                    .layoutPriority(1)
            }
            if canDebug {
                CodeDebugPermissions(allowed: $allowDebug, compact: true, onPresent: dismissKeyboard)
                    .layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(locked)
        .font(.subheadline.weight(.medium))
    }

    private func dismissKeyboard() {
        composing = false
        #if os(iOS)
        editingExpanded = false
        #endif
    }

    private var lineLimit: Int {
        #if os(iOS)
        if height == .compact { return 1 }
        #endif
        return typeSize.isAccessibilitySize ? 2 : 5
    }

    @ViewBuilder private var draftInfo: some View {
        if model.unconfirmed {
            Text(model.sentPrompt == nil
                 ? "Couldn’t confirm the stop request. Refresh to check the task."
                 : "Couldn’t confirm that request. Refresh to check the latest activity before retrying.")
                .font(.callout)
        }
        if model.text.utf16.count > 4000 {
            Text("Use up to 4,000 characters.").font(.caption).foregroundStyle(.red)
        }
        if acceptsInput {
            CodeAttachmentTray(draft: model.media, kinds: mediaKinds, queued: queueing, locked: locked)
        }
    }

    private func queuedPreview(_ queued: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Queued for the next turn", systemImage: "clock")
                .font(.subheadline.weight(.medium))
            Text(verbatim: queued).lineLimit(3).textSelection(.enabled)
            if let items = session.queuedAttachments {
                SavedCodeAttachments(items, api: api, sessionID: session.id, alignment: .leading, isCurrent: isCurrent)
            }
            if let name = session.queuedModel {
                let effort = session.queuedReasoningEffort.map { CodeReasoning.level($0).title }
                Text(verbatim: [name, effort].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("code.followup.queued")
    }

    private var draftField: some View {
        HStack(alignment: .top, spacing: 0) {
            TextField(prompt, text: $model.text, prompt: Text(prompt).foregroundColor(.primary.opacity(0.64)),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .focused($composing)
                .codeImagePaste(model.media, kinds: mediaKinds, enabled: composing && !locked)
                .lineLimit(1...lineLimit)
                .padding(.vertical, 10)
                .frame(minHeight: activityHitHeight)
                .accessibilityIdentifier("code.followup.draft")
            #if os(iOS)
            Button {
                dismissKeyboard()
                expanded = true
            } label: {
                Image(systemName: "arrow.down.left.and.arrow.up.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: activityHitHeight, height: activityHitHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Expand follow-up")
            .accessibilityIdentifier("code.followup.expand")
            #endif
        }
        .disabled(locked)
    }

    private var sendShortcut: KeyboardShortcut? {
        #if os(iOS)
        let editing = expanded ? editingExpanded : composing
        #else
        let editing = composing
        #endif
        return editing ? KeyboardShortcut(.return, modifiers: .command) : nil
    }

    private var sendButton: some View {
        Button {
            Task { await submit() }
        } label: {
            Label(queueing ? "Queue follow-up" : "Send follow-up",
                  systemImage: queueing ? "text.badge.plus" : "arrow.up")
                .labelStyle(.iconOnly)
                .font(.body.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(canSend ? Color.white : Color.primary)
                .background {
                    Circle().fill(canSend ? Color.accentColor : Color.primary.opacity(0.12))
                        .frame(width: actionDiameter, height: actionDiameter)
                }
                .frame(width: activityHitHeight, height: activityHitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(queueing ? "Queue after this turn" : "Send follow-up")
        .keyboardShortcut(sendShortcut)
        .accessibilityIdentifier("code.followup.send")
        .disabled(!canSend)
    }

    private var actionDiameter: CGFloat { activityHitHeight - 8 }

    @ViewBuilder private func actions(showStop: Bool) -> some View {
        CodeContextIndicator(session: session, onPresent: dismissKeyboard)
        if model.submitting {
            ProgressView().controlSize(.small)
                .frame(width: activityHitHeight, height: activityHitHeight)
        } else if model.unconfirmed {
            Button("Refresh session", systemImage: "arrow.clockwise") { Task { await reconcile() } }
                .labelStyle(.iconOnly)
                .frame(minWidth: activityHitHeight, minHeight: activityHitHeight)
                .help("Refresh session")
        } else {
            if acceptsInput { sendButton }
            if showStop && session.canStop {
                Button {
                    dismissKeyboard()
                    confirmingStop = session
                } label: {
                    Label("Stop task", systemImage: "stop.fill")
                        .labelStyle(.iconOnly)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(.red)
                        .background {
                            Circle().fill(.red.opacity(0.14)).frame(width: actionDiameter, height: actionDiameter)
                        }
                        .frame(width: activityHitHeight, height: activityHitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Stop task")
                .accessibilityIdentifier("code.followup.stop")
            }
        }
    }

    private func toolbarControls(showStop: Bool) -> some View {
        let wrap = typeSize.isAccessibilitySize || (canDebug && catalog.offersMedia)
        return Group {
            if wrap && hasSettings {
                VStack(spacing: 0) {
                    settings
                    HStack(spacing: 2) {
                        Spacer(minLength: 0)
                        actions(showStop: showStop)
                    }
                }
            } else {
                HStack(spacing: 2) {
                    settings
                    actions(showStop: showStop)
                }
            }
        }
    }

    #if os(iOS)
    private var expandedEditor: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 4) {
                TextField(prompt, text: $model.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...)
                    .focused($editingExpanded)
                    .codeImagePaste(model.media, kinds: mediaKinds, enabled: editingExpanded && !locked)
                    .accessibilityIdentifier("code.followup.editor")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { editingExpanded = true }
                    .disabled(locked)
                    .task { editingExpanded = true }
                draftInfo
                toolbarControls(showStop: false)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
            .navigationTitle(queueing ? "Queue a follow-up" : "Follow-up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { expanded = false }
                        .accessibilityHint("Keep this draft in the session.")
                        .accessibilityIdentifier("code.followup.collapse")
                }
            }
        }
        .presentationSizing(.page)
    }
    #endif

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            draftInfo
            if let queued = session.queuedPrompt, !queued.isEmpty {
                queuedPreview(queued).padding(.top, 8)
            } else if acceptsInput {
                draftField
            }
            toolbarControls(showStop: true)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        #if os(iOS)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: outline)
        .sheet(isPresented: $expanded) { expandedEditor }
        .onChange(of: acceptsInput) { if !acceptsInput { expanded = false } }
        #else
        .background(.background, in: outline)
        #endif
        .overlay { outline.strokeBorder(Color.primary.opacity(0.14)).allowsHitTesting(false) }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .alert("Stop the current task?", isPresented: Binding(
            get: { confirmingStop != nil }, set: { if !$0 { confirmingStop = nil } }
        ), presenting: confirmingStop) { requested in
            Button(requested.queuedPrompt?.isEmpty == false ? "Stop both" : "Stop task", role: .destructive) {
                guard session.permitsStopConfirmed(for: requested) else { return }
                Task { await submit(stop: true) }
            }
            Button("Cancel", role: .cancel) { /* SwiftUI dismisses the alert without applying changes. */ }
        } message: { requested in
            if requested.queuedPrompt?.isEmpty == false {
                Text("Stopping also cancels the queued follow-up.")
            }
        }
        .onChange(of: model.focusRequest) { if acceptsInput && !locked { composing = true } }
        .onChange(of: session.version) {
            if let confirmingStop, !session.permitsStopConfirmed(for: confirmingStop) {
                self.confirmingStop = nil
            }
        }
        .onChange(of: session.attempt) { allowDebug = false }
        .onChange(of: chosenModel) { allowDebug = false }
        .onChange(of: model.reasoning.parameter(for: chosenModel, in: catalog, previous: session)) {
            allowDebug = false
        }
        .onChange(of: canDebug) { allowDebug = false }
    }

    private func sameTask(_ result: CodeSession) -> Bool {
        result.id.utf8.elementsEqual(session.id.utf8)
            && result.targetId.map({ Data($0.utf8) }) == session.targetId.map({ Data($0.utf8) })
    }

    private func submit(stop: Bool = false) async {
        guard isCurrent(), !model.submitting, !model.unconfirmed, stop ? session.canStop : canSend else { return }
        dismissKeyboard()
        model.submitting = true
        defer { model.submitting = false }
        let prompt = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferred = chosenModel == session.model ? nil : chosenModel
        let files = model.media.files
        let effort = model.reasoning.parameter(for: chosenModel, in: catalog, previous: session)
        let debugThisTurn = canDebug && allowDebug
        allowDebug = false
        model.sentPrompt = stop ? nil : prompt
        model.previousTurns = session.turnCount
        do {
            let result: CodeSession
            if stop {
                result = try await api.stop(session, requestId: UUID())
                guard result.acknowledgesStop(of: session) else {
                    throw NetworkError.invalidResponse
                }
            } else if queueing {
                result = try await api.queue(session, prompt: prompt, model: preferred, reasoningEffort: effort,
                                             capabilities: catalog, requestId: UUID(), attachments: files)
            } else {
                result = try await api.turn(
                    session, prompt: prompt,
                    options: .init(model: preferred, reasoningEffort: effort, allowDebug: debugThisTurn),
                    capabilities: catalog, requestId: UUID(), attachments: files)
            }
            guard isCurrent() else { return }
            if !stop {
                model.media.clearIfSubmitted(files)
                model.text = ""
                #if os(iOS)
                expanded = false
                #endif
                model.selectedModel = nil
                model.reasoning = CodeReasoningPreferences()
            }
            model.sentPrompt = nil
            refresh(result)
        } catch let problem as CodeAttachmentError {
            guard isCurrent() else { return }
            model.sentPrompt = nil
            model.media.report(problem)
        } catch {
            guard isCurrent() else { return }
            model.unconfirmed = true
            if codeDenied(error) { refresh(nil) }
        }
    }

    private func reconcile() async {
        guard !model.submitting, isCurrent() else { return }
        model.submitting = true
        defer { model.submitting = false }
        do {
            let current = try await api.detail(id: session.id)
            guard isCurrent(), sameTask(current), current.version >= session.version else { return }
            let queued = (current.queuedAttachments ?? []).map(\.id) == model.media.ids
            let submitted = (current.history?.last?.attachments ?? []).map(\.id) == model.media.ids
            if let prompt = model.sentPrompt, current.queuedPrompt == prompt && queued
                || current.turnCount > model.previousTurns && current.history?.last?.prompt == prompt && submitted {
                model.media.clear()
                model.text = ""
                model.selectedModel = nil
                model.reasoning = CodeReasoningPreferences()
            }
            model.sentPrompt = nil
            model.unconfirmed = false
            refresh(current)
        } catch {
            if codeDenied(error) { refresh(nil) }
        }
    }
}
