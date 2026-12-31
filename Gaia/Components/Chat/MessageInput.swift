import GaiaSDK
import SwiftUI
import UIKit

struct MessageInput: View {
    static let horizontalInset: CGFloat = 16

    @ObservedObject var viewModel: ChatViewModel
    @Binding var isShowingPhotoPicker: Bool
    @Binding var isShowingCamera: Bool
    
    let services: ServiceBundle
    var instructions: String?
    var onVoiceCall: () -> Void = { /* No observer is required. */ }
    var voiceInput: ((String, [String], [String]) async throws -> Void)? = nil
    var voiceOnly = false
    var onPresentSheet: () -> Void = { /* No observer is required. */ }
    @State private var voiceInputPending = false
    @State private var voiceInputError: String?
    @State private var voiceInputTask: Task<Void, Never>?

    @FocusState private var isComposerFocused: Bool
    @State private var textDraft: TextMessageDraft?
    @State private var draftAfterCollapse: TextMessageDraft?
    @State private var choosingMedia = false
    @State private var mediaKind: ChatMediaAttachment.Kind = .audio
    @State private var recordingAudio = false
    @State private var choosingModel = false
    @State private var choosingComputer = false
    @State private var choosingExpandedComputer = false
    @State private var isShowingExpandedComposer = false
    @State private var isKeyboardVisible = false
    @State private var isShowingAssistantPicker = false
    @State private var isShowingImageToolSettings = false
    @State private var selectedAssistantDetails: Assistant?
    @State private var requestedAccount: String?

    private var requestScope: String? {
        guard !voiceOnly, voiceInput == nil, viewModel.supportsInteractiveAnswers,
              let account = appSession.interactiveAccount,
              settingsManager.answerMode(for: account) == .onRequest else { return nil }
        return account
    }

    // Both editors share the same one-reply choice until the server accepts this draft.
    private var interactiveRequest: Binding<Bool>? {
        guard let scope = requestScope else { return nil }
        return Binding(get: { requestedAccount == scope }, set: { enabled in
            guard requestScope == scope else { return }
            requestedAccount = enabled ? scope : nil
        })
    }

    private var composerText: String {
        get { viewModel.composerText }
        nonmutating set { viewModel.composerText = newValue }
    }
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject private var appSession: AppSessionStore

    private var shouldUseExternalAttachmentButton: Bool {
        isKeyboardVisible || canSendMessage
    }
    private var composerLeadingInset: CGFloat {
        shouldUseExternalAttachmentButton ? 60 : 0
    }
    private var containerLeadingPadding: CGFloat {
        shouldUseExternalAttachmentButton ? 12 : Self.horizontalInset
    }
    private var accessoryLeadingInset: CGFloat {
        // The rows above the composer span the plus button, even while typing.
        Self.horizontalInset - containerLeadingPadding
    }
    private var shouldShowAssistantControls: Bool {
        viewModel.currentChatId == nil
    }
    private var chooseAssistantInMenu: Bool {
        shouldShowAssistantControls && viewModel.activeAssistant == nil &&
            (typeSize.isAccessibilitySize || verticalSize == .compact) &&
            (viewModel.attachmentCount > 0 || requestScope != nil)
    }
    private var isAwaitingApproval: Bool {
        voiceInput == nil && viewModel.pendingApproval != nil
    }
    private var composerRunId: String? {
        voiceInput != nil || isAwaitingApproval ? nil : viewModel.activeRunId
    }

    private var presentsSheet: Bool {
        isShowingExpandedComposer || choosingMedia || recordingAudio || choosingModel || choosingComputer ||
        textDraft != nil || isShowingAssistantPicker || isShowingImageToolSettings || selectedAssistantDetails != nil
    }

