import GaiaSDK
import SwiftUI

struct CallView: View {
    let services: ServiceBundle
    @State private var showingInsights = false
    @StateObject private var webSocketManager: VoiceSessionManager
    @ObservedObject private var companion: CompanionCenter
    private let restoringCall: Bool
    private var isMuted: Bool { webSocketManager.isMuted }
    @State private var showEndedBanner = false
    @State private var endedCallDuration: TimeInterval = 0
    @State private var hasTriggeredExit = false
    @State private var hasStartedConnection = false
    @State private var presenceOwner = UUID()
    @State private var preparationGeneration = UUID()
    @State private var showLiveDetails = false
    @State private var showActivity = false
    @State private var taskModel: Model?
    @State private var callDelegation = DelegationSettings(enabled: false)
    @State private var activityAvailable = false
    @State private var realtimeApprovalItem: MessageContentItem?
    @State private var realtimeApprovalDecisionInFlight: RunApprovalDecisionInFlight?
    @State private var realtimeApprovalErrorMessage: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.presentationMode) var presentationMode
    @EnvironmentObject private var appSession: AppSessionStore
    @EnvironmentObject private var settingsManager: SettingsManager

    init(services: ServiceBundle, restoring: VoiceSessionManager? = nil) {
        self.services = services
        restoringCall = restoring != nil
        _companion = ObservedObject(wrappedValue: services.voiceService.companion)
        _webSocketManager = StateObject(wrappedValue: restoring ?? VoiceSessionManager(services: services))
        _hasStartedConnection = State(initialValue: restoring != nil)
    }

    private var refreshingModels: Bool { webSocketManager.catalog.isLoading }

    private var liveAudioLevel: CGFloat {
        max(webSocketManager.smoothedAudioLevel, webSocketManager.audioLevel)
    }

    private var callSurfaceFill: Color {
        Color.gaiaSurfacePrimary
    }

    private var callSurfaceStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
    }

    private var callCanvasBase: Color {
        Color(uiColor: .systemGroupedBackground)
    }

    private func briefingOffer(count: Int, session: LiveVoiceSession) -> some View {
        VStack(spacing: 6) {
            Text(count == 1 ? "One update to hear" : "\(count) updates to hear")
                .font(.subheadline.weight(.medium))
            ViewThatFits(in: .horizontal) {
                HStack { briefingActions(session) }
                VStack { briefingActions(session) }
            }
        }
        .privacySensitive()
    }

    @ViewBuilder private func briefingActions(_ session: LiveVoiceSession) -> some View {
        Button("Read aloud", systemImage: "speaker.wave.2") { session.answerInsightBriefing(accept: true) }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("insights.call.listen")
        Button("Not now") { session.answerInsightBriefing(accept: false) }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("insights.call.decline")
    }

    var body: some View {
        ZStack {
            backgroundView

            Group {
                if hasTriggeredExit && webSocketManager.usesLive {
                    endedLiveContent
                } else if hasTriggeredExit || webSocketManager.isDisconnecting {
                    endingContent
                } else if webSocketManager.isSessionCreated {
                    activeCallContent
                } else if webSocketManager.connectionError && !webSocketManager.isDisconnecting {
                    connectionErrorContent
                } else if !hasStartedConnection {
                    selectionContent
                } else {
                    connectingContent
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 12)


        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if showEndedBanner && !webSocketManager.usesLive {
                callEndedBanner
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background {
            if let session = webSocketManager.liveSession {
                LiveCameraPresenter(camera: session.camera, manager: webSocketManager,
                                    tasks: session.tasks, onEnd: endCall) {
                    showActivity = true
                    showLiveDetails = true
                }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if webSocketManager.isSessionCreated, companion.prefs.enabled {
                ToolbarItem(placement: .topBarTrailing) {
                    VoiceCompanionToggle(manager: webSocketManager, compact: true)
                }
            }
            if webSocketManager.canMinimize,
               companion.call === webSocketManager || (companion.prefs.enabled && webSocketManager.showsCompanion) {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Minimize call", systemImage: "arrow.down.right.and.arrow.up.left") {
                        webSocketManager.liveSession?.camera.stop()
                        companion.minimize(webSocketManager)
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !hasStartedConnection && !webSocketManager.connectionError {
                startConversationButton
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.bar)
            } else if hasTriggeredExit && webSocketManager.usesLive {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Text("Done").frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: 560)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityIdentifier("voice.call.done")
            } else if webSocketManager.isSessionCreated || (webSocketManager.usesLive && webSocketManager.liveState.sessionId != nil) || hasTriggeredExit || webSocketManager.isDisconnecting {
                VStack(spacing: 12) {
                    if realtimeApprovalItem?.pendingApproval != nil {
                        ScrollView { standaloneApprovalOverlay }
                            .frame(maxHeight: 280)
                    }
                    if webSocketManager.usesLive, let session = webSocketManager.liveSession {
                        if webSocketManager.offersInsights {
                            if let count = webSocketManager.liveState.offeredBriefingCount {
                                briefingOffer(count: count, session: session)
                            } else {
                                Button("Review Insights", systemImage: "lightbulb") { showingInsights = true }
                            }
                        }
                        LiveCallDetailsEntry(tasks: session.tasks) {
                            showActivity = session.tasks.needsAttention
                            showLiveDetails = true
                        }
                    }
                    if !hasTriggeredExit { controlDock }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            } else if webSocketManager.isConnected {
                Button("Cancel connection", role: .destructive) {
                    webSocketManager.dispose()
                    presentationMode.wrappedValue.dismiss()
                }
                .buttonStyle(.bordered).padding()
            }
        }
        .onAppear {
            if !restoringCall { _ = companion.resumeInline(webSocketManager) }
            print("[CallView] View appeared. Keeping screen awake.")
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            // The full-screen camera now owns visibility and teardown.
            guard webSocketManager.liveSession?.camera.coversCall != true, !showLiveDetails else { return }
            appSession.setPresentedVoiceConversation(nil, owner: presenceOwner)
            preparationGeneration = UUID()
            if hasStartedConnection, companion.call !== webSocketManager {
                if companion.prefs.enabled && webSocketManager.showsCompanion &&
                    webSocketManager.canMinimize {
                    companion.minimize(webSocketManager)
                } else {
                    webSocketManager.dispose()
                }
            }
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: webSocketManager.presentedConversationId, initial: true) { _, conversationId in
            appSession.setPresentedVoiceConversation(conversationId, owner: presenceOwner)
        }
        .onChange(of: webSocketManager.liveState.connection) { _, connection in
            if webSocketManager.usesLive, hasStartedConnection, !hasTriggeredExit,
               connection == .closing || connection == .closed { endCall() }
        }
        .task { if !hasStartedConnection { await loadModels() } }
        .task {
            guard !hasStartedConnection else { return }
            activityAvailable = (try? await services.activity.capabilities().enabled) == true
        }
        .onChange(of: webSocketManager.offersInsights) {
            if !webSocketManager.offersInsights { showingInsights = false }
        }
        .onChange(of: showLiveDetails || showingInsights) { _, presented in
            if presented { webSocketManager.liveSession?.camera.stop() }
        }
        .sheet(isPresented: $showingInsights) {
            NavigationStack {
                InsightsView(services: services)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingInsights = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showLiveDetails) {
            if let session = webSocketManager.liveSession {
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
    }

    private var activityExamples: [String] {
        let custom = settingsManager.realtimeUseSelectedTools
        let selected = settingsManager.selectedToolNames
        func available(_ name: String) -> Bool { !custom || selected.contains("delegation") || selected.contains(name) }
        var options: [String] = []
        if available("get_briefing") { options.append("What changed since my last check?") }
        else if available("list_activity") { options.append("What’s running?") }
        if available("find_work") { options.append("How’s the checklist from yesterday’s chat going?") }
        if available("plan_next_steps") { options.append("Help me plan the next steps for the launch.") }
        if available("use_routine") { options.append("Preview my release routine.") }
        if available("propose_routine") { options.append("Save the routine we reviewed as a proposal.") }
        if available("control_tracking") { options.append("Pause my read-only release checks.") }
        return options
    }

    private var selectionContent: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 48)).foregroundStyle(.primary)
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text("Voice with GAIA").font(.title2.weight(.semibold))
                    Text("Choose a voice model, then start talking.").font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                VoiceModelPicker(manager: webSocketManager) {
                    Task { await loadModels(force: true) }
                }
                .padding(20)
                .background(Color.gaiaSurfacePrimary, in: RoundedRectangle(cornerRadius: 24))
                if webSocketManager.model?.isLive == true {
                    taskSettings
                }
                if webSocketManager.model != nil, activityAvailable, !activityExamples.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(activityExamples, id: \.self) { example in
                                Text(verbatim: "“" + example + "”")
                            }
                            Text("Review plans and approve changes in Activity. Fresh calls are excluded.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                    } label: {
                        Label("Ask about your work", systemImage: "list.bullet.rectangle")
                            .frame(minHeight: 44)
                    }
                    .font(.subheadline)
                    .padding(.horizontal)
                }
            }.frame(maxWidth: 560).padding(.vertical, 24).frame(maxWidth: .infinity)
        }.scrollIndicators(.hidden)
    }

    private var startConversationButton: some View {
        let resume = companion.call != nil
        return Button {
            if resume { companion.expanded = true } else { Task { await prepareAndConnect() } }
        } label: {
            let callAction: LocalizedStringKey = if resume {
                "Return to call"
            } else if typeSize.isAccessibilitySize {
                "Start call"
            } else {
                "Start conversation"
            }
            Label(callAction,
                  systemImage: resume ? "phone.fill" : "mic.fill")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .accessibilityLabel(resume ? "Return to call" : "Start conversation")
        .disabled(!resume && webSocketManager.model == nil)
    }

    private var taskSettings: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink {
                VoiceTaskModelSelection(services: services,
                    selectedId: taskModel?.id ?? settingsManager.selectedModel) { taskModel = $0 }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Task model").font(.headline)
                        Text(taskModel?.name ?? settingsManager.selectedModel)
                            .font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("voice.call.taskModel")

            Text(webSocketManager.model?.capabilities.textContext == false
                 ? "Handles tasks while you talk. Give instructions aloud during this call."
                 : "Handles tasks while you talk. Choose an image-capable model to share pictures.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if webSocketManager.model?.capabilities.delegatedWork == true {
                Divider()
                Text("Agent delegation").font(.headline)
                AgentTeamSettings(services: services, value: $callDelegation, controlID: "voice.call.delegation")
                Text("Review plans and workers in Call details or the saved conversation. Your approval settings still apply.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 24))
    }

    private var endedLiveContent: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "phone.down.circle.fill")
                        .font(.system(size: 52))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Voice call ended").font(.title2.weight(.semibold))
                    Text("Duration \(formattedTime(endedCallDuration))")
                        .monospacedDigit()
                        .foregroundStyle(VoiceDetailStyle.secondaryText)
                    if let session = webSocketManager.liveSession {
                        if !session.state.taskRunIds.isEmpty {
                            Text("Existing tasks and approvals are still available.")
                                .font(.subheadline).foregroundStyle(VoiceDetailStyle.secondaryText)
                        }
                        LiveCallDetailsEntry(tasks: session.tasks) {
                            showActivity = session.tasks.needsAttention
                            showLiveDetails = true
                        }
                        .padding(.top, 10)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var backgroundView: some View {
        callCanvasBase.ignoresSafeArea()
    }

    @ViewBuilder private var activeCallContent: some View {
        if webSocketManager.usesLive, webSocketManager.model?.capabilities.continuousVideo != nil,
           let session = webSocketManager.liveSession {
            LiveCallVideo(camera: session.camera, manager: webSocketManager, compact: false,
                          showsCompanion: companion.prefs.enabled && webSocketManager.showsCompanion)
        } else if companion.prefs.enabled && webSocketManager.showsCompanion {
            VStack(spacing: 12) {
                VoiceCompanion(webSocketManager)
                    .frame(maxWidth: 380, maxHeight: 380)
                CompanionCallStatus(
                    speaking: webSocketManager.isAssistantSpeaking,
                    microphoneMuted: isMuted,
                    outputMuted: webSocketManager.usesLive && webSocketManager.liveState.outputMuted,
                    duration: formattedTime(webSocketManager.callDuration)
                )
            }
        } else {
            VoiceCallActiveContent(
                inputLevel: liveAudioLevel,
                assistantLevel: webSocketManager.assistantAudioLevel,
                isAssistantSpeaking: webSocketManager.isAssistantSpeaking,
                isMuted: isMuted,
                duration: formattedTime(webSocketManager.callDuration),
                connectionLabel: webSocketManager.model?.callLabel ?? "Voice",
                showsConnectionDetails: !webSocketManager.usesLive
            )
        }
    }

    private var controlDock: some View {
        VoiceCallControlDock(isMuted: isMuted, isEnding: hasTriggeredExit || webSocketManager.isDisconnecting,
            onMute: toggleMute, onEnd: endCall,
            isOutputMuted: webSocketManager.liveState.outputMuted,
            onOutputMute: webSocketManager.usesLive ? {
                webSocketManager.liveSession?.setOutputMuted(!webSocketManager.liveState.outputMuted)
            } : nil)
    }

    private var standaloneApprovalOverlay: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.orange)

                Text("Approval needed")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                Button {
                    withAnimation(.snappy(duration: 0.2, extraBounce: 0)) {
                        realtimeApprovalItem = nil
                        realtimeApprovalErrorMessage = nil
                        realtimeApprovalDecisionInFlight = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let approval = realtimeApprovalItem?.pendingApproval {
                ToolApprovalCard(
                    approval: approval,
                    decisionInFlight: realtimeApprovalDecisionInFlight,
                    onApprove: realtimeApprovalItem?.status == "requires_approval" ? {
                        submitStandaloneApprovalDecision(.approving, approvalRequestId: approval.approvalRequestId)
                    } : nil,
                    onReject: realtimeApprovalItem?.status == "requires_approval" ? {
                        submitStandaloneApprovalDecision(.rejecting, approvalRequestId: approval.approvalRequestId)
                    } : nil
                )
                .environment(\.mailTrackingService, services.integrationService)
            }

            if let realtimeApprovalErrorMessage {
                Text(realtimeApprovalErrorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.orange.opacity(0.18), lineWidth: 1)
        }
    }

    private var endingContent: some View {
        VStack(spacing: 22) {
            Image(systemName: "phone.down.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.red)

            Text("Ending call")
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            Text("Wrapping up the live session.")
                .font(.subheadline)
                .foregroundStyle(Color.gaiaMutedText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var connectionErrorContent: some View {
        VStack(spacing: 18) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.orange)

            Text("Failed to connect")
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            Text(webSocketManager.catalog.unavailableReason ?? webSocketManager.liveState.error ?? "Please try the voice call again.")
                .font(.subheadline)
                .foregroundStyle(Color.gaiaMutedText)
                .multilineTextAlignment(.center)

            Button {
                Task { await prepareAndConnect(forceRefresh: true) }
            } label: {
                Text(refreshingModels ? "Checking models…" : "Retry")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .gaiaComposerGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .disabled(refreshingModels)
        }
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(callSurfaceFill)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .stroke(callSurfaceStroke, lineWidth: 1)
        }
    }

    private var connectingContent: some View {
        VStack(spacing: 20) {
            ProgressView()
                .progressViewStyle(.circular)
                .tint(Color.gaiaAccentBlue)
                .scaleEffect(1.25)

            Text(webSocketManager.isReconnecting ? "Reconnecting your call…" : "Connecting to voice…")
                .font(.headline)
                .foregroundStyle(.primary)

            Text(webSocketManager.liveState.error ?? "Getting ready to listen.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(callSurfaceFill)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .stroke(callSurfaceStroke, lineWidth: 1)
        }
    }

    private var callEndedBanner: some View {
        HStack(spacing: 14) {
            Image(systemName: "phone.down.circle.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.red)

            VStack(alignment: .leading, spacing: 2) {
                Text("Voice call ended")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("Duration \(formattedTime(endedCallDuration))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        }
    }

    private func toggleMute() {
        webSocketManager.isMuted.toggle()
        print(isMuted ? "[CallView] Muted" : "[CallView] Unmuted")
    }

    private func endCall() {
        guard !hasTriggeredExit else {
            return
        }

        hasTriggeredExit = true
        preparationGeneration = UUID()
        endedCallDuration = webSocketManager.callDuration

        withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
            showEndedBanner = true
        }

        print("[CallView] Ending call and disconnecting")
        webSocketManager.disconnect()
        realtimeApprovalItem = nil
        realtimeApprovalErrorMessage = nil
        realtimeApprovalDecisionInFlight = nil

        guard !webSocketManager.usesLive else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) {
            presentationMode.wrappedValue.dismiss()
            hasTriggeredExit = false
            showEndedBanner = false
            hasStartedConnection = false
        }
    }

    private func prepareAndConnect(forceRefresh: Bool = false) async {
        guard companion.call == nil else { companion.expanded = true; return }
        guard !refreshingModels else { return }
        let expected = preparationGeneration
        guard await loadModels(force: forceRefresh), expected == preparationGeneration,
              !Task.isCancelled, !hasTriggeredExit, !webSocketManager.isConnected else { return }
        guard webSocketManager.model != nil else {
            // Leave the failed call so the caller can refresh or choose a replacement.
            hasStartedConnection = false
            webSocketManager.dispose()
            webSocketManager.connectionError = false
            return
        }
        webSocketManager.connectionError = false
        hasStartedConnection = true
        webSocketManager.start(conversationId: nil, reasoningModel: webSocketManager.model?.isLive == true ? (taskModel?.id ?? settingsManager.selectedModel) : settingsManager.selectedModel,
            instructions: webSocketManager.model?.isLive == true ? settingsManager.instructions : settingsManager.resolvedRealtimeInstructions(),
            toolNames: settingsManager.realtimeUseSelectedTools ? settingsManager.selectedToolNames : nil,
            delegation: webSocketManager.model?.isLive == true && webSocketManager.model?.capabilities.delegatedWork == true
                ? callDelegation : nil,
            voiceInstructions: settingsManager.resolvedRealtimeInstructions(),
            handlers: makeStandaloneRealtimeHandlers())
    }

    @discardableResult
    private func loadModels(force: Bool = false) async -> Bool {
        do {
            try await webSocketManager.loadModels(provider: settingsManager.realtimeProvider,
                legacyModel: nil, voice: settingsManager.realtimeVoice, force: force,
                preferredLiveModel: settingsManager.callModelPreference, preferredLiveVoice: settingsManager.preferredLiveVoice)
            return true
        } catch {
            // Initial catalog failures belong to the picker. Retrying the lookup
            // must never start a call before the caller chooses Start.
            return false
        }
    }

    private func makeStandaloneRealtimeHandlers() -> RealtimeChatEventHandlers {
        RealtimeChatEventHandlers(
            onRealtimeContentItemUpdated: { _, _, contentItem, _ in
                guard let contentItem,
                      contentItem.type == "tool_invocation",
                      contentItem.functionName != "submit_tool_approval_decision" else {
                    return
                }

                updateStandaloneApprovalItem(contentItem)
            },
            onRealtimeMessageCompleted: { _, _, _, contentItems, _ in
                guard let contentItem = contentItems.first(where: {
                    $0.type == "tool_invocation"
                        && $0.functionName != "submit_tool_approval_decision"
                        && ($0.pendingApproval != nil || isMatchingStandaloneApprovalItem($0))
                }) else {
                    return
                }

                updateStandaloneApprovalItem(contentItem)
            }
        )
    }

    private func updateStandaloneApprovalItem(_ item: MessageContentItem) {
        guard item.pendingApproval != nil || isMatchingStandaloneApprovalItem(item) else {
            return
        }

        withAnimation(.snappy(duration: 0.22, extraBounce: 0.04)) {
            realtimeApprovalItem = item
            realtimeApprovalErrorMessage = nil
            if item.status != "requires_approval" {
                realtimeApprovalDecisionInFlight = nil
            }
        }
    }

    private func isMatchingStandaloneApprovalItem(_ item: MessageContentItem) -> Bool {
        guard let realtimeApprovalItem else {
            return false
        }

        if let left = realtimeApprovalItem.toolInvocationId,
           let right = item.toolInvocationId,
           left == right {
            return true
        }

        if let left = realtimeApprovalItem.contentItemId,
           let right = item.contentItemId,
           left == right {
            return true
        }

        return false
    }

    private func submitStandaloneApprovalDecision(_ decision: RunApprovalDecisionInFlight, approvalRequestId: String) {
        guard realtimeApprovalDecisionInFlight == nil, let item = realtimeApprovalItem,
              item.hasPendingToolApproval, let approval = item.pendingApproval,
              approval.approvalRequestId == approvalRequestId,
              decision != .approving || approval.approvalPreviewError == nil else {
            return
        }

        realtimeApprovalErrorMessage = nil
        realtimeApprovalDecisionInFlight = decision
        webSocketManager.sendRealtimeToolApprovalDecision(
            approvalRequestId: approvalRequestId,
            decision: decision
        ) { error in
            guard let error else {
                return
            }

            realtimeApprovalDecisionInFlight = nil
            realtimeApprovalErrorMessage = error.localizedDescription
        }
    }

    func formattedTime(_ timeInterval: TimeInterval) -> String {
        let minutes = Int(timeInterval) / 60
        let seconds = Int(timeInterval) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

/// Assistant speech and the local microphone are independent. Keep the
/// microphone state visible through short pauses in GAIA's speech.
private struct CompanionCallStatus: View {
    let speaking: Bool
    let microphoneMuted: Bool
    let outputMuted: Bool
    let duration: String
    @State private var holdingSpeech = false

    private var activity: String {
        if outputMuted { return "Speaker muted" }
        if speaking || holdingSpeech { return "GAIA is speaking" }
        return microphoneMuted ? "In call" : "Listening"
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(activity).font(.title3.weight(.semibold))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { details }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 6) { details }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .task(id: speaking && !outputMuted) {
            if speaking && !outputMuted {
                holdingSpeech = true
            } else if holdingSpeech {
                // The level can drop below the speech threshold between words.
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                holdingSpeech = false
            }
        }
    }

    @ViewBuilder private var details: some View {
        if microphoneMuted {
            Label("Microphone muted", systemImage: "mic.slash.fill")
        }
        Text(duration).monospacedDigit()
            .accessibilityLabel("Call duration").accessibilityValue(duration)
    }
}

/// Presentation only. The parent owns the realtime session and all call actions.
struct VoiceCallActiveContent: View {
    let inputLevel: CGFloat
    let assistantLevel: CGFloat
    let isAssistantSpeaking: Bool
    let isMuted: Bool
    let duration: String
    var connectionLabel: String = "Realtime"
    var showsConnectionDetails = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var detailsExpanded = false

    private var status: String {
        if isAssistantSpeaking { return "GAIA is speaking" }
        if isMuted { return "Microphone muted" }
        return inputLevel >= 0.12 ? "You're speaking" : "Listening to you"
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        Text("Voice with GAIA").font(.title2.weight(.semibold))
                        if !showsConnectionDetails {
                            Text(verbatim: connectionLabel).font(.subheadline)
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        Text(duration).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            .accessibilityLabel("Call duration").accessibilityValue(duration)
                    }.padding(.top, 16)
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize {
                        AudioVisualizerView(inputLevel: inputLevel, assistantLevel: assistantLevel,
                            isAssistantSpeaking: isAssistantSpeaking, isMuted: isMuted,
                            height: min(detailsExpanded ? 180 : 280, max(140, geometry.size.height * (detailsExpanded ? 0.28 : 0.45))))
                    }
                    VStack(spacing: 8) {
                        Text(status).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        if !typeSize.isAccessibilitySize {
                            Text(isMuted ? "Unmute when you're ready to speak." : "Talk naturally. You can interrupt GAIA at any time.")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                    }
                    Spacer(minLength: 0)
                    if showsConnectionDetails {
                        DisclosureGroup("Connection details", isExpanded: $detailsExpanded) {
                            VStack(spacing: 12) {
                                LabeledContent("Connection", value: connectionLabel)
                                LabeledContent("Microphone", value: isMuted ? "Muted" : "Active")
                                LabeledContent("Input level", value: "\(Int(min(max(inputLevel, 0), 1) * 100))%")
                                LabeledContent("GAIA audio", value: isAssistantSpeaking ? "\(Int(min(max(assistantLevel, 0), 1) * 100))%" : "Idle")
                            }.font(.subheadline).foregroundStyle(.secondary).padding(.top, 12)
                        }.font(.subheadline).padding(16)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? nil : geometry.size.height)
                .padding(.bottom, 8)
            }.scrollIndicators(.hidden).clipped()
        }
    }
}

struct VoiceCallControlDock: View {
    let isMuted: Bool
    let isEnding: Bool
    let onMute: () -> Void
    let onEnd: () -> Void
    var isOutputMuted = false
    var onOutputMute: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onMute) {
                actionLabel(isMuted ? "Unmute" : "Mute", icon: isMuted ? "mic.slash.fill" : "mic.fill")
                    .foregroundStyle(isMuted ? VoiceDetailStyle.attention : Color.primary)
                    .background(Color.gaiaSurfacePrimary, in: RoundedRectangle(cornerRadius: 20))
            }
            .accessibilityLabel(isMuted ? "Unmute microphone" : "Mute microphone")
            .accessibilityIdentifier("voice.call.microphone")
            if let onOutputMute {
                Button(action: onOutputMute) {
                    Image(systemName: isOutputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 56, height: 56)
                        .foregroundStyle(isOutputMuted ? VoiceDetailStyle.attention : Color.primary)
                        .background(Color.gaiaSurfacePrimary, in: RoundedRectangle(cornerRadius: 20))
                }
                .accessibilityLabel(isOutputMuted ? "Unmute output" : "Mute output")
                .accessibilityIdentifier("voice.call.output")
            }
            Button(role: .destructive, action: onEnd) {
                actionLabel(isEnding ? "Ending…" : "End Call", icon: "phone.down.fill")
                    .foregroundStyle(.white)
                    .background(VoiceDetailStyle.destructive, in: RoundedRectangle(cornerRadius: 20))
            }
            .accessibilityIdentifier("voice.call.end")
        }
        .font(.headline)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .buttonStyle(.plain)
        .disabled(isEnding)
        .padding(.vertical, 4)
        .background { Color(uiColor: .systemGroupedBackground).ignoresSafeArea(edges: .bottom) }
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: icon).fixedSize()
            Label(title, systemImage: icon).labelStyle(.iconOnly)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 56)
    }
}

/// An explicit choice for this call; global chat preferences remain owned by Settings.
private struct VoiceTaskModelSelection: View {
    let services: ServiceBundle
    let selectedId: String
    let select: (Model) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var models: [IdentifiableModel] = []
    @State private var search = ""
    @State private var loading = true
    @State private var failed = false

    private var filtered: [IdentifiableModel] {
        models.filter { entry in
            entry.model.inputModalities?.contains("text") != false &&
            entry.model.outputModalities?.contains("text") != false &&
            (search.isEmpty || "\(entry.model.name) \(entry.model.provider) \(entry.id)".localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        List {
            Section {
                Text("This model handles tasks and image analysis during your call.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if loading { ProgressView("Loading task models…") }
            else if failed {
                Text("Task models could not be loaded.").foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }
            } else {
                ForEach(filtered) { entry in
                    Button {
                        select(entry.model)
                        dismiss()
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.model.name).foregroundStyle(.primary)
                                Text(entry.model.provider).font(.caption).foregroundStyle(.secondary)
                                if entry.model.inputModalities?.contains("image") == true {
                                    Label("Accepts images", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            if entry.id == selectedId { Image(systemName: "checkmark").accessibilityLabel("Selected") }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("voice.call.taskModel.choice.\(entry.id)")
                }
                if filtered.isEmpty { Text("No matching models.").foregroundStyle(.secondary) }
            }
        }.navigationTitle("Task model").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Find a task model")
            .task { await load() }
    }

    private func load() async {
        loading = true; failed = false
        do {
            let catalog = try await services.modelService.fetchModels()
            guard !Task.isCancelled else { return }
            models = catalog; loading = false
        } catch {
            guard !Task.isCancelled else { return }
            failed = true; loading = false
        }
    }
}
