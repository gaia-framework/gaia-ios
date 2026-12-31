import GaiaSDK
import SwiftUI
import PhotosUI

// Child sheets can cover an inline camera preview without removing the call view.
private struct InlineCallCoverKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    func coversInlineVoiceCall(_ presented: Bool) -> some View {
        // A chat row can also contain a child image or video with its own sheet.
        transformPreference(InlineCallCoverKey.self) { $0 = $0 || presented }
    }
}

private extension EnvironmentValues {
    // The integration download sheet is presented by the app shell above ChatView.
    @Entry var sharingIntegrationDownload = false
}

struct ChatView: View {
    private struct ConversationReadState: Equatable {
        let hasUnread: Bool
        let latestMessageSequence: Int?
        let lastReadMessageSequence: Int?
    }

    @StateObject var viewModel: ChatViewModel
    @State private var answerHistory = AnswerHistory()
    @StateObject private var subagentActivity: SubagentActivityModel
    private struct ChatDesktop: Identifiable, Equatable {
        let id: String
        let parent: String
        var generation: Int?
    }
    @State private var selectedDesktop: ChatDesktop?
    @State private var verifiedDesktops: [ChatDesktop] = []
    private var desktopCandidates: [ChatDesktop] {
        guard let run = viewModel.activeRunId else { return [] }
        var seen = Set<String>()
        return viewModel.messages.filter { !$0.isUser && $0.runId == run }.flatMap(\.content).compactMap { item in
            guard item.type == "tool_invocation", item.status == "completed",
                  ["workspace_run_start", "workspace_gui_run_start"].contains(item.functionName ?? ""),
                  let result = item.displayResult?.objectValue?["value"]?.objectValue,
                  result["status"] == .string("running"), let id = result["runId"]?.stringValue,
                  UUID(uuidString: id) != nil, seen.insert(id).inserted else { return nil }
            return ChatDesktop(id: id, parent: run)
        }
    }
    @State private var selectedSubagentParent: SubagentInspectionSelection?
    @State private var pendingSubagentSelection: SubagentInspectionSelection?
    @State private var activityConversationId: String?
    @StateObject private var conversationRuns: ConversationRunsViewModel
    @State private var isChatVisible = false
    @State private var inspection: InspectRunSelection?
    @State private var inspectionScope: RunAccountScope?
    @State private var conversationInspectionEnabled = false
    @State private var childSheetPresented = false
    @State private var isShowingChatSettings = false
    @State private var showingCode = false
    @State private var showReadAloudVoiceSelection = false
    @State private var pendingReadAloudMessage: ChatMessage?
    @State private var isShowingPhotoPicker = false
    @State private var isShowingCamera = false
    @State private var didHandleCameraLaunch = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var capturedImage: UIImage?
    @State private var showingError = false