    var body: some View {
        Group {
            if voiceOnly {
                Label("Speak during this call. Typing returns when it ends.", systemImage: "waveform")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            } else {
                composer
                    .onChange(of: presentsSheet) { _, presented in
                        if presented { onPresentSheet() }
                    }
            }
        }
        .onChange(of: requestScope) { _, _ in requestedAccount = nil }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if voiceInput == nil, let name = viewModel.computerName, let issue = viewModel.computerSelectionIssue {
                ComputerSelectionWarning(name: name, issue: issue) { choosingComputer = true }
            }
            if viewModel.isImportingMedia || viewModel.attachmentCount > 0 ||
                (voiceInput == nil && (viewModel.fastMode || viewModel.videoReview != nil)) {
                ComposerAttachmentTray {
                    MediaDraftRow(chat: viewModel, isVoiceInput: voiceInput != nil) { choosingModel = true }
                    if !viewModel.savedImageReferences.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(viewModel.savedImageReferences.count) \(viewModel.savedImageReferences.count == 1 ? "image" : "images") selected · Up to \(viewModel.savedImageLimit)").font(.caption.weight(.semibold))
                            ScrollView(.horizontal) {
                                HStack(alignment: .top, spacing: 12) {
                                    ForEach(viewModel.savedImageReferences) { reference in
                                        VStack(spacing: 4) {
                                            SavedImageView(reference: viewModel.composerPreview(reference), service: services.mediaLibraryService,
                                                           showActions: false, maximumHeight: 72, showsSentSelection: true).frame(width: 72)
                                            Button { viewModel.removeSavedImage(reference) } label: { Label("Remove", systemImage: "xmark.circle") }
                                                .font(.caption).frame(minHeight: 44).accessibilityLabel("Remove selected image")
                                        }
                                    }
                                }
                            }
                            Text(viewModel.imageEditingGuidance(settings: settingsManager)).font(.caption).foregroundStyle(.secondary)
                            if voiceInput == nil {
                                PaintedSelectionControls(chat: viewModel, service: services.mediaLibraryService)
                            } else if viewModel.paintedDraft != nil {
                                VoicePaintedSelectionNotice(chat: viewModel)
                            }
                            HStack {
                                Button("Image tool settings") { isShowingImageToolSettings = true }
                                if viewModel.imageDiscoveryFailed || viewModel.paintedToolDiscoveryFailed {
                                    Button("Retry") { Task { await viewModel.loadImageCapabilities(revalidatePaintedTools: true) } }
                                }
                            }
                            .font(.caption).frame(minHeight: 44)
                        }
                        .padding(12)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                    }
                }
            }
            if let voiceInputError { Text(voiceInputError).font(.caption).foregroundStyle(.red) }
            if let request = interactiveRequest {
                HStack(spacing: 8) {
                    InteractiveReplyToggle(isOn: request, chat: viewModel)
                    if shouldShowAssistantControls && !chooseAssistantInMenu { assistantAccessoryRow }
                }
                .padding(.leading, accessoryLeadingInset)
            } else if shouldShowAssistantControls && !chooseAssistantInMenu {
                assistantAccessoryRow
                    .padding(.leading, accessoryLeadingInset)
            }

            ZStack(alignment: shouldUseExternalAttachmentButton ? .bottomLeading : .leading) {
                composerCapsule
                    .padding(.leading, composerLeadingInset)

                attachmentMenuButton(isInline: !shouldUseExternalAttachmentButton)
                    .padding(.leading, shouldUseExternalAttachmentButton ? 8 : 6)
                    .zIndex(2)
            }
        }
            .padding(.leading, containerLeadingPadding)
            .padding(.trailing, Self.horizontalInset)
            .padding(.bottom, 12)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                    isKeyboardVisible = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
                    isKeyboardVisible = false
                }
            }
            .accessibilityHidden(isShowingExpandedComposer)
            .sheet(isPresented: $isShowingExpandedComposer, onDismiss: {
                textDraft = draftAfterCollapse
                draftAfterCollapse = nil
            }) {
                ExpandedComposerSheet(
                    text: $viewModel.composerText,
                    selectedImages: $viewModel.selectedImages,
                    isShowingPhotoPicker: $isShowingPhotoPicker,
                    isShowingCamera: $isShowingCamera,
                    activeRunId: composerRunId,
                    isStartingRun: viewModel.isStartingRun,
                    canSendMessage: canSendMessage && !isAwaitingApproval && !voiceInputPending,
                    needsLatestForReply: voiceInput == nil && viewModel.browsingHistory,
                    onSend: handlePrimaryAction,
                    onCancelRun: viewModel.cancelActiveRun,
                    interactiveRequest: interactiveRequest,
                    onDraftText: allowsTextDraft ? openTextDraft : nil,
                    computerName: viewModel.computerName,
                    computerIssue: voiceInput == nil ? viewModel.computerSelectionIssue : nil,
                    onChooseComputer: voiceInput == nil && !viewModel.isStartingRun ? { choosingExpandedComputer = true } : nil,
                    chat: viewModel,
                    allowsPainting: voiceInput == nil,
                    imageService: services.mediaLibraryService,
                    imageGuidance: viewModel.imageEditingGuidance(settings: settingsManager)
                )
                .sheet(isPresented: $choosingExpandedComputer) { computerPicker }
            }
            .mediaImporter(isPresented: $choosingMedia, kind: mediaKind, chat: viewModel)
            .sheet(isPresented: $recordingAudio) { ChatRecordingSheet(chat: viewModel) }
            .sheet(isPresented: $choosingModel) { ChatModelPicker(chat: viewModel) }
            .sheet(isPresented: $choosingComputer) { computerPicker }
            .sheet(item: $textDraft) { draft in
                TextMessageDraftSheet(draft: draft) { composerText = "" }
            }
            .sheet(isPresented: $isShowingAssistantPicker) {
                NavigationStack {
                    assistantPickerSheet
                }
            }
            .sheet(isPresented: $isShowingImageToolSettings) {
                NavigationStack {
                    ToolSettingsView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { isShowingImageToolSettings = false } } }
                }
            }
            .task(id: viewModel.savedImageReferences.isEmpty) {
                if !viewModel.savedImageReferences.isEmpty && appSession.availableTools.isEmpty {
                    await viewModel.refreshPaintedToolRegistry()
                }
            }
            .onReceive(appSession.$availableTools) { viewModel.updateImageToolRegistry($0) }
            .onChange(of: viewModel.imageSelectionVersion) { _, _ in isComposerFocused = true }
            .sheet(item: $selectedAssistantDetails) { assistant in
                NavigationStack {
                    assistantDetailSheet(assistant: assistant)
                }
            }
            .onChange(of: estimatedLineCount) { _, lineCount in
                guard isComposerFocused,
                      !isShowingExpandedComposer,
                      lineCount > 5 else {
                    return
                }

                isShowingExpandedComposer = true
            }
            .task {
                await viewModel.loadAssistantCatalogIfNeeded()
                await viewModel.loadImageCapabilities()
            }
            .onDisappear { voiceInputTask?.cancel() }
    }

    @ViewBuilder
    private var assistantAccessoryRow: some View {
        if let assistant = viewModel.activeAssistant {
            assistantSummaryCard(
                title: viewModel.currentChatId == nil ? "Using assistant" : "Assistant conversation",
                assistant: assistant,
                showsClearAction: viewModel.currentChatId == nil
            )
        } else if viewModel.currentChatId == nil {
            Button {
                isShowingAssistantPicker = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                    Text(requestScope == nil ? "Choose Assistant" : "Assistant")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(uiColor: .secondarySystemFill))
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose Assistant")
        }
    }

    private var computerPicker: some View {
        NavigationStack { ComputersView(services: services, chat: viewModel) }
    }

    private func attachmentMenuButton(isInline: Bool) -> some View {
        ComposerAttachmentMenuButton(
            onPhotoLibrary: {
                isShowingPhotoPicker = true
            },
            onCamera: {
                isShowingCamera = true
            },
            onExpand: { isShowingExpandedComposer = true },
            onChooseAssistant: chooseAssistantInMenu ? { isShowingAssistantPicker = true } : nil,
            onChooseModel: voiceInput == nil && viewModel.canChangeChatModel ? { choosingModel = true } : nil,
            onVideo: voiceInput == nil && viewModel.supportsVideo ? { mediaKind = .video; choosingMedia = true } : nil,
            onAudio: voiceInput == nil && viewModel.supportsAudio ? { mediaKind = .audio; choosingMedia = true } : nil,
            onRecord: voiceInput == nil && viewModel.supportsAudio ? { recordingAudio = true } : nil,
            chat: viewModel,
            onDraftText: allowsTextDraft ? openTextDraft : nil,
            computerName: viewModel.computerName,
            onChooseComputer: voiceInput == nil && !viewModel.isStartingRun ? { choosingComputer = true } : nil
        ) {
            attachmentMenuVisual(isInline: isInline)
        }
        .disabled(isAwaitingApproval)
    }

    private func attachmentMenuVisual(isInline: Bool) -> some View {
        Image(systemName: "plus")
            .font(.system(size: isInline ? 18 : 16, weight: .semibold))
            .frame(width: 44, height: 44)
            .foregroundStyle(isInline ? .secondary : .primary)
            .background {
                if !isInline {
                    Color.clear
                        .gaiaComposerGlass(in: Circle())
                }
            }
    }

    private var composerCapsule: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(alignment: .leading, spacing: 0) {
                if !viewModel.selectedImages.isEmpty {
                    ImageRow(
                        images: $viewModel.selectedImages,
                        thumbnailSize: 92,
                        horizontalPadding: 0,
                        rowHeightPadding: 12
                    )
                        .padding(.leading, shouldUseExternalAttachmentButton ? 12 : 54)
                        .padding(.trailing, 14)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                }

                ZStack(alignment: .topTrailing) {
                    if isAwaitingApproval {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.raised.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.orange)

                            Text("Approve or reject to continue.")
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)

                            Spacer(minLength: 0)
                        }
                        .padding(.leading, shouldUseExternalAttachmentButton ? 14 : 58)
                        .padding(.trailing, 48)
                        .padding(.top, viewModel.selectedImages.isEmpty ? 13 : 10)
                        .padding(.bottom, 12)
                        .frame(minHeight: 44, alignment: .topLeading)
                    } else {
                        TextField("Ask GAIA", text: $viewModel.composerText, axis: .vertical)
                            .accessibilityIdentifier("chat.composer")
                            .focused($isComposerFocused)
                            .lineLimit(1...((typeSize.isAccessibilitySize || verticalSize == .compact) ? 2 : 5))
                            .textInputAutocapitalization(.sentences)
                            .autocorrectionDisabled(false)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .padding(.leading, shouldUseExternalAttachmentButton ? 14 : 58)
                            .padding(.trailing, 104)
                            .padding(.top, viewModel.selectedImages.isEmpty ? 13 : 10)
                            .padding(.bottom, 12)
                            .frame(minHeight: 44, alignment: .topLeading)
                    }

                    if estimatedLineCount >= 3 && !typeSize.isAccessibilitySize && verticalSize != .compact {
                        Button(action: {
                            isShowingExpandedComposer = true
                        }) {
                            Image(systemName: "arrow.down.left.and.arrow.up.right")
                                .font(.system(size: 12, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Expand composer")
                        .padding(.trailing, 4)
                    }
                }
            }
            .background {
                if isAwaitingApproval {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemBackground))
                }
            }
            .gaiaComposerGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))

            HStack(spacing: 0) {
                Button(action: onVoiceCall) {
                    Image(systemName: "headphones")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.gaiaAccentCyan)
                        .frame(width: 34, height: 34)
                        .background(
                            Circle()
                                .fill(Color.gaiaAccentCyan.opacity(0.14))
                        )
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("Voice options")
                .disabled(isAwaitingApproval)

                let primaryActionLabel: LocalizedStringKey = if composerRunId == nil {
                    if viewModel.isStartingRun {
                        "Sending message"
                    } else {
                        "Send message"
                    }
                } else {
                    "Stop response"
                }
                Button(action: handlePrimaryAction) {
                    ZStack {
                        Circle()
                            .fill(primaryButtonBackground)

                        if viewModel.isStartingRun && viewModel.activeRunId == nil {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.white)
                                .scaleEffect(0.7)
                        } else {
                            Image(systemName: composerRunId != nil ? "stop.fill" : "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(primaryButtonForeground)
                        }
                    }
                    .frame(width: 34, height: 34)
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(primaryActionLabel)
                .accessibilityIdentifier(composerRunId == nil ? "chat.composer.send" : "chat.composer.stop")
                .disabled(((composerRunId == nil) && !canSendMessage) || viewModel.isStartingRun || isAwaitingApproval || voiceInputPending)
            }
            .padding(.trailing, 2)
            .padding(.bottom, 2)
        }
    }

    private func assistantSummaryCard(title: String, assistant: Assistant, showsClearAction: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(assistant.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer()

            Text(assistant.model)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(uiColor: .secondarySystemFill))
                )

            Button {
                selectedAssistantDetails = assistant
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if showsClearAction {
                Button {
                    isShowingAssistantPicker = true
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.clearDraftAssistant(defaultModel: settingsManager.selectedModel)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))
        )
    }

    private var assistantPickerSheet: some View {
        List {
            if viewModel.assistantCatalog.isEmpty {
                ContentUnavailableView(
                    "No Assistants Available",
                    systemImage: "person.crop.circle.badge.exclamationmark",
                    description: Text("Create an assistant first, then come back here to use it for a new chat.")
                )
            } else {
                if viewModel.activeAssistant != nil {
                    Button("Use No Assistant") {
                        viewModel.clearDraftAssistant(defaultModel: settingsManager.selectedModel)
                        isShowingAssistantPicker = false
                    }
                }

                ForEach(viewModel.assistantCatalog) { assistant in
                    Button {
                        viewModel.setDraftAssistant(assistant)
                        isShowingAssistantPicker = false
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(assistant.name)
                                    .font(.headline)
                                Spacer()
                                if viewModel.activeAssistant?.id == assistant.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Color.gaiaAccentBlue)
                                }
                            }

                            Text(assistant.model)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            if !assistant.description.isEmpty {
                                Text(assistant.description)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("Details") {
                            selectedAssistantDetails = assistant
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .navigationTitle("Choose Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") {
                    isShowingAssistantPicker = false
                }
            }
        }
    }

    private func assistantDetailSheet(assistant: Assistant) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(assistant.name)
                        .font(.title3.weight(.semibold))

                    if !assistant.description.isEmpty {
                        Text(assistant.description)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Configuration") {
                detailRow(label: "Model", value: assistant.model)
                detailRow(label: "Tools", value: "\(assistant.tools?.count ?? 0)")
            }

            if !assistant.instructions.isEmpty {
                Section("Instructions") {
                    Text(assistant.instructions)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .padding(.vertical, 2)
                }
            }

            if let tools = assistant.tools, !tools.isEmpty {
                Section("Tools") {
                    ForEach(tools, id: \.name) { tool in
                        Text(tool.name)
                    }
                }
            }
        }
        .navigationTitle("Assistant")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            NavigationLink(
                destination: ChatView(
                    viewModel: ChatViewModel(services: services, id: nil),
                    services: services,
                    draftAssistant: assistant
                )
            ) {
                Text("Start Chat")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(uiColor: .secondarySystemFill))
                    )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    selectedAssistantDetails = nil
                }
            }
        }
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private var estimatedLineCount: Int {
        let normalized = composerText.replacingOccurrences(of: "\r\n", with: "\n")
        let components = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        return max(
            1,
            components.reduce(0) { partialResult, line in
                partialResult + max(1, Int(ceil(Double(max(line.count, 1)) / 32.0)))
            }
        )
    }

    private var canSendMessage: Bool {
        guard voiceInput != nil || viewModel.canReplyInTranscript else { return false }
        let issue = voiceInput == nil ? viewModel.mediaIssue : viewModel.voiceAttachmentIssue
        guard !viewModel.isChangingChatModel, !viewModel.isImportingMedia, issue == nil else { return false }
        if let draft = viewModel.paintedDraft {
            guard voiceInput == nil, !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  viewModel.paintedEditors(settings: settingsManager).contains(where: { $0.id == draft.selection.model }) else { return false }
        }
        guard voiceInput != nil || viewModel.computerSelectionIssue == nil else { return false }
        return !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !viewModel.selectedImages.isEmpty || !viewModel.savedImageReferences.isEmpty || !viewModel.mediaAttachments.isEmpty
    }

    private var primaryButtonForeground: Color {
        if composerRunId != nil {
            return .white
        }

        if viewModel.isStartingRun {
            return .white
        }

        return canSendMessage ? Color(uiColor: .systemBackground) : Color.gaiaMutedText
    }

    private var primaryButtonBackground: Color {
        if composerRunId != nil {
            return .red
        }

        if viewModel.isStartingRun {
            return .red
        }

        return canSendMessage ? .primary : Color(uiColor: .tertiarySystemFill)
    }

    private var allowsTextDraft: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && voiceInput == nil && !isAwaitingApproval &&
            !viewModel.isImportingMedia && viewModel.mediaAttachments.isEmpty && viewModel.selectedImages.isEmpty && viewModel.savedImageReferences.isEmpty
    }

    private func openTextDraft() {
        let draft = TextMessageDraft(body: composerText)
        isComposerFocused = false
        if isShowingExpandedComposer {
            draftAfterCollapse = draft
            isShowingExpandedComposer = false
        } else {
            textDraft = draft
        }
    }

    private func handlePrimaryAction() {
        if let voiceInput {
            guard !voiceInputPending, canSendMessage else { return }
            let submitted = composerText
            let images = viewModel.selectedImages
            let saved = viewModel.savedImageReferences
            voiceInputPending = true
            voiceInputTask = Task { @MainActor in
                defer { voiceInputPending = false }
                do {
                    let dataUrls = try images.map(voiceImageDataUrl)
                    let imageURLBytes = dataUrls.reduce(0) { $0 + $1.utf8.count }
                    if let issue = viewModel.attachmentLimits.clipIssue([], imageURLBytes: imageURLBytes) {
                        voiceInputError = issue
                        return
                    }
                    try await voiceInput(submitted.isEmpty ? "Describe these images." : submitted, dataUrls, saved.map(\.mediaId))
                    guard !Task.isCancelled else { return }
                    if composerText == submitted { composerText = "" }
                    viewModel.selectedImages.removeAll { image in images.contains { $0 === image } }
                    saved.forEach(viewModel.removeSavedImage)
                    voiceInputError = nil
                } catch {
                    if !Task.isCancelled { voiceInputError = "Delivery was not confirmed. Check the voice conversation before sending again." }
                }
            }
            return
        }
        if isAwaitingApproval {
            return
        }

        if composerRunId != nil {
            viewModel.cancelActiveRun()
            return
        }

        guard canSendMessage else {
            return
        }

        let submittedText = composerText
        viewModel.sendMessage(
            draftText: submittedText,
            instructions: instructions,
            settings: settingsManager,
            companionConsent: services.voiceService.companion.chatConsent(reduceMotion: reduceMotion),
            answerScope: {
                guard !voiceOnly, voiceInput == nil, let scope = appSession.interactiveAccount,
                      scope == AppConfig.answerScope else { return nil }
                return scope
            },
            requestedAccount: requestedAccount,
            onConsumeDraft: {
                requestedAccount = nil
                if composerText == submittedText { composerText = "" }
            },
            onLocalUserActivity: { activity in
                appSession.recordLocalUserMessage(activity)
            }
        )

    }
}

