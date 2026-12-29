import GaiaSDK
import SwiftUI

/// Keeping request state with the draft prevents a tab change from enabling duplicate submissions.
@MainActor @Observable
public final class CodeFollowUpDraft {
    public var text = ""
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

    private var queueing: Bool { session.state == "running" }
    private var acceptsInput: Bool { session.canQueue || session.canContinue }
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
                CodeAttachmentPicker(draft: model.media, kinds: mediaKinds) { composing = false }
            }
            if hasSettings {
                CodeModelPicker(
                    model: Binding(get: { chosenModel }, set: { model.selectedModel = $0 }),
                    models: catalog.selectableTurnModels, choices: $model.reasoning, catalog: catalog,
                    previous: session, identifier: "code.followup.model", compact: true,
                    allowsKeepingCurrent: true, onPresent: { composing = false })
            }
            if canDebug {
                CodeDebugPermissions(allowed: $allowDebug, compact: true, onPresent: { composing = false })
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
        }
        .disabled(model.submitting || model.unconfirmed)
        .font(.subheadline.weight(.medium))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.unconfirmed {
                Text(model.sentPrompt == nil
                     ? "Couldn’t confirm the stop request. Refresh to check the task."
                     : "Couldn’t confirm that request. Refresh to check the latest activity before retrying.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            if model.text.utf16.count > 4000 {
                Text("Use up to 4,000 characters.").font(.caption).foregroundStyle(.red)
            }
            if acceptsInput {
                CodeAttachmentTray(draft: model.media, kinds: mediaKinds, queued: queueing,
                                   locked: model.submitting || model.unconfirmed)
            }
            if hasSettings || canDebug || acceptsInput && catalog.offersMedia {
                HStack(spacing: 6) {
                    settings
                    contextButton
                }
                .frame(minHeight: 34)
            }
            HStack(alignment: .center, spacing: 8) {
                if !hasSettings && !canDebug && !(acceptsInput && catalog.offersMedia) { contextButton }
                if let queued = session.queuedPrompt, !queued.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Queued for the next turn", systemImage: "clock")
                            .labelStyle(.titleAndIcon)
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(verbatim: queued).lineLimit(3).textSelection(.enabled)
                        if let items = session.queuedAttachments {
                            SavedCodeAttachments(items, api: api, sessionID: session.id,
                                                 alignment: .leading, isCurrent: isCurrent)
                        }
                        if let name = session.queuedModel {
                            let effort = session.queuedReasoningEffort.map { CodeReasoning.level($0).title }
                            Text(verbatim: [name, effort].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("code.followup.queued")
                } else if acceptsInput {
                    TextField(queueing ? "Queue a follow-up" : "Ask for a follow-up", text: $model.text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .focused($composing)
                        .codeImagePaste(model.media, kinds: mediaKinds,
                                        enabled: composing && !model.submitting && !model.unconfirmed)
                        .lineLimit(1...5)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
                        .disabled(model.submitting || model.unconfirmed)
                        .accessibilityIdentifier("code.followup.draft")
                } else {
                    Spacer(minLength: 0)
                }
                if model.submitting {
                    ProgressView().controlSize(.small)
                } else if model.unconfirmed {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await reconcile() } }
                        .help("Refresh session")
                } else {
                    if acceptsInput {
                        Button(queueing ? "Queue follow-up" : "Send follow-up",
                               systemImage: queueing ? "text.badge.plus" : "arrow.up") {
                            Task { await submit() }
                        }
                        .buttonStyle(.borderedProminent)
                        .font(.body.weight(.bold))
                        .symbolRenderingMode(.monochrome)
                        .help(queueing ? "Queue after this turn" : "Send follow-up")
                        .keyboardShortcut(composing ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .accessibilityIdentifier("code.followup.send")
                        .disabled(!canSend)
                    }
                    if session.canStop {
                        Button("Stop task", systemImage: "stop.fill") {
                            composing = false
                            confirmingStop = session
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        .help("Stop task")
                        .accessibilityIdentifier("code.followup.stop")
                    }
                }
            }
            .labelStyle(.iconOnly)
            #if os(iOS)
            .buttonBorderShape(.circle)
            #endif
            .controlSize(.large)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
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

    private var contextButton: some View {
        CodeContextIndicator(session: session) { composing = false }
    }

    private func sameTask(_ result: CodeSession) -> Bool {
        result.id.utf8.elementsEqual(session.id.utf8)
            && result.targetId.map({ Data($0.utf8) }) == session.targetId.map({ Data($0.utf8) })
    }

    private func submit(stop: Bool = false) async {
        guard isCurrent(), !model.submitting, !model.unconfirmed, stop ? session.canStop : canSend else { return }
        composing = false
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
                result = try await api.turn(session, prompt: prompt, model: preferred, reasoningEffort: effort,
                                            capabilities: catalog, allowDebug: debugThisTurn, requestId: UUID(),
                                            attachments: files)
            }
            guard isCurrent() else { return }
            if !stop {
                model.media.clearIfSubmitted(files)
                model.text = ""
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