    @State private var scrollState = ChatScrollControllerState()
    @State private var historyWindow = ChatHistoryWindow()
    @State private var visibleReceipt: String?
    @State private var followKeyboard = false
    @State private var restoringPage = false
    @State private var retainedAnchor: String?
    @State private var anchorProbe = TranscriptAnchorProbe()
    @State private var initialConversationScrollTask: Task<Void, Never>?
    @State private var scrollToBottomTask: Task<Void, Never>?
    @State private var messageInputHeight: CGFloat = 0
    @StateObject private var inlineVoiceCallManager: VoiceSessionManager
    @ObservedObject private var companion: CompanionCenter
    @State private var companionStarted = Date()
    @State private var companionDismissed = false
    @State private var finishingWork: CompanionWork?
    @State private var expressiveRun: String?
    @State private var inlineVoiceGeneration = UUID()
    @State private var showLiveDetails = false
    @State private var showActivity = false
    @State private var deskSelection: DeskSelection?
    @State private var voiceHistory: VoiceHistorySelection?
    @State private var showCallHistory = false
    @State private var isShowingInlineVoiceCall = false
    @State private var isInlineVoiceCallExpanded = false
    @State private var isShowingInlineVoiceOptions = false
    @State private var isPreparingInlineVoiceCall = false
    @State private var inlineVoiceCallError: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sharingIntegrationDownload) private var sharingIntegrationDownload
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    
    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject private var appSession: AppSessionStore
    
    let services: ServiceBundle
    private let initialConversation: Chat?
    private let sourceMessageID: String?
    private let sourceAnchor: MessagePageAnchor?
    let draftAssistant: Assistant?
    let draftInstructions: String?
    let opensCameraOnAppear: Bool

    init(
        viewModel: ChatViewModel,
        services: ServiceBundle,
        initialConversation: Chat? = nil,
        sourceMessageID: String? = nil,
        sourceAnchor: MessagePageAnchor? = nil,
        draftAssistant: Assistant? = nil,
        draftInstructions: String? = nil,
        opensCameraOnAppear: Bool = false
    ) {
        _viewModel = StateObject(wrappedValue: viewModel)
        _subagentActivity = StateObject(wrappedValue: SubagentActivityModel(service: services.subagentsService))
        _inlineVoiceCallManager = StateObject(wrappedValue: VoiceSessionManager(services: services))
        _companion = ObservedObject(wrappedValue: services.voiceService.companion)
        _conversationRuns = StateObject(wrappedValue: ConversationRunsViewModel(service: services.runsService))
        self.services = services
        self.initialConversation = initialConversation
        self.sourceMessageID = sourceMessageID
        self.sourceAnchor = sourceAnchor
        self.draftAssistant = draftAssistant
        self.draftInstructions = draftInstructions
        self.opensCameraOnAppear = opensCameraOnAppear
    }

    @MainActor
    func convertDataToImage() {
        guard !selectedPhotoItems.isEmpty else { return }
        let items = selectedPhotoItems
        selectedPhotoItems.removeAll()
        Task { await viewModel.importPhotos(items) }
    }

    @MainActor
    func handleCapturedImage() {
        if let image = capturedImage {
            viewModel.addPhotos([image])
            capturedImage = nil
        }
    }
    
    private var navigationContent: some View {
        chatContent
            .navigationDestination(item: $selectedSubagentParent) { selection in
                SubagentOverviewView(activity: subagentActivity, selection: selection, services: services,
                    audioPlaybackAllowed: !inlineVoiceCallManager.isConnected, activeRunId: viewModel.activeRunId,
                    activeDelegatedParent: { viewModel.delegationPolicyReady && viewModel.resolvedDelegationEnabled ? viewModel.activeRunId : nil },
                    parentTaskTitle: { parent in viewModel.messages.first { $0.id == parent.triggerMessageId }?.message })
            }
            .sheet(item: $inspection) { selection in
                RunInspector(selection: selection, client: services.runsService)
                    .presentationSizing(.page)
            }
            .sheet(item: $selectedDesktop) { desktop in
                NavigationStack {
                    WorkspaceDesktopView(service: services.computers, workspaceId: desktop.id, expectedParent: desktop.parent, expectedGeneration: desktop.generation)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { selectedDesktop = nil } } }
                }
            }
            .environment(\.openDeskReview, { id in deskSelection = DeskSelection(id: id) })
            .environment(\.mailTrackingService, services.integrationService)
            .sheet(item: $deskSelection, onDismiss: restoreChatPresence) { selection in
                DeskSheet(service: services.integrationService, selection: selection)
            }
            .navigationBarItems(trailing: chatToolbarButtons)
            .navigationTitle(chatNavigationTitle)
            .toolbarBackground(ProcessInfo.processInfo.isiOSAppOnMac ? .visible : .automatic, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .tabBar)
            .sheet(isPresented: $isShowingChatSettings, onDismiss: {
                if let selection = pendingSubagentSelection {
                    pendingSubagentSelection = nil
                    if selection.conversationId == viewModel.currentChatId {
                        selectedSubagentParent = selection
                    }
                }
                Task { await viewModel.refreshDelegationPolicy() }
            }) {
                chatSettingsSheet
            }
            .sheet(isPresented: $showReadAloudVoiceSelection, onDismiss: {
                defer { pendingReadAloudMessage = nil }
                guard let message = pendingReadAloudMessage,
                      settingsManager.selectedVoice != "Voice 1",
                      settingsManager.selectedVoicePlatform != "All",
                      !inlineVoiceCallManager.isConnected, !isPreparingInlineVoiceCall else { return }
                viewModel.fetchSpeech(for: message.message, voiceName: settingsManager.selectedVoice,
                    platform: settingsManager.selectedVoicePlatform, messageId: message.id)
            }) {
                NavigationStack {
                    VoiceSelectionView(showingVoiceSelection: $showReadAloudVoiceSelection, services: services)
                }
            }
            .photosPicker(
                isPresented: $isShowingPhotoPicker,
                selection: $selectedPhotoItems,
                maxSelectionCount: viewModel.photoPickerLimit,
                matching: .any(of: [.images, .screenshots])
            )
    }

    private var chatContentObscured: Bool {
        inspection != nil || deskSelection != nil || isShowingCamera || isShowingPhotoPicker || isShowingChatSettings ||
        isShowingInlineVoiceOptions || showingCode || showLiveDetails || showCallHistory || sharingIntegrationDownload ||
        showReadAloudVoiceSelection || selectedDesktop != nil || selectedSubagentParent != nil || voiceHistory != nil
    }

    private var cameraPanelObscured: Bool {
        !isShowingInlineVoiceCall || !isInlineVoiceCallExpanded || chatContentObscured
    }

    private var callPresentationContent: some View {
        navigationContent
            .background {
                if let session = inlineVoiceCallManager.liveSession {
                    LiveCameraPresenter(camera: session.camera, manager: inlineVoiceCallManager,
                                        tasks: session.tasks, onEnd: endInlineVoiceCall) {
                        showActivity = true
                        showLiveDetails = true
                    }
                }
            }
            .onPreferenceChange(InlineCallCoverKey.self) { covered in
                childSheetPresented = covered
                if covered { inlineVoiceCallManager.liveSession?.camera.stop() }
            }
            .onChange(of: cameraPanelObscured) { _, hidden in
                if hidden { inlineVoiceCallManager.liveSession?.camera.stop() }
            }
            .sheet(isPresented: $isShowingCamera, onDismiss: handleCapturedImage) {
                CameraPicker(image: $capturedImage)
            }
            .sheet(isPresented: $isShowingInlineVoiceOptions) {
                inlineVoiceOptionsSheet
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showLiveDetails, onDismiss: restoreChatPresence) {
                if let session = inlineVoiceCallManager.liveSession {
                    NavigationStack {
                        LiveCallDetails(session: session, services: services, initialPage: showActivity ? .activity : .conversation)
                            .navigationTitle("Call details")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { showLiveDetails = false }
                                }
                            }
                    }
                    .modifier(GoogleDownloadPresentation(service: services.integrationService))
                }
            }
            .onAppear(perform: handleChatAppear)
            .sheet(item: $voiceHistory, onDismiss: restoreChatPresence) { selection in
                VoiceSessionHistory(selection: selection, services: services)
            }
            .sheet(isPresented: $showCallHistory, onDismiss: restoreChatPresence) {
                if let id = viewModel.currentChatId { VoiceConversationHistory(conversationId: id, services: services).id(id) }
            }
    }

    private var conversationContent: some View {
        callPresentationContent
            .onChange(of: inlineVoiceCallManager.liveState.connection) { _, connection in
                if inlineVoiceCallManager.usesLive, connection == .closing || connection == .closed {
                    inlineVoiceGeneration = UUID()
                    isPreparingInlineVoiceCall = false
                    inlineVoiceCallError = nil
                    viewModel.resetRealtimeSessionState()
                    withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
                        isInlineVoiceCallExpanded = false
                        isShowingInlineVoiceCall = false
                    }
                }
                if connection == .closed || connection == .failed {
                    viewModel.fetchMessages(showLoadingOverlay: false)
                }
            }
            .task(id: desktopCandidates) { await refreshChatDesktops(desktopCandidates) }
            .task(id: viewModel.currentChatId) { await viewModel.refreshComputerSelection() }
            .onChange(of: viewModel.currentChatId) { _, conversationId in
                handleConversationIdChange(conversationId)
            }
            .onChange(of: currentConversationAssistantId) { _, assistantId in
                Task {
                    await viewModel.syncAssistantContext(conversationAssistantId: assistantId)
                }
            }
            .onChange(of: currentConversation.map(ChatViewModel.ConversationModelSnapshot.init)) { _, snapshot in
                if let snapshot { viewModel.observeConversationModel(snapshot) }
            }
    }

    private var messagePreferencesContent: some View {
        conversationContent
            .onChange(of: settingsManager.showIntermediateMessages) { _, isEnabled in
                viewModel.setShowIntermediateMessages(isEnabled)
            }
            .onChange(of: settingsManager.showReasoningText) { _, isEnabled in
                viewModel.setShowReasoningText(isEnabled)
            }
            .onChange(of: settingsManager.showToolInvocations) { _, isEnabled in
                viewModel.setShowToolInvocations(isEnabled)
            }
            .onChange(of: settingsManager.showRunStatusAndDuration) { _, _ in
                updateRunStatusObservation()
            }
    }

    private var companionLifecycleContent: some View {
        messagePreferencesContent
            .onChange(of: viewModel.isStartingRun) { _, starting in
                if starting {
                    companionStarted = Date()
                    companionDismissed = false
                    finishingWork = nil
                    expressiveRun = nil
                }
            }
            .onChange(of: viewModel.latestSubmittedRunId) { _, id in
                if hasSubmissionConsent, !companionDismissed, isChatVisible, scenePhase == .active { expressiveRun = id }
            }
            .onChange(of: hasSubmissionConsent) { _, enabled in
                if !enabled { expressiveRun = nil }
            }
            .onChange(of: viewModel.activeRunId) { previous, run in
                handleActiveRunChange(previous: previous, current: run)
            }
            .task(id: finishingWork?.id) {
                guard finishingWork != nil else { return }
                try? await Task.sleep(for: .milliseconds(1200))
                if !Task.isCancelled { finishingWork = nil }
            }
    }

    private func handleActiveRunChange(previous: String?, current: String?) {
        if current == nil, let previous, let chat = viewModel.currentChatId,
           viewModel.settledRunStatuses[previous] == .completed,
           companion.prefs.showsChat, !companionDismissed {
            finishingWork = CompanionWork(id: previous, conversation: chat, activity: .completed)
        }
        if selectedDesktop?.parent != current { selectedDesktop = nil }
        updateRunStatusObservation()
    }

    private var canMeasureChat: Bool {
        isChatVisible && scenePhase == .active && !chatContentObscured && !childSheetPresented
            && !showingError && inlineVoiceCallManager.liveSession?.camera.coversCall != true
    }

    private var inspectedChat: some View {
        companionLifecycleContent
            .task {
                let scope = RunAccountScope()
                let reporter = services.runsService.experienceReporter
                viewModel.runExperience.attach(reporter)
                let enabled = await reporter.discover()
                guard scope.current, !Task.isCancelled else { return }
                inspectionScope = enabled ? scope : nil
                conversationInspectionEnabled = enabled && reporter.conversationInspectionEnabled
            }
            .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in
                viewModel.clearTranscript()
                inspection = nil
                inspectionScope = nil
                conversationInspectionEnabled = false
                viewModel.runExperience.showing(false)
                services.runsService.experienceReporter.reset()
            }
            .onChange(of: canMeasureChat, initial: true) { _, visible in
                viewModel.runExperience.showing(visible)
            }
    }

    private var workerDiscoveryScope: SubagentDiscoveryScope {
        SubagentDiscoveryScope(conversationId: viewModel.currentChatId, activeRunId: viewModel.activeRunId,
                               includeTeamParent: viewModel.delegationPolicyReady && viewModel.resolvedDelegation?.usesTeam == true)
    }

    private var lifecycleContent: some View {
        inspectedChat
            .onChange(of: appSession.conversations.contains { $0.id == viewModel.currentChatId }) { wasPresent, isPresent in
                if wasPresent && !isPresent && appSession.areConversationSummariesHydrated {
                    viewModel.clearTranscript()
                }
            }
            .onChange(of: shouldReportVisibleMessage) { _, eligible in
                if eligible { markConversationReadIfNeeded() }
            }
            .onChange(of: visibleReceipt) { _, _ in markConversationReadIfNeeded() }
            .onChange(of: viewModel.settledRunStatuses) { _, _ in
                updateRunStatusObservation()
            }
            .onDisappear(perform: handleChatDisappear)
            .task(id: workerDiscoveryScope) {
                if activityConversationId != viewModel.currentChatId {
                    subagentActivity.reset()
                    activityConversationId = viewModel.currentChatId
                    selectedSubagentParent = nil
                }
                await subagentActivity.observe(scope: workerDiscoveryScope)
            }
    }

    var body: some View {
        lifecycleContent
            .onChange(of: viewModel.latestLoadedPersistedSequence) { _, _ in
                markConversationReadIfNeeded()
                updateRunStatusObservation()
            }
            .onChange(of: currentConversationReadState) { _, _ in
                markConversationReadIfNeeded()
            }
            .onChange(of: scrollState.isNearBottom) { _, near in
                if near && scrollState.hasPerformedInitialConversationScroll {
                    handleConversationLatestSequenceChange(currentConversationLatestSequence)
                }
            }
            .onChange(of: currentConversationLatestSequence) { _, latestSequence in
                handleConversationLatestSequenceChange(latestSequence)
            }
            .onChange(of: viewModel.errorMessage) { _, newValue in
                showingError = (newValue?.isEmpty == false)
            }
            .onChange(of: selectedPhotoItems) { _, _ in
                convertDataToImage()
            }
            .onChange(of: scenePhase) { _, newPhase in
                updateRunStatusObservation()
                guard newPhase == .active else {
                    return
                }

                viewModel.refreshPendingRunStateIfNeeded()
            }
            .simultaneousGesture(chatDismissKeyboardGesture)
            .alert("Chat Error", isPresented: $showingError, actions: {
                Button("OK", role: .cancel) {
                    viewModel.errorMessage = nil
                }
            }, message: {
                Text(viewModel.errorMessage ?? "An unknown chat error occurred.")
            })
    }

    private var chatContent: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            
            VStack {
                if viewModel.isPlayingAudio || AudioService.shared.isPaused {
                    AudioPlayerView(audioService: AudioService.shared, isPlaying: $viewModel.isPlayingAudio)
                        .gaiaReadableContent()
                        .transition(.move(edge: .top))
                }

                ScrollViewReader { proxy in
                    messageScrollView(proxy: proxy)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            messageInputInset(proxy: proxy)
                        }
                        .overlay(alignment: .bottom) {
                            scrollToBottomButtonOverlay(proxy: proxy)
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                            followKeyboard = scrollState.isNearBottom && !viewModel.browsingHistory
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                            guard followKeyboard, !viewModel.browsingHistory, !restoringPage, canMeasureChat else { return }
                            followKeyboard = false
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                        .onPreferenceChange(MessageInputHeightPreferenceKey.self) { height in
                            guard height > 0,
                                  abs(messageInputHeight - height) > 0.5 else {
                                return
                            }

                            messageInputHeight = height

                            guard !viewModel.messages.isEmpty else {
                                return
                            }

                            if !scrollState.hasPerformedInitialConversationScroll {
                                scheduleInitialConversationScrollToBottom(proxy: proxy)
                            } else if !viewModel.browsingHistory && (scrollState.shouldAutoFollowStreaming || scrollState.isNearBottom) {
                                scrollToBottom(proxy: proxy, animated: false)
                            }
                        }
                }
            }
            
            // History can finish loading before its initial scroll position is ready.
            // Keep feedback visible until the hidden message list can be revealed.
            if viewModel.isLoading || shouldHideScrollContentForInitialPositioning {
                LoadingOverlay()
            }

            if isShowingInlineVoiceCall {
                VStack(spacing: 6) {
                    if inlineVoiceCallManager.usesLive, let session = inlineVoiceCallManager.liveSession {
                        LiveCallDetailsEntry(tasks: session.tasks) {
                            showActivity = session.tasks.needsAttention
                            showLiveDetails = true
                        }.frame(maxWidth: 560)
                    }
                    inlineVoiceCallPanel
                }
                    .padding(.horizontal, 16)
                    .padding(.top, inlineVoiceCallOverlayTopPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(20)
            }
        }
    }

    @ViewBuilder
    private var chatSettingsSheet: some View {
        if viewModel.currentChatId == nil {
            NavigationStack {
                Form {
                    ChatModelSettingsSection(chat: viewModel)
                    DraftMemorySettings(service: services.memoryService, fresh: $viewModel.draftFresh,
                                        selection: $viewModel.draftWorkUpdates)
                    Section {
                        if viewModel.draftAssistant == nil {
                            AgentTeamSettings(services: services, value: $viewModel.draftDelegation)
                        } else {
                            Text("New assistant chats use the assistant’s saved delegation setting.")
                        }
                    } header: {
                        Text("Delegation")
                    } footer: {
                        Text("Let GAIA delegate parts of a task to workers you can inspect and manage.")
                    }
                }
                .gaiaReadableListContent()
                .navigationTitle("New chat settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isShowingChatSettings = false }
                    }
                }
            }
        } else {
            ChatSettingsView(
                chat: viewModel,
                viewModel: ChatSettingsViewModel(
                    services: services,
                    chatId: viewModel.currentChatId,
                    initialChat: currentConversation,
                    initialAssistant: viewModel.activeAssistant
                ),
                services: services,
                openSubagents: {
                    guard let conversationId = viewModel.currentChatId else { return }
                    pendingSubagentSelection = SubagentInspectionSelection(conversationId: conversationId)
                    isShowingChatSettings = false
                }
            )
        }
    }

    private var chatDesktops: [ChatDesktop] {
        verifiedDesktops.filter { $0.parent == viewModel.activeRunId }
    }

    private func refreshChatDesktops(_ candidates: [ChatDesktop]) async {
        verifiedDesktops = []
        guard !candidates.isEmpty else { return }
        let service = services.computers
        while !Task.isCancelled {
            var available = [ChatDesktop]()
            for candidate in candidates {
                guard !Task.isCancelled, !service.authorizationLost else { return }
                if let binding = try? await service.desktopBinding(workspace: candidate.id, viewId: UUID().uuidString,
                                                                    parent: candidate.parent, generation: nil) {
                    available.append(ChatDesktop(id: candidate.id, parent: candidate.parent, generation: binding.generation))
                }
            }
            guard !Task.isCancelled, !service.authorizationLost, desktopCandidates == candidates else { return }
            verifiedDesktops = available
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
    }

    private var chatToolbarButtons: some View {
        HStack(spacing: 8) {
            Button { showCallHistory = true } label: { Image(systemName: "clock.arrow.circlepath") }
                .accessibilityLabel("Call history")
                .disabled(viewModel.currentChatId == nil || isShowingInlineVoiceCall)
            Button(action: {
                presentVoiceOptions()
            }) {
                Image(systemName: "headphones")
            }
            .accessibilityLabel("Voice options")

            Menu {
                if viewModel.allowsChatCode && draftAssistant == nil {
                    Button("Coding tasks", systemImage: "chevron.left.forwardslash.chevron.right") {
                        showingCode = true
                    }
                    .accessibilityIdentifier("chat.code.options")
                }
                Button("Desk · People, mail and files", systemImage: "tray.full") {
                    deskSelection = DeskSelection()
                }
                .accessibilityIdentifier("desk.chat")
                ForEach(Array(chatDesktops.enumerated()), id: \.element.id) { index, desktop in
                    Button(chatDesktops.count == 1 ? "Open desktop" : "Open desktop \(index + 1)", systemImage: "desktopcomputer") { selectedDesktop = desktop }
                }
                if let conversationId = viewModel.currentChatId {
                    Button {
                        selectedSubagentParent = SubagentInspectionSelection(conversationId: conversationId)
                    } label: {
                        Label(subagentActivity.activities.contains(where: { $0.teamMode })
                              ? "Teams and subagents" : "Subagents", systemImage: "person.2")
                    }
                    .accessibilityIdentifier("subagents.open.conversation")
                    if conversationInspectionEnabled {
                        Button("Inspect conversation", systemImage: "chart.bar.xaxis") {
                            guard inspectionScope?.current == true, conversationId == viewModel.currentChatId else { return }
                            inspection = InspectRunSelection(id: conversationId, isConversation: true)
                        }
                        .accessibilityIdentifier("chat.conversation.inspect")
                    }
                }
                Button {
                    isShowingChatSettings = true
                } label: {
                    Label("Chat settings", systemImage: "info.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Conversation options")
        }
    }

    private var chatNavigationTitle: String {
        if let currentConversation, !currentConversation.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return appSession.displayTitle(for: currentConversation).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return viewModel.activeAssistant?.name ?? (viewModel.currentChatId == nil ? "New chat" : "Conversation")
    }

    private var emptyChatGuidance: some View {
        VStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.title)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text("Ask GAIA anything")
                .font(.title2.weight(.semibold))
            Text("Start with a question, add a photo, or talk with GAIA.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, typeSize.isAccessibilitySize ? 0 : 32)
    }

    private var chatDismissKeyboardGesture: some Gesture {
        DragGesture(minimumDistance: 12)
            .onEnded { value in
                let isDownwardSwipe = value.translation.height > 28
                let isMostlyVertical = abs(value.translation.height) > abs(value.translation.width)

                if isDownwardSwipe && isMostlyVertical {
                    dismissKeyboard()
                }
            }
    }

    // A chat launched through Desk, including from live or saved calls, can take
    // over presence without the presenting chat receiving another onAppear.
    private func restoreChatPresence() {
        guard isChatVisible, appSession.services?.integrationService === services.integrationService else { return }
        appSession.restoreActiveConversationIfVacant(viewModel.currentChatId)
    }

    private func handleChatAppear() {
        guard !isChatVisible else { return }
        companion.remove(conversation: viewModel.currentChatId)
        if companion.resumeInline(inlineVoiceCallManager) {
            isShowingInlineVoiceCall = true
            isInlineVoiceCallExpanded = false
        }
        isChatVisible = true
        viewModel.runExperience.showing(canMeasureChat)
        updateRunStatusObservation()
        historyWindow.synchronize(with: displayMessages.map(\.id))
        viewModel.resumeChatObservation()
        viewModel.setShowIntermediateMessages(settingsManager.showIntermediateMessages)
        viewModel.setShowReasoningText(settingsManager.showReasoningText)
        viewModel.setShowToolInvocations(settingsManager.showToolInvocations)
        viewModel.setDraftAssistant(draftAssistant)
        viewModel.loadIfNeeded(summary: currentConversation, around: sourceMessageID, sourceAnchor: sourceAnchor)
        viewModel.refreshPendingRunStateIfNeeded()
        if let currentConversation {
            viewModel.observeConversationModel(.init(currentConversation))
        } else {
            viewModel.setDraftModelIfNeeded(settingsManager.selectedModel)
        }
        appSession.setActiveConversation(viewModel.currentChatId)

        Task {
            await viewModel.loadAssistantCatalogIfNeeded()
            await viewModel.syncAssistantContext(conversationAssistantId: currentConversationAssistantId)
            await viewModel.refreshDelegationPolicy()
        }

        if opensCameraOnAppear && !didHandleCameraLaunch {
            didHandleCameraLaunch = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                isShowingCamera = true
            }
        }
    }

    private func handleConversationIdChange(_ conversationId: String?) {
        inspection = nil
        updateRunStatusObservation()
        resetScrollStateForConversationChange()

        appSession.setActiveConversation(conversationId)

        Task {
            await viewModel.syncAssistantContext(conversationAssistantId: currentConversationAssistantId)
        }
    }

    private func handleChatDisappear() {
        // Presenting the camera covers this chat without leaving its call.
        guard inlineVoiceCallManager.liveSession?.camera.coversCall != true else { return }
        isChatVisible = false
        viewModel.runExperience.showing(false)
        conversationRuns.suspend()
        guard inspection == nil else { return }
        // Hidden Run metadata stops even when same-chat inspection preserves the call owner.
        guard !ChatInspectionNavigation.preservesCall(liveDetails: showLiveDetails, subagentParent: selectedSubagentParent?.conversationId) else { return }
        if companion.prefs.tracksWork, !companionDismissed,
           let id = viewModel.activeRunId, let conversation = viewModel.currentChatId,
           !runStatusContext.isSettled(id), viewModel.cancellingRunId != id {
            companion.follow(.background(id: id, conversation: conversation,
                approval: viewModel.pendingApproval?.status == .pending, pause: viewModel.executionPause))
        }
        expressiveRun = nil
        finishingWork = nil
        viewModel.stopReadAloud()
        viewModel.suspendChatObservation()
        viewModel.resetRealtimeSessionState()
        inlineVoiceGeneration = UUID()
        if companion.prefs.enabled && inlineVoiceCallManager.showsCompanion &&
            inlineVoiceCallManager.canMinimize {
            companion.minimize(inlineVoiceCallManager)
            isShowingInlineVoiceCall = false
        } else if companion.call !== inlineVoiceCallManager {
            inlineVoiceCallManager.dispose()
        }

        initialConversationScrollTask?.cancel()
        initialConversationScrollTask = nil

        scrollToBottomTask?.cancel()
        scrollToBottomTask = nil

        if appSession.activeConversationId == viewModel.currentChatId {
            appSession.setActiveConversation(nil)
        }
    }

    private func handleConversationLatestSequenceChange(_ latestSequence: Int?) {
        guard let latestSequence,
              !viewModel.browsingHistory, scrollState.isNearBottom,
              !(isShowingInlineVoiceCall || inlineVoiceCallManager.isConnected || inlineVoiceCallManager.isSessionCreated || isPreparingInlineVoiceCall),
              !viewModel.hasLivePendingAssistantMessage,
              latestSequence > (viewModel.latestLoadedPersistedSequence ?? 0) else {
            return
        }

        viewModel.fetchMessages(showLoadingOverlay: false)
    }

    private var currentConversationLatestSequence: Int? {
        currentConversation?.latestMessageSequence
    }

    private var bottomScrollAnchorId: String {
        "chat-bottom-anchor"
    }

    private var hideScrollToBottomButtonDistance: CGFloat {
        28
    }

    private var showScrollToBottomButtonDistance: CGFloat {
        96
    }

    private var scrollToBottomAnimationDuration: Double {
        0.38
    }

    private var scrollToBottomButtonBottomPadding: CGFloat {
        max(messageInputHeight, 56) + 10
    }

    private var messageListBottomPadding: CGFloat {
        viewModel.pendingApproval != nil ? 136 : 8
    }

    private var inlineVoiceCallOverlayTopPadding: CGFloat {
        viewModel.isPlayingAudio || AudioService.shared.isPaused ? 70 : 6
    }

    private var isInitialConversationContentReady: Bool {
        !viewModel.isLoading && !viewModel.isRestoringInitialRun
    }

    private var shouldHideScrollContentForInitialPositioning: Bool {
        !scrollState.hasPerformedInitialConversationScroll &&
            (!isInitialConversationContentReady || !viewModel.messages.isEmpty)
    }

    private var initialBottomCorrectionTrigger: String {
        let conversationId = viewModel.currentChatId ?? "draft"
        let approvalId = viewModel.pendingApproval?.approvalRequestId ?? "none"
        let inputHeight = Int(messageInputHeight.rounded())
        return "\(conversationId)|\(viewModel.messages.count)|\(approvalId)|\(inputHeight)"
    }

    private var displayMessages: [ChatMessage] {
        viewModel.messages.filter { !$0.isEmptySettledRunRow }
    }

    private func updateRunStatusObservation() {
        guard isChatVisible, scenePhase == .active, settingsManager.showRunStatusAndDuration else {
            conversationRuns.suspend()
            return
        }
        conversationRuns.observe(conversationId: viewModel.currentChatId, activeRunId: viewModel.activeRunId,
                                 settledRunStatuses: viewModel.settledRunStatuses,
                                 latestMessageSequence: viewModel.latestLoadedPersistedSequence)
    }

    private var runStatusContext: RunStatusContext {
        RunStatusContext(cancellingRunId: viewModel.cancellingRunId,
                         approvalRunId: viewModel.pendingApproval != nil ? viewModel.activeRunId : nil,
                         reconnectingRunId: viewModel.recoveryRunId ?? (viewModel.isRecoveringRun ? viewModel.activeRunId : nil),
                         settledRunStatuses: viewModel.settledRunStatuses)
    }

    private var hasSubmissionConsent: Bool {
        guard let consent = viewModel.submittedCompanionConsent else { return false }
        return companion.chatConsent(reduceMotion: accessibilityReduceMotion) == consent
    }

    private var companionWork: CompanionWork? {
        guard companion.canPresentChat, !isPreparingInlineVoiceCall,
              viewModel.executionPause == nil || viewModel.pendingApproval != nil else { return nil }
        if let id = viewModel.activeRunId, let conversation = viewModel.currentChatId {
            guard runStatusContext.cancellingRunId != id, runStatusContext.reconnectingRunId != id else { return nil }
            let tool = viewModel.messages.last(where: { $0.runId == id && !$0.isUser })?.content
                .contains { $0.type == "tool_invocation" && $0.status == "running" } == true
            let activity: CompanionDirection.Activity = if viewModel.pendingApproval?.status == .pending {
                .approval
            } else if tool { .tool } else { .working }
            return CompanionWork(id: id, conversation: conversation,
                                 activity: activity)
        }
        if viewModel.isStartingRun {
            return CompanionWork(id: "", conversation: viewModel.currentChatId ?? "", activity: .working)
        }
        return finishingWork
    }

    private func companionRow(_ work: CompanionWork) -> some View {
        let run = conversationRuns.runs.first { $0.id == work.id }
        let storedStart = RunStatusPresentation.timestamp(run?.createdAt)
        let start = storedStart ?? (work.id.isEmpty || viewModel.latestSubmittedRunId == work.id ? companionStarted : nil)
        return CompanionProgress(center: companion, work: work, expressive: work.id == expressiveRun && hasSubmissionConsent,
                          started: start ?? companionStarted, showTime: settingsManager.showRunStatusAndDuration && start != nil) {
            companionDismissed = true
        }
        .padding(.horizontal, 10)
        .transition(.opacity)
    }

    private func inspectAction(_ id: String?) -> (() -> Void)? {
        guard inspectionScope != nil, let id, !id.isEmpty else { return nil }
        return {
            guard inspectionScope?.current == true else { return }
            inspection = InspectRunSelection(id: id)
        }
    }

    private func runRow(_ run: RunDTO) -> some View {
        HStack(spacing: 8) {
            RunStatusRow(run: run, context: runStatusContext)
            if let action = inspectAction(run.id) {
                Button("Inspect run", systemImage: "chart.bar.xaxis", action: action)
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("chat.run.inspect")
            }
        }
    }

    private func messageList(proxy: ScrollViewProxy) -> some View {
        let messages = displayMessages
        let startIndex = historyWindow.startIndex(in: messages.map(\.id))
        let work = companionDismissed ? nil : companionWork
        let workRowID = work.flatMap { work in
            messages.dropFirst(startIndex).first {
                !$0.isUser && !$0.isVoiceMessage && (work.id.isEmpty ? $0.isPending : $0.runId == work.id)
            }?.id
        }
        let visibleIds = Set(messages.dropFirst(startIndex).map(\.id))
        let lastPersisted = messages.last { $0.backendMessageId != nil && $0.sequence != nil && !$0.isPending }
        let answers = answerHistory.index(messages.dropFirst(startIndex))
        let anchors = RunStatusAnchors(messages: viewModel.messages, runs: conversationRuns.runs) { message in
            visibleIds.contains(message.id) && ChatContentVisibility.isVisible(message,
                intermediate: settingsManager.showIntermediateMessages, reasoning: settingsManager.showReasoningText,
                tools: settingsManager.showToolInvocations)
        }
        // Eager layout avoids a LazyVStack remeasurement loop as saved images resolve.
        // Reveal older history in batches so opening a long chat does not render every row.
        return VStack(spacing: 10) {
            if startIndex > 0 || viewModel.transcript.olderCursor != nil {
                Button("Show earlier messages") {
                    revealPage(older: true, local: startIndex > 0, proxy: proxy)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.loadingPage || restoringPage)
                .padding(.vertical, 8)
            }
            ForEach(Array(messages.enumerated().dropFirst(startIndex)), id: \.element.id) { index, message in
                VStack(alignment: .leading, spacing: 4) {
                    if let work, workRowID == message.id { companionRow(work) }
                    if settingsManager.showRunStatusAndDuration, let run = anchors.rows[message.id], run.id != work?.id {
                        runRow(run)
                            .padding(.horizontal, 10)
                    }
                    if message.id == sourceMessageID && viewModel.browsingHistory {
                        Label("Source message", systemImage: "link").font(.subheadline.bold())
                            .foregroundStyle(.tint)
                            .accessibilityIdentifier("identity.source." + message.id)
                    }
                    chatRowView(for: message, run: anchors.rows[message.id], answers: answers[message.id], proxy: proxy)
                        .environment(\.companionShowsProgress, workRowID == message.id)
                    if let conversationID = viewModel.currentChatId, !message.isUser,
                       currentConversation?.fresh != true, viewModel.draftFresh != true,
                       let references = message.conversationSources, !references.isEmpty,
                       let answerID = message.backendMessageId {
                        ConversationReferences(references: references, conversationID: conversationID,
                                               answerID: answerID, services: services)
                            .padding(.horizontal, 10)
                    }
                    if message.isUser, settingsManager.showRunStatusAndDuration, inspectionScope != nil {
                        let trigger = message.backendMessageId ?? message.id
                        ForEach(anchors.withoutReply[trigger] ?? []) { run in
                            runRow(run).padding(.horizontal, 10)
                        }
                    }
                }
                    .frame(maxWidth: .infinity)
                    .background {
                        if index == startIndex || index == messages.count - 1 || message.id == retainedAnchor {
                            TranscriptAnchorRow(id: message.id, probe: anchorProbe)
                        }
                        if message.id == lastPersisted?.id, let sequence = message.sequence {
                            let receipt = message.id + ":" + String(sequence)
                            Color.clear.onScrollVisibilityChange(threshold: 0.01) { visible in
                                if visible { visibleReceipt = receipt }
                                else if visibleReceipt == receipt { visibleReceipt = nil }
                            }.id(receipt)
                        }
                    }
                    // Keep row heights intrinsic when approval cards and Dynamic Type reflow.
                    .fixedSize(horizontal: false, vertical: true)
                    // Separate the reply from the user bubble without changing spacing inside a reply.
                    .padding(.top, index > startIndex && messages[index - 1].isUser && !message.isUser ? 14 : 0)
            }
            if viewModel.transcript.newerCursor != nil {
                Button("Show newer messages") { revealPage(older: false, local: false, proxy: proxy) }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.loadingPage || restoringPage)
                    .padding(.vertical, 8)
            }
            ForEach(subagentActivity.activities.filter { $0.parent.resultMessageId == nil || !messages.map(\.id).contains($0.parent.resultMessageId!) }) { activity in
                SubagentActivityLink(activity: subagentActivity, parentRunId: activity.id,
                    open: { selectedSubagentParent = SubagentInspectionSelection(conversationId: activity.parent.conversationId, parentRunId: activity.id) })
            }

            if let work, workRowID == nil { companionRow(work) }
            if settingsManager.showRunStatusAndDuration {
                ForEach(anchors.unanchored.filter { $0.id != work?.id }) { run in
                    runRow(run)
                        .padding(.horizontal, 10)
                }
            }

            if let pause = viewModel.executionPause {
                VStack(alignment: .leading, spacing: 4) {
                    Label(pause.title, systemImage: "pause.circle").font(.subheadline.weight(.semibold))
                    Text(pause.message).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .accessibilityIdentifier("run.execution.pause")
            }

            if let runId = viewModel.recoveryRunId {
                HStack(spacing: 12) {
                    Text(viewModel.runRecoveryLabel)
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Button {
                        viewModel.retryRunRecovery(runId: runId)
                    } label: {
                        Label("Recover run", systemImage: "arrow.clockwise")
                    }
                    .disabled(viewModel.isRecoveringRun)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            Color.clear
                .frame(height: 1)
                .id(bottomScrollAnchorId)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, messageListBottomPadding)
    }

    private func messageInputInset(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 8) {
            // Reserve space for the history action so it cannot cover a line
            // of text or a tool approval while reading an earlier exchange.
            if showsHistoryAction {
                historyAction(proxy: proxy)
            }
            if viewModel.allowsChatCode && draftAssistant == nil {
                ChatCodeView(chat: viewModel, services: services, showingOptions: $showingCode,
                             authority: OAuthCredentialState.shared.currentAuthority)
                    .id(ChatCodeScope(authority: OAuthCredentialState.shared.currentAuthority, origin: viewModel.currentChatId))
            }
            if let error = viewModel.delegationPolicyError {
                Text(error).font(.footnote).foregroundStyle(.red)
                Button("Refresh setting") { Task { await viewModel.refreshDelegationPolicy() } }
            }
            MessageInput(
                viewModel: viewModel,
                isShowingPhotoPicker: $isShowingPhotoPicker,
                isShowingCamera: $isShowingCamera,
                services: services,
                instructions: resolvedInstructions,
                onVoiceCall: {
                    presentVoiceOptions()
                },
                voiceInput: liveComposerInput,
                voiceOnly: inlineVoiceCallManager.usesLive && inlineVoiceCallManager.isConnected &&
                    !inlineVoiceCallManager.isDisconnecting && !inlineVoiceCallManager.liveState.textContext,
                onPresentSheet: { inlineVoiceCallManager.liveSession?.camera.stop() }
            )
            .disabled(!viewModel.delegationPolicyReady)
        }
        .gaiaReadableContent()
        .padding(.top, 8)
        // The timeline scrolls behind the inset. Its text must never bleed
        // through review settings, upload progress or draft warnings.
        .background(Color(uiColor: .systemBackground))
        .background {
            GeometryReader { geometry in
                Color.clear
                    .preference(
                        key: MessageInputHeightPreferenceKey.self,
                        value: geometry.size.height
                    )
            }
        }
    }

    @ViewBuilder
    private func messageScrollView(proxy: ScrollViewProxy) -> some View {
        let rawScrollView = ScrollView {
            VStack(spacing: 0) {
                if displayMessages.isEmpty && viewModel.attachmentCount == 0 && !viewModel.isLoading &&
                    viewModel.recoveryRunId == nil && !isShowingInlineVoiceCall {
                    emptyChatGuidance
                }
                if let sourceMessageID, viewModel.browsingHistory, isInitialConversationContentReady,
                   !displayMessages.contains(where: { $0.id == sourceMessageID }) {
                    Label("This source message is no longer available in the conversation.", systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                messageList(proxy: proxy)
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .gaiaReadableContent()

                InitialBottomScrollCorrector(
                    isActive: sourceMessageID == nil && isInitialConversationContentReady &&
                        shouldHideScrollContentForInitialPositioning && messageInputHeight > 0,
                    trigger: initialBottomCorrectionTrigger,
                    onSettledAtBottom: {
                        completeInitialConversationScroll()
                    }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .opacity(shouldHideScrollContentForInitialPositioning ? 0 : 1)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                dismissKeyboard()
            }
        )
        .task {
            guard !scrollState.hasPerformedInitialConversationScroll,
                  !viewModel.messages.isEmpty else {
                return
            }

            scheduleInitialConversationScrollToBottom(proxy: proxy)
        }
        .onChange(of: isInitialConversationContentReady) { _, isReady in
            if isReady {
                scheduleInitialConversationScrollToBottom(proxy: proxy)
            }
        }
        .onChange(of: viewModel.latestLoadedPersistedSequence) { _, loadedSequence in
            guard loadedSequence != nil,
                                    !scrollState.hasPerformedInitialConversationScroll,
                  !viewModel.messages.isEmpty else {
                return
            }

            scheduleInitialConversationScrollToBottom(proxy: proxy)
        }
        .onChange(of: viewModel.messages) { _, _ in
            historyWindow.synchronize(with: displayMessages.map(\.id))
            if !scrollState.hasPerformedInitialConversationScroll {
                scheduleInitialConversationScrollToBottom(proxy: proxy)
                return
            }

            if restoringPage || viewModel.browsingHistory { return }
            if scrollState.shouldAutoFollowStreaming || scrollState.isNearBottom {
                scrollToBottom(proxy: proxy, animated: false)
            } else {
                setScrollToBottomButtonVisible(true)
            }
        }
        .onChange(of: viewModel.pendingApproval?.approvalRequestId) { _, approvalRequestId in
            guard approvalRequestId != nil else {
                return
            }

            if !scrollState.hasPerformedInitialConversationScroll {
                scheduleInitialConversationScrollToBottom(proxy: proxy)
                return
            }

            if scrollState.shouldAutoFollowStreaming || scrollState.isNearBottom {
                scrollToBottom(proxy: proxy, animated: true)
            } else {
                setScrollToBottomButtonVisible(true)
            }
        }

        if #available(iOS 18.0, *) {
            bottomAnchoredScrollView(rawScrollView)
                .onScrollGeometryChange(for: ChatScrollViewportState.self) { geometry in
                    let visibleMaxY = geometry.visibleRect.maxY
                    let rawDistanceFromBottom = geometry.contentSize.height - visibleMaxY
                    let distanceFromBottom = max(0, rawDistanceFromBottom)
                    let nearBottom = rawDistanceFromBottom <= hideScrollToBottomButtonDistance

                    return ChatScrollViewportState(
                        offsetY: geometry.contentOffset.y,
                        distanceFromBottom: distanceFromBottom,
                        isNearBottom: nearBottom
                    )
                } action: { oldState, newState in
                    updateScrollState(oldState: oldState, newState: newState)
                }
                .onScrollPhaseChange { _, newPhase in
                    handleScrollPhaseChange(newPhase)
                }
        } else {
            bottomAnchoredScrollView(rawScrollView)
        }
    }

    @ViewBuilder
    private func bottomAnchoredScrollView<Content: View>(_ content: Content) -> some View {
        content
            .defaultScrollAnchor(.bottom, for: .initialOffset)
    }

    private func updateScrollState(oldState: ChatScrollViewportState, newState: ChatScrollViewportState) {
        let controllerStateChange = scrollState.updateViewport(
            oldState: oldState,
            newState: newState,
            hideScrollToBottomButtonDistance: hideScrollToBottomButtonDistance,
            showScrollToBottomButtonDistance: showScrollToBottomButtonDistance
        )
        deferScrollControllerStateChange(controllerStateChange)
    }

    @available(iOS 18.0, *)
    private func handleScrollPhaseChange(_ newPhase: ScrollPhase) {
        if newPhase == .tracking || newPhase == .interacting { followKeyboard = false }
        let controllerStateChange = scrollState.handleScrollPhaseChange(
            newPhase,
            hideScrollToBottomButtonDistance: hideScrollToBottomButtonDistance
        )
        deferScrollControllerStateChange(controllerStateChange)
    }

    private func revealPage(older: Bool, local: Bool, proxy: ScrollViewProxy) {
        let ids = displayMessages.map(\.id)
        let anchor = older ? ids.dropFirst(historyWindow.startIndex(in: ids)).first : ids.last
        scrollToBottomTask?.cancel()
        applyScrollToBottomButtonVisibility(scrollState.cancelProgrammaticScrollToBottom(keepButtonVisible: true))
        restoringPage = true
        Task { @MainActor in
            defer { restoringPage = false }
            if !local {
                guard await viewModel.loadAdjacentPage(older: older) else { return }
            }
            guard isChatVisible else { return }
            let updated = displayMessages.map(\.id)
            retainedAnchor = anchor
            let positioned = anchor.map { anchorProbe.preserve($0) } ?? false
            if local {
                historyWindow.revealEarlier(in: updated)
            } else if let first = updated.first {
                _ = historyWindow.reveal(first, in: updated)
            }
            await Task.yield()
            if let anchor, updated.contains(anchor), !positioned {
                proxy.scrollTo(anchor, anchor: older ? .top : .bottom)
            }
        }
    }

    private var hasNewerMessages: Bool {
        (currentConversationLatestSequence ?? 0) > (viewModel.latestLoadedPersistedSequence ?? 0)
    }

    private var showsHistoryAction: Bool {
        viewModel.browsingHistory || (!scrollState.isNearBottom && hasNewerMessages)
    }

    private func historyAction(proxy: ScrollViewProxy) -> some View {
        Button {
            Task { @MainActor in
                guard await viewModel.jumpToLatest(), isChatVisible else { return }
                historyWindow = ChatHistoryWindow()
                await Task.yield()
                scrollToBottom(proxy: proxy, animated: !accessibilityReduceMotion)
            }
        } label: {
            Label {
                if viewModel.browsingHistory && liveComposerInput == nil &&
                    (!viewModel.composerText.isEmpty || viewModel.attachmentCount > 0) {
                    Text("Jump to latest to reply")
                } else if hasNewerMessages && currentConversation?.hasUnread == true {
                    Text("New messages")
                } else {
                    Text("Jump to latest")
                }
            } icon: { Image(systemName: "arrow.down") }
            .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.borderedProminent)
        .disabled(viewModel.loadingPage)
        .accessibilityHint("Jump to the latest messages")
        .accessibilityIdentifier("chat.history.latest")
        .frame(minHeight: 44)
    }

    @ViewBuilder
    private func scrollToBottomButtonOverlay(proxy: ScrollViewProxy) -> some View {
        if #available(iOS 18.0, *), !showsHistoryAction,
           scrollState.hasPerformedInitialConversationScroll,
           !scrollState.isInitialConversationPositioning,
           scrollState.shouldShowScrollToBottomButton,
           !scrollState.isNearBottom {
            ChatScrollToBottomButton {
                scrollToBottom(proxy: proxy, animated: true)
            }
            .padding(.bottom, scrollToBottomButtonBottomPadding)
            .zIndex(10)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
    }

    @ViewBuilder
    private func chatRowView(for message: ChatMessage, run: RunDTO?, answers: MessageAnswers?, proxy: ScrollViewProxy) -> some View {
        let voiceName = settingsManager.selectedVoice
        let platform = settingsManager.selectedVoicePlatform

        ChatRow(
            message: message,
            voiceName: voiceName,
            platform: platform,
            readAloudAction: { text, voiceName, platform in
                if voiceName == "Voice 1" || voiceName.isEmpty || platform.isEmpty || platform == "All" {
                    pendingReadAloudMessage = message
                    showReadAloudVoiceSelection = true
                } else {
                    viewModel.fetchSpeech(for: text, voiceName: voiceName, platform: platform, messageId: message.id)
                }
            },
            approvalDecisionInFlight: viewModel.decisionInFlight(for: message.pendingApproval?.approvalRequestId),
            approveAction: message.pendingApproval != nil ? {
                guard let approvalId = message.pendingApproval?.approvalRequestId else { return }
                viewModel.decidePendingApproval(.approving, approvalRequestId: approvalId)
            } : nil,
            rejectAction: message.pendingApproval != nil ? {
                guard let approvalId = message.pendingApproval?.approvalRequestId else { return }
                viewModel.decidePendingApproval(.rejecting, approvalRequestId: approvalId)
            } : nil,
            realtimeToolApprovalDecisionAction: message.isRealtime && message.voice == nil ? { approvalRequestId, decision, completion in
                inlineVoiceCallManager.sendRealtimeToolApprovalDecision(
                    approvalRequestId: approvalRequestId,
                    decision: decision,
                    completion: completion
                )
            } : nil,
            imageService: services.mediaLibraryService,
            onUseForEdit: viewModel.useImageForEdit,
            audioPlaybackAllowed: !inlineVoiceCallManager.isConnected && !isPreparingInlineVoiceCall,
            readAloudIsPlaying: viewModel.readAloudMessageId == message.id && (viewModel.isPlayingAudio || AudioService.shared.isPaused),
            readAloudIsPreparing: viewModel.readAloudMessageId == message.id && viewModel.isPreparingReadAloud,
            stopReadAloud: viewModel.stopReadAloud,
            chooseReadAloudVoice: {
                pendingReadAloudMessage = nil
                showReadAloudVoiceSelection = true
            },
            onVoiceHistory: { sessionId in
                if let conversationId = viewModel.currentChatId {
                    voiceHistory = VoiceHistorySelection(id: sessionId, conversationId: conversationId)
                }
            },
            inspectRun: message.isUser ? nil : inspectAction(message.runId ?? message.voice?.runId ?? run?.id),
            runExperience: message.isUser || !message.isAssistantRole ? nil : viewModel.runExperience,
            voiceService: services.voiceService,
            parentActivity: subagentActivityView(for: message),
            answers: answers,
            answerContext: answers == nil ? nil : viewModel.currentChatId.map { conversation in
                AnswerContext(conversation: conversation, client: services.messageService, services: AnswerServices(services),
                    insertDraft: { text in
                        guard liveComposerInput == nil, !isShowingInlineVoiceCall else { return false }
                        return viewModel.insertAnswerDraft(text, in: conversation)
                    },
                    jump: { proxy.scrollTo($0, anchor: .top) })
            }
        )
        .id(message.id)
        .modifier(VisibleRunObservation(
            experience: !message.isUser && message.isAssistantRole && !message.isPending
                && viewModel.runExperience.isResult(run: message.runId ?? run?.id, messageID: message.backendMessageId ?? message.id)
                ? viewModel.runExperience : nil,
            run: message.runId ?? run?.id, stage: .finalRender))
    }

    private func subagentActivityView(for message: ChatMessage) -> AnyView? {
        let activities = subagentActivity.activities.filter {
            $0.parent.resultMessageId == message.id && ($0.team != nil || !$0.workers.isEmpty)
        }
        guard !activities.isEmpty else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 8) {
            ForEach(activities) { activity in
                SubagentActivityLink(activity: subagentActivity, parentRunId: activity.id) {
                    selectedSubagentParent = SubagentInspectionSelection(
                        conversationId: activity.parent.conversationId, parentRunId: activity.id)
                }
            }
        })
    }

    private var inlineVoiceCallPanel: some View {
        InlineVoiceCallPanel(
            state: inlineVoiceCallPanelState,
            manager: inlineVoiceCallManager,
            companion: companion,
            onExpand: expandInlineVoiceCallPanel,
            onCollapse: collapseInlineVoiceCallPanel,
            onClose: closeInlineVoiceCallPanel,
            onToggleMute: toggleInlineVoiceMute,
            onToggleConnection: toggleInlineVoiceCallConnection,
            onShowOptions: { isShowingInlineVoiceOptions = true }
        )
    }

    private var inlineVoiceCallPanelState: InlineVoiceCallPanel.State {
        InlineVoiceCallPanel.State(
            isExpanded: isInlineVoiceCallExpanded,
            title: inlineVoiceCallTitle,
            subtitle: inlineVoiceCallSubtitle,
            errorMessage: inlineVoiceCallPanelErrorMessage,
            levelTitle: inlineVoiceCallManager.isAssistantSpeaking ? "Assistant" : "Mic",
            level: inlineVoiceCallLevel,
            orbTint: inlineVoiceCallOrbTint,
            orbSecondaryTint: inlineVoiceCallOrbSecondaryTint,
            orbIcon: inlineVoiceCallOrbIcon,
            isActive: inlineVoiceCallManager.isSessionCreated,
            isUserSpeaking: inlineVoiceUserIsSpeaking,
            isAssistantSpeaking: inlineVoiceCallManager.isAssistantSpeaking,
            isConnecting: isPreparingInlineVoiceCall || (inlineVoiceCallManager.isConnected && !inlineVoiceCallManager.isSessionCreated),
            isReconnecting: inlineVoiceCallManager.isReconnecting,
            isMuted: inlineVoiceCallManager.isMuted,
            hasError: inlineVoiceCallShowsConnectionError,
            callDuration: inlineVoiceCallManager.callDuration,
            isConnected: inlineVoiceCallManager.isConnected,
            isPreparing: isPreparingInlineVoiceCall,
            optionsSummary: inlineVoiceCallManager.model.map {
                $0.callLabel + " · " + inlineVoiceCallManager.selectedVoice
            } ?? "Choose a voice model",
            reduceMotion: accessibilityReduceMotion
        )
    }

    private var inlineVoiceOptionsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    VoiceModelPicker(manager: inlineVoiceCallManager) {
                        Task { await loadInlineVoiceModels() }
                    }
                    .disabled(inlineVoiceOptionsAreLocked)
                    if !inlineVoiceOptionsAreLocked {
                        Button("Start conversation") {
                            isShowingInlineVoiceOptions = false
                            Task { await startInlineVoiceCall() }
                        }.disabled(inlineVoiceCallManager.model == nil)
                    }
                } footer: {
                    Text(inlineVoiceOptionsAreLocked ? "End the current voice call to change model or voice." : "These settings apply to the next voice call in this chat.")
                }
            }
            .navigationTitle("Voice Options")
            .task { await loadInlineVoiceModels() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        isShowingInlineVoiceOptions = false
                    }
                }
            }
        }
    }

    private var inlineVoiceCallLevel: CGFloat {
        if inlineVoiceCallManager.isAssistantSpeaking {
            return inlineVoiceCallManager.assistantAudioLevel
        }

        return max(inlineVoiceCallManager.audioLevel, inlineVoiceCallManager.smoothedAudioLevel)
    }

    private var inlineVoiceUserIsSpeaking: Bool {
        inlineVoiceCallManager.isSessionCreated
            && (inlineVoiceCallManager.usesLive || !inlineVoiceCallManager.isAssistantSpeaking)
            && !inlineVoiceCallManager.isMuted
            && max(inlineVoiceCallManager.audioLevel, inlineVoiceCallManager.smoothedAudioLevel) > 0.06
    }

    private var inlineVoiceCallShowsConnectionError: Bool {
        inlineVoiceCallManager.connectionError && !inlineVoiceCallManager.isSessionCreated
    }

    private var inlineVoiceCallPanelErrorMessage: String? {
        guard inlineVoiceCallShowsConnectionError else {
            return nil
        }

        return inlineVoiceCallError ?? "Connection failed."
    }

    private var inlineVoiceCallTitle: String {
        if inlineVoiceCallManager.isReconnecting {
            return "Reconnecting Voice"
        }

        if inlineVoiceCallManager.isSessionCreated {
            if inlineVoiceCallManager.isMuted { return "Mic muted" }
            if inlineVoiceCallManager.isAssistantSpeaking { return "GAIA is speaking" }
            if inlineVoiceUserIsSpeaking { return "You’re speaking" }
            return "Listening"
        }

        if inlineVoiceCallShowsConnectionError {
            return "Voice Needs Attention"
        }

        if isPreparingInlineVoiceCall || inlineVoiceCallManager.isConnected {
            return "Connecting Voice"
        }

        return "Voice Call"
    }

    private var inlineVoiceCallOrbTint: Color {
        if inlineVoiceCallManager.isReconnecting {
            return .orange
        }

        if inlineVoiceCallManager.isMuted {
            return .orange
        }

        if inlineVoiceCallManager.isAssistantSpeaking {
            return Color.gaiaAccentIndigo
        }

        if inlineVoiceCallShowsConnectionError {
            return .red
        }

        if inlineVoiceCallManager.isConnected || isPreparingInlineVoiceCall {
            return Color.gaiaAccentCyan
        }

        return Color.gaiaAccentBlue
    }

    private var inlineVoiceCallOrbSecondaryTint: Color {
        inlineVoiceCallManager.isAssistantSpeaking ? Color.gaiaAccentBlue : Color.gaiaAccentIndigo
    }

    private var inlineVoiceCallOrbIcon: String {
        if inlineVoiceCallManager.isReconnecting {
            return "antenna.radiowaves.left.and.right"
        }

        if inlineVoiceCallManager.isMuted {
            return "mic.slash.fill"
        }

        if inlineVoiceCallManager.isAssistantSpeaking {
            return "speaker.wave.2.fill"
        }

        if inlineVoiceCallManager.isSessionCreated {
            return "waveform"
        }

        if inlineVoiceCallShowsConnectionError {
            return "exclamationmark"
        }

        return "headphones"
    }

    private var inlineVoiceCallSubtitle: String {
        if isPreparingInlineVoiceCall {
            return "Preparing voice audio"
        }

        if inlineVoiceCallManager.isReconnecting {
            return inlineVoiceCallManager.usesLive ? "Restoring context from GAIA" : "Reconnecting without ending the call"
        }

        if inlineVoiceCallManager.isSessionCreated {
            if inlineVoiceCallManager.isMuted && inlineVoiceCallManager.isAssistantSpeaking {
                return "GAIA is speaking"
            }
            guard let model = inlineVoiceCallManager.model else { return "Voice call" }
            let voice = model.voices.first { $0.id == inlineVoiceCallManager.selectedVoice }
            return voice.map { model.displayName + " · " + $0.displayName } ?? model.displayName
        }

        if inlineVoiceCallShowsConnectionError {
            return "Connection failed"
        }

        if inlineVoiceCallManager.isConnected {
            return "Configuring voice session"
        }

        return "Ready for a voice conversation"
    }

    private var inlineVoiceOptionsAreLocked: Bool {
        inlineVoiceCallManager.isConnected
            || inlineVoiceCallManager.isSessionCreated
            || isPreparingInlineVoiceCall
    }

    // A chat opened from Desk can be presented over a call that still owns the microphone.
    private func canStartInlineCall() -> Bool {
        guard inlineVoiceCallManager.anotherCallInProgress else { return true }
        inlineVoiceCallError = "Return to your current call or end it before starting another."
        inlineVoiceCallManager.connectionError = true
        expandInlineVoiceCallPanel()
        return false
    }

    private func startInlineVoiceCall() async {
        if companion.call != nil {
            companion.expanded = true
            return
        }
        isShowingInlineVoiceCall = true
        isInlineVoiceCallExpanded = false
        inlineVoiceCallError = nil

        guard !inlineVoiceCallManager.isConnected, !isPreparingInlineVoiceCall, canStartInlineCall() else {
            return
        }

        viewModel.stopReadAloud()
        isPreparingInlineVoiceCall = true
        let expected = UUID()
        inlineVoiceGeneration = expected
        defer { if inlineVoiceGeneration == expected { isPreparingInlineVoiceCall = false } }

        do {
            try await inlineVoiceCallManager.loadModels(provider: settingsManager.realtimeProvider,
                legacyModel: nil, voice: settingsManager.realtimeVoice,
                preferredLiveModel: settingsManager.callModelPreference, preferredLiveVoice: settingsManager.preferredLiveVoice)
            guard expected == inlineVoiceGeneration, !Task.isCancelled, canStartInlineCall() else { return }
            guard inlineVoiceCallManager.model != nil else {
                inlineVoiceCallManager.connectionError = true
                inlineVoiceCallError = inlineVoiceCallManager.catalog.unavailableReason
                    ?? "Choose another model in Voice Options."
                expandInlineVoiceCallPanel()
                return
            }

            let conversationId = try await viewModel.ensureConversationForRealtimeVoiceCall(
                instructions: resolvedInstructions,
                onLocalUserActivity: { activity in
                    appSession.recordLocalUserMessage(activity)
                }
            )
            guard expected == inlineVoiceGeneration, !Task.isCancelled,
                  viewModel.currentChatId == conversationId, canStartInlineCall() else { return }
            appSession.setActiveConversation(conversationId)

            viewModel.resetRealtimeSessionState()
            inlineVoiceCallManager.start(conversationId: conversationId,
                reasoningModel: viewModel.selectedModel,
                instructions: inlineVoiceCallManager.model?.isLive == true ? resolvedInstructions : settingsManager.resolvedRealtimeInstructions(),
                toolNames: settingsManager.realtimeUseSelectedTools ? settingsManager.selectedToolNames : nil,
                voiceInstructions: settingsManager.resolvedRealtimeInstructions(),
                handlers: makeRealtimeChatEventHandlers())
        } catch {
            guard expected == inlineVoiceGeneration, !Task.isCancelled else { return }
            inlineVoiceCallError = inlineVoiceCallManager.catalog.unavailableReason ?? error.localizedDescription
            inlineVoiceCallManager.connectionError = true
            expandInlineVoiceCallPanel()
        }
    }

    private func presentVoiceOptions() {
        guard !inlineVoiceCallManager.isDisconnecting else { return }
        if inlineVoiceCallManager.isConnected { isShowingInlineVoiceCall = true; expandInlineVoiceCallPanel() }
        else { isShowingInlineVoiceOptions = true }
    }

    private var liveComposerInput: ((String, [String], [String]) async throws -> Void)? {
        guard inlineVoiceCallManager.usesLive, inlineVoiceCallManager.isConnected,
              !inlineVoiceCallManager.isDisconnecting, inlineVoiceCallManager.liveState.textContext, let session = inlineVoiceCallManager.liveSession else { return nil }
        return { text, images, mediaIds in try await session.sendText(text, imageDataUrls: images, imageMediaIds: mediaIds) }
    }

    private func loadInlineVoiceModels() async {
        guard !inlineVoiceOptionsAreLocked else { return }
        // The picker presents the catalog error and retries without starting a call.
        try? await inlineVoiceCallManager.loadModels(provider: settingsManager.realtimeProvider,
            legacyModel: nil, voice: settingsManager.realtimeVoice,
            preferredLiveModel: settingsManager.callModelPreference, preferredLiveVoice: settingsManager.preferredLiveVoice)
    }

    private func makeRealtimeChatEventHandlers() -> RealtimeChatEventHandlers {
        RealtimeChatEventHandlers(
            onSpeechStarted: {
                inlineVoiceCallError = nil
                viewModel.handleRealtimeSpeechStarted()
            },
            onUserTranscriptCompleted: { transcript, itemId in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeUserTranscriptCompleted(transcript, itemId: itemId)
            },
            onMessageTextDelta: { delta, contentItemId in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeAssistantTextDelta(delta, contentItemId: contentItemId)
            },
            onIntermediateTextDelta: { delta, contentItemId in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeIntermediateTextDelta(delta, contentItemId: contentItemId)
            },
            onIntermediateCompleted: { contentItems in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeIntermediateCompleted(contentItems)
            },
            onToolInvocationUpdated: { contentItem in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeToolInvocationUpdated(contentItem)
            },
            onMessageCompleted: { messageId, contentItems in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeMessageCompleted(messageId: messageId, contentItems: contentItems)
            },
            onRealtimeItemAdded: { role, metadata in
                inlineVoiceCallError = nil
                viewModel.registerRealtimeMessageItem(role: role, metadata: metadata)
            },
            onRealtimeMessageDelta: { text, role, contentType, metadata in
                inlineVoiceCallError = nil
                viewModel.handleCanonicalRealtimeMessageDelta(
                    text: text,
                    role: role,
                    contentType: contentType,
                    metadata: metadata
                )
            },
            onRealtimeContentItemUpdated: { role, text, contentItem, metadata in
                inlineVoiceCallError = nil
                viewModel.handleCanonicalRealtimeContentItemUpdated(
                    role: role,
                    text: text,
                    contentItem: contentItem,
                    metadata: metadata
                )
            },
            onRealtimeMessageCompleted: { role, messageId, sequence, contentItems, metadata in
                inlineVoiceCallError = nil
                viewModel.handleCanonicalRealtimeMessageCompleted(
                    role: role,
                    messageId: messageId,
                    sequence: sequence,
                    contentItems: contentItems,
                    metadata: metadata
                )
            },
            onRealtimeItemInterrupted: { metadata in
                inlineVoiceCallError = nil
                viewModel.handleRealtimeItemInterrupted(metadata: metadata)
            },
            onRealtimeItemRemoved: { metadata in
                inlineVoiceCallError = nil
                viewModel.removeRealtimeMessageItem(metadata: metadata)
            },
            onSavedConversationSources: { messageId, sources in
                viewModel.handleSavedConversationSources(messageId: messageId, sources: sources)
            },
            onSavedMessageSources: { messageId, sources in
                viewModel.handleSavedMessageSources(messageId: messageId, webSources: sources)
            }
        )
    }

    private func toggleInlineVoiceMute() {
        inlineVoiceCallManager.isMuted.toggle()
    }

    private func toggleInlineVoiceCallConnection() {
        if inlineVoiceCallManager.isConnected || inlineVoiceCallManager.isSessionCreated {
            endInlineVoiceCall()
        } else {
            Task { await startInlineVoiceCall() }
        }
    }

    private func expandInlineVoiceCallPanel() {
        withAnimation(.snappy(duration: 0.24, extraBounce: 0.08)) {
            isInlineVoiceCallExpanded = true
        }
    }

    private func collapseInlineVoiceCallPanel() {
        withAnimation(.snappy(duration: 0.22, extraBounce: 0.04)) {
            isInlineVoiceCallExpanded = false
        }
    }

    private func endInlineVoiceCall() {
        inlineVoiceGeneration = UUID()
        isPreparingInlineVoiceCall = false
        inlineVoiceCallError = nil
        viewModel.resetRealtimeSessionState()
        inlineVoiceCallManager.disconnect()
        collapseInlineVoiceCallPanel()
    }

    private func closeInlineVoiceCallPanel() {
        inlineVoiceGeneration = UUID()
        isPreparingInlineVoiceCall = false
        inlineVoiceCallError = nil
        viewModel.resetRealtimeSessionState()
        inlineVoiceCallManager.disconnect()
        withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
            isInlineVoiceCallExpanded = false
            isShowingInlineVoiceCall = false
        }
    }

    private var currentConversationAssistantId: String? {
        currentConversation?.assistantId
    }

    private var currentConversation: Chat? {
        guard let chatId = viewModel.currentChatId else {
            return nil
        }

        return appSession.conversations.first(where: { $0.id == chatId })
            ?? (initialConversation?.id == chatId ? initialConversation : nil)
    }

    private var currentConversationReadState: ConversationReadState? {
        guard let conversation = currentConversation else {
            return nil
        }

        return ConversationReadState(
            hasUnread: conversation.hasUnread == true,
            latestMessageSequence: conversation.latestMessageSequence,
            lastReadMessageSequence: conversation.lastReadMessageSequence
        )
    }

    private var shouldReportVisibleMessage: Bool {
        canMeasureChat && !isShowingInlineVoiceCall && !restoringPage && !viewModel.browsingHistory &&
            viewModel.atLatest && scrollState.hasPerformedInitialConversationScroll &&
            !scrollState.isInitialConversationPositioning && scrollState.isNearBottom &&
            !viewModel.loadingPage && appSession.activeConversationId == viewModel.currentChatId
    }

    private func markConversationReadIfNeeded() {
        guard shouldReportVisibleMessage, let chatId = viewModel.currentChatId,
              let last = displayMessages.last(where: { $0.backendMessageId != nil && $0.sequence != nil && !$0.isPending }),
              let sequence = last.sequence, visibleReceipt == last.id + ":" + String(sequence),
              let conversation = currentConversation else { return }
        Task { @MainActor in
            guard shouldReportVisibleMessage, chatId == viewModel.currentChatId,
                  visibleReceipt == last.id + ":" + String(sequence) else { return }
            if conversation.hasUnread == true {
                await appSession.markConversationRead(chatId, readThroughSequence: sequence)
            }
            guard shouldReportVisibleMessage, chatId == viewModel.currentChatId,
                  (currentConversationLatestSequence ?? 0) <= sequence else { return }
            await appSession.markNotificationsReadForConversation(chatId)
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func resetScrollStateForConversationChange() {
        historyWindow = ChatHistoryWindow()
        initialConversationScrollTask?.cancel()
        initialConversationScrollTask = nil

        scrollToBottomTask?.cancel()
        scrollToBottomTask = nil

        let buttonVisibilityChange = scrollState.resetForConversationChange()
        applyScrollToBottomButtonVisibility(buttonVisibilityChange)
    }

    private func scheduleInitialConversationScrollToBottom(proxy: ScrollViewProxy) {
        guard isInitialConversationContentReady,
              !scrollState.hasPerformedInitialConversationScroll,
              !viewModel.messages.isEmpty else {
            return
        }

        initialConversationScrollTask?.cancel()

        initialConversationScrollTask = Task { @MainActor in
            applyScrollToBottomButtonVisibility(scrollState.prepareForInitialConversationScroll())

            while messageInputHeight <= 0 {
                try? await Task.sleep(nanoseconds: 16_000_000)

                guard !Task.isCancelled,
                      !scrollState.hasPerformedInitialConversationScroll else {
                    return
                }
            }

            await Task.yield()

            guard !Task.isCancelled,
            !scrollState.hasPerformedInitialConversationScroll else {
                return
            }

            if let sourceMessageID, historyWindow.reveal(sourceMessageID, in: displayMessages.map(\.id)) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(sourceMessageID, anchor: .center)
                applyScrollToBottomButtonVisibility(scrollState.completeInitialConversationScroll(focusingSource: true))
                return
            }

            scrollToBottomImmediately(proxy: proxy)

            /*
             Fallback only. The UIKit bottom corrector normally completes first
             once the underlying UIScrollView has reached its true bottom.
             */
            try? await Task.sleep(nanoseconds: 1_250_000_000)

            guard !Task.isCancelled,
            !scrollState.hasPerformedInitialConversationScroll else {
                return
            }

            scrollToBottomImmediately(proxy: proxy)
            completeInitialConversationScroll()
        }
    }

    private func completeInitialConversationScroll() {
        guard isInitialConversationContentReady,
              !scrollState.hasPerformedInitialConversationScroll else {
            return
        }

        initialConversationScrollTask?.cancel()
        initialConversationScrollTask = nil

        let buttonVisibilityChange = scrollState.completeInitialConversationScroll()
        applyScrollToBottomButtonVisibility(buttonVisibilityChange)
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            requestAnimatedScrollToBottom(proxy: proxy)
            return
        }

        scrollToBottomTask?.cancel()
        scrollToBottomTask = nil

        let buttonVisibilityChange = scrollState.prepareForImmediateScrollToBottom()
        applyScrollToBottomButtonVisibility(buttonVisibilityChange)

        Task { @MainActor in
            await Task.yield()
            scrollToBottomImmediately(proxy: proxy)
        }
    }

    private func requestAnimatedScrollToBottom(proxy: ScrollViewProxy) {
                guard scrollState.hasPerformedInitialConversationScroll,
                            !scrollState.isInitialConversationPositioning else {
            return
        }

        initialConversationScrollTask?.cancel()
        initialConversationScrollTask = nil

        scrollToBottomTask?.cancel()
                let buttonVisibilityChange = scrollState.prepareForAnimatedScrollToBottomRequest()
                let requestGeneration = scrollState.scrollToBottomRequestGeneration
                applyScrollToBottomButtonVisibility(buttonVisibilityChange)

        scrollToBottomTask = Task { @MainActor in
            await Task.yield()

            guard !Task.isCancelled,
                                    requestGeneration == scrollState.scrollToBottomRequestGeneration else {
                return
            }

            animateScrollToBottom(proxy: proxy)

            try? await Task.sleep(nanoseconds: 120_000_000)

            guard !Task.isCancelled,
                  requestGeneration == scrollState.scrollToBottomRequestGeneration else {
                return
            }

            if scrollState.isAwayFromBottomForSettleChecks {
                animateScrollToBottom(proxy: proxy)
            }

            try? await Task.sleep(nanoseconds: 180_000_000)

            guard !Task.isCancelled,
                  requestGeneration == scrollState.scrollToBottomRequestGeneration else {
                return
            }

            if scrollState.isAwayFromBottomForSettleChecks {
                animateScrollToBottom(proxy: proxy)
            }

            let settleDelay = UInt64((scrollToBottomAnimationDuration + 0.12) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: settleDelay)

            guard !Task.isCancelled,
                  requestGeneration == scrollState.scrollToBottomRequestGeneration else {
                return
            }

            let completionVisibilityChange = scrollState.resolveAnimatedScrollToBottomRequest(
                hideScrollToBottomButtonDistance: hideScrollToBottomButtonDistance
            )
            applyScrollToBottomButtonVisibility(completionVisibilityChange)
        }
    }

    private func animateScrollToBottom(proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: scrollToBottomAnimationDuration)) {
            proxy.scrollTo(bottomScrollAnchorId, anchor: .bottom)
        }
    }

    private func scrollToBottomImmediately(proxy: ScrollViewProxy) {
        var transaction = Transaction()
        transaction.disablesAnimations = true

        withTransaction(transaction) {
            proxy.scrollTo(bottomScrollAnchorId, anchor: .bottom)
        }
    }

    private func cancelProgrammaticScrollToBottom(keepButtonVisible: Bool) {
        scrollToBottomTask?.cancel()
        scrollToBottomTask = nil

        let buttonVisibilityChange = scrollState.cancelProgrammaticScrollToBottom(
            keepButtonVisible: keepButtonVisible
        )
        applyScrollToBottomButtonVisibility(buttonVisibilityChange)
    }

    private func finishScrollToBottomState() {
        scrollToBottomTask?.cancel()
        scrollToBottomTask = nil

        let buttonVisibilityChange = scrollState.finishScrollToBottomState()
        applyScrollToBottomButtonVisibility(buttonVisibilityChange)
    }

    private func setScrollToBottomButtonVisible(_ isVisible: Bool, animated: Bool = true) {
        guard scrollState.shouldShowScrollToBottomButton != isVisible else {
            return
        }

        if animated {
            withAnimation(.easeInOut(duration: 0.16)) {
                scrollState.shouldShowScrollToBottomButton = isVisible
            }
        } else {
            scrollState.shouldShowScrollToBottomButton = isVisible
        }
    }

    private func applyScrollToBottomButtonVisibility(
        _ change: ChatScrollToBottomButtonVisibilityChange
    ) {
        switch change {
        case .none:
            break
        case let .set(isVisible, animated):
            setScrollToBottomButtonVisible(isVisible, animated: animated)
        }
    }

    private func applyScrollControllerStateChange(_ change: ChatScrollControllerStateChange) {
        if let nextState = change.nextState {
            scrollState = nextState
        }

        applyScrollToBottomButtonVisibility(change.buttonVisibilityChange)
    }

    private func deferScrollControllerStateChange(_ change: ChatScrollControllerStateChange) {
        guard change.nextState != nil || change.buttonVisibilityChange != .none else {
            return
        }

        Task { @MainActor in
            applyScrollControllerStateChange(change)
        }
    }

    private var resolvedInstructions: String? {
        if let draftInstructions, viewModel.currentChatId == nil {
            return draftInstructions
        }

        if let draftAssistant, viewModel.currentChatId == nil {
            return draftAssistant.instructions
        }

        if currentConversationAssistantId != nil {
            return nil
        }

        if let conversationInstructions = currentConversation?.instructions?.trimmingCharacters(in: .whitespacesAndNewlines),
           !conversationInstructions.isEmpty {
            return conversationInstructions
        }

        return settingsManager.instructions
    }
}