struct InteractiveReplyToggle: View {
    @Binding var isOn: Bool
    @ObservedObject var chat: ChatViewModel

    var body: some View {
        Toggle(isOn: $isOn) {
            ViewThatFits(in: .horizontal) {
                Label("Interactive", systemImage: isOn ? "checkmark.circle.fill" : "square.stack.3d.up")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .fixedSize()
                Image(systemName: isOn ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                    .font(.body)
            }
            .frame(minWidth: 44, minHeight: 36)
            .foregroundStyle(isOn ? Color.accentColor : Color.primary)
            .background(isOn ? Color.accentColor.opacity(0.15) : Color(uiColor: .secondarySystemFill), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .toggleStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Interactive")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint("Allow charts and controls for the next reply only.")
        .accessibilityIdentifier("chat.composer.interactive")
        .disabled(chat.isStartingRun || chat.activeRunId != nil || chat.pendingApproval != nil ||
                  chat.isRecoveringRun || chat.isChangingChatModel || !chat.delegationPolicyReady)
    }
}

struct VoicePaintedSelectionNotice: View {
    let chat: ChatViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Painted selections are available in text chat. Clear the selection to send the whole image in voice.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Clear selection") { chat.paintedDraft = nil }
                .font(.caption).frame(minHeight: 44)
        }
    }
}