//struct ChatView_Previews: PreviewProvider {
//    static var previews: some View {
//        ChatView(viewModel: ChatViewModel(id: UUID().uuidString))
//            .environmentObject(SettingsManager())
//    }
//}

struct GoogleDownloadPresentation: ViewModifier {
    let service: IntegrationService
    @State private var task: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var busy = false
    @State private var export: GoogleDownloadExport?
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .environment(\.sharingIntegrationDownload, export != nil)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    guard let id = GoogleDownloadLink.id(url.absoluteString) else { return .systemAction }
                    start(id, provider: GoogleDownloadLink.provider(url.absoluteString) ?? "google")
                    return .handled
                }
            )
            .overlay(alignment: .bottom) {
                if busy {
                    HStack {
                        ProgressView()
                        Text("Downloading file…")
                        Button("Cancel") { cancel() }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                }
            }
            .sheet(
                item: Binding(
                    get: { export },
                    set: { value in
                        if value == nil { clearExport() } else { export = value }
                    })
            ) { item in
                GoogleDownloadShareSheet(export: item) {
                    item.remove()
                    if export?.id == item.id { export = nil }
                }
            }
            .alert(
                "Integration download",
                isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
            ) {
                Button("OK", role: .cancel) { error = nil }
            } message: {
                Text(error ?? "")
            }
            .onDisappear { cancel() }
            .onChange(of: service.googleAuthorizationGeneration) { _, _ in cancel() }
    }

    private func start(_ id: String, provider: String) {
        guard !busy else { return }
        task?.cancel()
        clearExport()
        error = nil
        busy = true
        let request = UUID()
        let authority = service.googleAuthorizationGeneration
        requestID = request
        task = Task { @MainActor in
            do {
                let file = try await service.downloadProviderFile(id, provider: provider)
                guard !Task.isCancelled, requestID == request, service.googleAuthorizationGeneration == authority else {
                    file.remove()
                    return
                }
                export = file
                busy = false
                try? await Task.sleep(for: .seconds(600))
                if requestID == request { clearExport() }
            } catch is CancellationError {
                if requestID == request { busy = false }
            } catch {
                if requestID == request {
                    busy = false
                    self.error =
                        "This integration download is unavailable, expired, or larger than 10 MiB. Request the file again and retry."
                }
            }
        }
    }

    private func cancel() {
        task?.cancel()
        requestID = UUID()
        busy = false
        error = nil
        clearExport()
    }

    private func clearExport() {
        export?.remove()
        export = nil
    }
}

private struct GoogleDownloadShareSheet: UIViewControllerRepresentable {
    let export: GoogleDownloadExport
    let completion: () -> Void

    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [export.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in completion() }
        return controller
    }

    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}
