import GaiaSDK
import Foundation
import SwiftUI

@MainActor
final class AppSessionStore: ObservableObject {
    private enum UserEventHydrationFamily: String {
        case conversation
        case notification
    }

    @Published private(set) var conversations: [Chat] = [] {
        didSet { duplicateTitleOrdinals = nil }
    }
    private var duplicateTitleOrdinals: [String: Int]?

    /// Distinguish matching titles without exposing IDs or changing the stored title.
    /// Compute once per summary list, before search, pin grouping or activity sorting.
    func displayTitle(for chat: Chat) -> String {
        if duplicateTitleOrdinals == nil {
            let groups = Dictionary(grouping: conversations) {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            var ordinals = [String: Int]()
            for group in groups.values where group.count > 1 {
                // A newly created conversation must not renumber its older namesakes.
                // Legacy summaries with no creation time use the stable ID tie breaker.
                var ordered: [(created: Date, id: String)] = group.map { ($0.createdDate ?? .distantPast, $0.id) }
                ordered.sort { left, right in
                    if left.created == right.created { return left.id < right.id }
                    return left.created < right.created
                }
                for (index, item) in ordered.enumerated() {
                    ordinals[item.id] = index + 1
                }
            }
            duplicateTitleOrdinals = ordinals
        }
        guard let number = duplicateTitleOrdinals?[chat.id] else { return chat.title }
        return String(localized: "\(chat.title) (\(number))")
    }

    func conversations(matching query: String) -> [Chat] {
        let terms = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !terms.isEmpty else { return conversations }
        // Search the same title a person sees in both Chats and a source link.
        return conversations.filter { displayTitle(for: $0).localizedStandardContains(terms) }
    }

    @Published private(set) var pendingPins = [String: Bool]()
    @Published var pinNotice: String?
    @Published private(set) var deletingChats = false
    @Published var deletionNotice: String?
    private var proposedDeletion: UUID?
    @Published private(set) var notifications: [AppNotification] = []
    @Published private(set) var unreadNotificationCount: Int = 0
    @Published private(set) var notificationPreferences: NotificationPreferences?
    @Published private(set) var activityRefreshID = UUID()

    func invalidateActivity() {
        activityRefreshID = UUID()
    }

    @Published private(set) var insightsRefreshID = UUID()
    @Published private(set) var insightReviewRefreshID = UUID()
    @Published private(set) var insightPolicyRefreshID = UUID()

    func invalidateInsights() {
        insightsRefreshID = UUID()
    }

    func applyInsightChange(_ event: UserEvent, replayed: Bool) {
        guard event.family == "insight", event.type == "insight.changed", !replayed else { return }
        switch event.payload.objectValue?["reason"]?.stringValue {
        case "review":
            insightReviewRefreshID = UUID()
            return
        case "items":
            break
        default:
            // Preference changes, withdrawals and unrecognized reasons invalidate consent.
            insightPolicyRefreshID = UUID()
            NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
        }
        invalidateInsights()
    }

    func insightNotificationsAvailable() async -> Bool {
        guard let services else { return false }
        let status = try? await services.insights.status()
        return self.services?.notificationService === services.notificationService && status?.allowsNotifications == true
    }
    @Published private(set) var availableTools: [ToolInfo] = []
    @Published private(set) var interactiveAccount: String?
    private var toolsGeneration = UUID()
    @Published private(set) var isSessionConnected = false
    @Published private(set) var lastSessionEventAt: Date?
    @Published private(set) var lastSessionSequence: Int?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var showingArchivedNotifications = false
    @Published private(set) var areConversationSummariesHydrated = false
    @Published private(set) var areNotificationsHydrated = false
    private(set) var activeConversationId: String?
    private var presentedVoiceConversation: (id: String, owner: UUID)?

    private var presentedConversationId: String? {
        presentedVoiceConversation?.id ?? activeConversationId
    }

    private let credentials: OAuthCredentialState
    private(set) var services: ServiceBundle?
    private var configuredServicesKey: ObjectIdentifier?
    private var conversationSession = UUID()
    private var deletedConversationIds: Set<String> = []
    private var sessionChannelTask: Task<Void, Never>?
    private var userEventCursors = UserEventCursors()
    private var userEventHydrationReady: Set<UserEventHydrationFamily> = []
    private var isInitialShellHydrationInFlight = false
    private var inflightReadSequences: [String: Int] = [:]
    private var acknowledgedReadSequences: [String: Int] = [:]
    private var localUserMessageActivities: [String: LocalConversationActivity] = [:]
    private var pushObserverTokens: [NSObjectProtocol] = []
    private let reconnectDelaysNanoseconds: [UInt64] = [1_000_000_000, 2_000_000_000, 5_000_000_000]
    private let notificationsFetchLimit = 100

    init(credentials: OAuthCredentialState = .shared) {
        self.credentials = credentials
        registerPushObserversIfNeeded()
    }

    #if DEBUG && targetEnvironment(simulator)
    func attachContinuityFixture(_ fixture: ServiceBundle) {
        services = fixture
    }
    #endif

    func configure(with services: ServiceBundle?) {
        guard let services else {
            if self.services != nil { clear() }
            return
        }

        let nextConfigurationKey = ObjectIdentifier(services.userEventsService)

        if configuredServicesKey == nextConfigurationKey {
            print("[AppSessionStore] configure skipped because services are already configured")
            return
        }

        if configuredServicesKey != nil { clear() }
        print("[AppSessionStore] configure starting session bootstrap")
        userEventCursors = UserEventCursors()
        conversationSession = UUID()
        deletedConversationIds.removeAll()
        pendingPins.removeAll()
        pinNotice = nil
        proposedDeletion = nil
        deletingChats = false
        deletionNotice = nil
        configuredServicesKey = nextConfigurationKey
        interactiveAccount = nil
        availableTools = []
        self.services = services
        notificationPreferences = nil
        PushNotificationManager.shared.bind(services.notificationService)
        NativeImageExports.cleanupExpired()
        GoogleDownloadExport.cleanupExpired()
        userEventHydrationReady = []
        isInitialShellHydrationInFlight = true
        areConversationSummariesHydrated = false
        areNotificationsHydrated = false
        Task {
            await services.userEventsService.disconnect()
        }
        sessionChannelTask?.cancel()
        sessionChannelTask = nil

        // The in-app event stream can start even while the system permission prompt is open.
        Task { await refreshNotificationPreferences() }
        Task {
            await refreshAll()
            guard configuredServicesKey == nextConfigurationKey else {
                return
            }
            isInitialShellHydrationInFlight = false
            await maybeStartSessionChannelAfterHydration(using: services)
        }
    }

    func clear() {
        NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
        invalidateInsights()
        conversationSession = UUID()
        deletedConversationIds.removeAll()
        pendingPins.removeAll()
        pinNotice = nil
        proposedDeletion = nil
        deletingChats = false
        deletionNotice = nil
        services?.mediaLibraryService.cancelImageReads()
        services?.mediaLibraryService.renders.reset()
        MediaPlaybackFiles.clear()
        NativeImageExports.cleanupExpired(all: true)
        GoogleDownloadExport.cleanupExpired(all: true)
        sessionChannelTask?.cancel()
        sessionChannelTask = nil
        if let services {
            Task {
                await services.userEventsService.disconnect()
            }
        }
        PushNotificationManager.shared.bind(nil)
        services = nil
        configuredServicesKey = nil
        interactiveAccount = nil
        conversations = []
        notifications = []
        unreadNotificationCount = 0
        notificationPreferences = nil
        availableTools = []
        isSessionConnected = false
        lastSessionEventAt = nil
        lastSessionSequence = nil
        userEventCursors = UserEventCursors()
        userEventHydrationReady = []
        isInitialShellHydrationInFlight = false
        areConversationSummariesHydrated = false
        areNotificationsHydrated = false
        activeConversationId = nil
        presentedVoiceConversation = nil
        showingArchivedNotifications = false
        PushNotificationManager.shared.setActiveConversation(nil)
        inflightReadSequences = [:]
        acknowledgedReadSequences = [:]
        localUserMessageActivities = [:]
        lastErrorMessage = nil
    }

    func setActiveConversation(_ conversationId: String?) {
        activeConversationId = conversationId
        publishConversationPresence()
    }

    func restoreActiveConversationIfVacant(_ conversationId: String?) {
        guard activeConversationId == nil, let conversationId else { return }
        setActiveConversation(conversationId)
    }

    func setPresentedVoiceConversation(_ conversationId: String?, owner: UUID) {
        if let conversationId {
            presentedVoiceConversation = (conversationId, owner)
        } else {
            guard presentedVoiceConversation?.owner == owner else { return }
            presentedVoiceConversation = nil
        }
        publishConversationPresence()
    }

    private func publishConversationPresence() {
        let conversationId = presentedConversationId
        PushNotificationManager.shared.setActiveConversation(conversationId)
        guard let service = services?.userEventsService else { return }
        Task {
            guard services?.userEventsService === service, presentedConversationId == conversationId else { return }
            await service.updateActiveConversation(conversationId)
        }
    }

    func handleScenePhaseChange(_ scenePhase: ScenePhase) {
        let nextAppState: SessionPresenceAppState

        switch scenePhase {
        case .active:
            nextAppState = .foreground
        case .inactive:
            nextAppState = .inactive
        case .background:
            nextAppState = .background
        @unknown default:
            nextAppState = .inactive
        }

        guard let services else { return }
        Task {
            await services.userEventsService.updatePresenceAppState(nextAppState)
        }
    }

    func recordLocalUserMessage(_ activity: LocalConversationActivity) {
        guard !deletedConversationIds.contains(activity.conversationId) else { return }
        localUserMessageActivities[activity.conversationId] = activity

        if let index = conversations.firstIndex(where: { $0.id == activity.conversationId }) {
            let current = conversations[index]

            conversations[index] = Chat(
                id: current.id,
                title: current.title,
                model: current.model,
                createdAt: current.createdAt,
                lastActivityAt: activity.activityAt,
                lastActivityType: "user_message",
                summaryVersion: current.summaryVersion,
                lastReadMessageSequence: current.lastReadMessageSequence,
                latestMessageSequence: current.latestMessageSequence,
                hasUnread: current.hasUnread,
                pinRevision: current.pinRevision, pinnedAt: current.pinnedAt,
                messagePagingSupported: current.messagePagingSupported,
                userId: current.userId,
                instructions: current.instructions,
                includesInstructions: current.includesInstructions,
                instructionsVersion: current.instructionsVersion,
                assistantId: activity.assistantId ?? current.assistantId,
                projectId: current.projectId,
                source: current.source,
                sourceConversationId: current.sourceConversationId,
                tools: current.tools,
                fresh: current.fresh, workUpdates: current.workUpdates, delegation: current.delegation
            )
        } else {
            conversations.append(
                Chat(
                    id: activity.conversationId,
                    title: activity.title,
                    model: activity.model,
                    createdAt: activity.createdAt,
                    lastActivityAt: activity.activityAt,
                    lastActivityType: "user_message",
                    summaryVersion: nil,
                    lastReadMessageSequence: 0,
                    latestMessageSequence: 0,
                    hasUnread: false,
                    userId: nil,
                    instructions: nil,
                    includesInstructions: false,
                    assistantId: activity.assistantId,
                    source: nil,
                    sourceConversationId: nil,
                    tools: nil
                )
            )
        }

        conversations = sortConversations(conversations)
    }

    func resumeSessionIfNeeded() {
        guard services != nil, sessionChannelTask == nil else {
            return
        }

        guard !isInitialShellHydrationInFlight else {
            return
        }

        guard hasRequiredHydrationForSessionStart() else {
            guard let services else { return }
            let currentConfigurationKey = configuredServicesKey

            isInitialShellHydrationInFlight = true
            Task {
                await refreshMissingSessionHydrationFamilies()
                guard self.configuredServicesKey == currentConfigurationKey else {
                    return
                }
                self.isInitialShellHydrationInFlight = false
                await self.maybeStartSessionChannelAfterHydration(using: services)
            }
            return
        }

        startSessionChannel()
    }

    func refreshAll() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.refreshConversations() }
            group.addTask { await self.refreshNotifications() }
            group.addTask { await self.refreshTools() }
        }
    }

    private func clearTransientSessionErrorIfNeeded() {
        guard let lastErrorMessage else {
            return
        }

        let normalizedMessage = lastErrorMessage.lowercased()
        let transientIndicators = [
            "socket is not connected",
            "network connection was lost",
            "software caused connection abort",
            "broken pipe",
            "connection reset by peer",
            "operation could not be completed"
        ]

        if transientIndicators.contains(where: normalizedMessage.contains) {
            self.lastErrorMessage = nil
        }
    }

    struct ConversationLoadContext {
        fileprivate let id: String
        fileprivate let authority: UUID
        fileprivate let session: UUID
    }

    func beginConversationLoad(_ id: String, authority: UUID) throws -> ConversationLoadContext {
        let context = ConversationLoadContext(id: id, authority: authority, session: conversationSession)
        try validateConversationLoad(context)
        return context
    }

    /// Revalidate after every asynchronous preparation step before presenting a chat.
    func validateConversationLoad(_ context: ConversationLoadContext) throws {
        try Task.checkCancellation()
        guard credentials.snapshot().authority == context.authority,
              conversationSession == context.session,
              !deletedConversationIds.contains(context.id) else { throw CancellationError() }
    }

    func hydrateConversation(
        _ id: String, using service: any ConversationPolicyServing, authority: UUID,
        validate: (Chat) throws -> Void = { _ in /* No extra validation by default. */ }
    ) async throws -> Chat {
        let context = try beginConversationLoad(id, authority: authority)
        let chat = try await service.fetchChat(chatId: id)
        try validateConversationLoad(context)
        guard chat.id == id else { throw NetworkError.invalidResponse }
        try validate(chat)
        upsertConversation(chat, mergingDetail: true)
        let current = conversation(withId: id) ?? chat
        try validate(current)
        return current
    }

    struct ChatDeletion: Identifiable {
        let id = UUID()
        let ids: [String]
        let query: String
        fileprivate let session: UUID
        fileprivate let authority: UUID
    }

    func prepareDeletion(selected: Set<String>, matching query: String) -> ChatDeletion? {
        let ids = conversations(matching: query).map(\.id).filter(selected.contains)
        guard !ids.isEmpty, !deletingChats else { return nil }
        let proposal = ChatDeletion(ids: ids, query: query, session: conversationSession,
                                    authority: credentials.currentAuthority)
        proposedDeletion = proposal.id
        return proposal
    }

    func cancelDeletion(_ proposal: ChatDeletion) {
        if proposedDeletion == proposal.id { proposedDeletion = nil }
    }

    /// Consume the confirmation once. Never retry an uncertain deletion or
    /// continue deleting other chats after an account switch or failed request.
    func deleteChats(_ proposal: ChatDeletion, using client: ConversationsClient) async -> Bool {
        guard proposedDeletion == proposal.id, !deletingChats else { return false }
        proposedDeletion = nil
        deletingChats = true
        defer { if conversationSession == proposal.session { deletingChats = false } }
        func current() -> Bool {
            conversationSession == proposal.session && credentials.currentAuthority == proposal.authority
        }

        for id in proposal.ids {
            guard current(), !Task.isCancelled else { return false }
            if deletedConversationIds.contains(id) { continue }
            guard conversations(matching: proposal.query).contains(where: { $0.id == id }) else {
                deletionNotice = String(localized: "The list changed. Review the remaining chats before trying again.")
                return false
            }
            do {
                try await client.deleteConversation(chatId: id) { [credentials] in
                    credentials.currentAuthority == proposal.authority
                }
                guard current() else { return false }
                if !deletedConversationIds.contains(id) { removeConversation(id) }
            } catch {
                if current() && !Task.isCancelled {
                    deletionNotice = String(localized: "Couldn’t confirm a deletion. Processing stopped. Refresh Chats to see what remains.")
                }
                return false
            }
        }
        return true
    }

    func setPin(_ id: String, pinned: Bool, using client: ConversationsClient? = nil) async {
        guard pendingPins[id] == nil, let client = client ?? services?.conversationService,
              let chat = conversation(withId: id), let owner = chat.userId,
              let revision = chat.pinRevision, chat.isPinned != pinned else { return }
        let session = conversationSession
        let authority = credentials.currentAuthority
        func stillCurrent() -> Bool {
            guard session == conversationSession, authority == credentials.currentAuthority,
                  pendingPins[id] == pinned, let current = conversation(withId: id) else { return false }
            return current.userId == owner && current.pinRevision != nil
        }

        pendingPins[id] = pinned
        defer { if session == conversationSession { pendingPins[id] = nil } }
        do {
            let saved = try await client.setPin(chatId: id, pinned: pinned, pinRevision: revision)
            guard stillCurrent(), let index = conversations.firstIndex(where: { $0.id == id }) else { return }
            conversations[index] = conversations[index].mergingPinReceipt(saved)
        } catch {
            // A timeout may have followed a successful commit. Re-read once, never replay the write.
            guard stillCurrent() else { return }
            await refreshConversations()
            guard stillCurrent(), conversation(withId: id)?.isPinned != pinned else { return }
            pinNotice = String(localized: "Couldn’t confirm this change. Refresh Chats before trying again.")
        }
    }

    func refreshConversations() async {
        guard let services else { return }
        let authority = credentials.snapshot().authority
        let session = conversationSession

        do {
            let response = try await services.conversationService.fetchConversationList()
            guard credentials.snapshot().authority == authority, conversationSession == session,
                  response.continuation.userEvents.cursor >= (userEventCursors.conversation ?? 0) else { return }
            applyConversationList(response.conversations)
            userEventCursors.conversation = response.continuation.userEvents.cursor
            userEventHydrationReady.insert(.conversation)
            areConversationSummariesHydrated = true
            updateLastSessionSequenceFromCursors()
        } catch {
            guard credentials.snapshot().authority == authority,
                  conversationSession == session else { return }
            lastErrorMessage = error.localizedDescription
        }
    }

    func applyConversationList(_ summaries: [Chat]) {
        let currentById = Dictionary(conversations.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let unique = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { previous, next in
            (previous.summaryVersion ?? 0) > (next.summaryVersion ?? 0) ? previous : next
        })
        var seen = Set<String>()
        let ordered = summaries.compactMap { item -> Chat? in
            guard seen.insert(item.id).inserted, !deletedConversationIds.contains(item.id) else { return nil }
            return unique[item.id]
        }
        conversations = sortConversations(ordered.map { summary in
            let current = currentById[summary.id]
            if let current, let currentVersion = current.summaryVersion,
               let incomingVersion = summary.summaryVersion,
               currentVersion > incomingVersion {
                return current
            }
            VoiceSessionManager.recheckPolicy(for: summary)
            return normalizeConversationForLocalUserMessage(summary.preservingOmittedInstructions(from: current)
                .reconcilingCapabilities(with: current, fullList: true))
        })
    }

    func setShowingArchivedNotifications(_ showingArchivedNotifications: Bool) async {
        self.showingArchivedNotifications = showingArchivedNotifications
        await refreshNotifications(includeArchived: showingArchivedNotifications)
    }

    func refreshNotifications(includeArchived: Bool? = nil) async {
        guard let services else { return }

        let resolvedIncludeArchived = includeArchived ?? showingArchivedNotifications
        showingArchivedNotifications = resolvedIncludeArchived
        do {
            let response = try await services.notificationService.listNotifications(
                includeArchived: resolvedIncludeArchived,
                limit: notificationsFetchLimit
            )
            guard self.services?.notificationService === services.notificationService else { return }
            notifications = sortNotifications(response.notifications)
            setUnreadNotificationCount(
                response.unreadCount,
                source: "refreshNotifications(includeArchived=\(resolvedIncludeArchived))"
            )
            userEventCursors.notification = response.continuation.userEvents.cursor
            userEventHydrationReady.insert(.notification)
            areNotificationsHydrated = true
            updateLastSessionSequenceFromCursors()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func refreshNotificationPreferences() async {
        guard let services else { return }

        async let preferences = services.notificationService.getNotificationPreferences()
        async let config = try? services.notificationService.getPushConfig()
        let pushConfig = await config
        guard self.services?.notificationService === services.notificationService else { return }
        let manager = PushNotificationManager.shared
        manager.apply(pushConfig?.apns, for: services.notificationService)
        do {
            let loaded = try await preferences
            guard self.services?.notificationService === services.notificationService else { return }
            notificationPreferences = loaded
            await manager.syncIfNeeded(notificationService: services.notificationService, preferences: loaded)
        } catch {
            guard self.services?.notificationService === services.notificationService else { return }
            lastErrorMessage = error.localizedDescription
        }
    }

    func refreshTools() async {
        guard let services else { return }

        let request = UUID()
        toolsGeneration = request
        do {
            let tools = try await services.toolService.listTools()
            guard toolsGeneration == request, self.services?.toolService === services.toolService else { return }
            interactiveAccount = SettingsManager.offersAnswers(tools) ? AppConfig.answerScope : nil
            availableTools = SettingsManager.ordinaryTools(tools)
        } catch {
            guard toolsGeneration == request, self.services?.toolService === services.toolService else { return }
            interactiveAccount = nil
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateNotificationChannelPreference(category: String, channel: String, enabled: Bool) async {
        guard let services else { return }

        if category == "insights" && enabled {
            guard await insightNotificationsAvailable(), self.services?.notificationService === services.notificationService else { return }
        }
        if channel == "push" && enabled {
            let granted = await PushNotificationManager.shared.ensureAuthorizedForRemoteNotifications()
            guard self.services?.notificationService === services.notificationService else { return }
            guard granted else {
                lastErrorMessage = PushNotificationManager.shared.lastErrorMessage ?? "Push notification permission was not granted."
                return
            }
        }

        guard self.services?.notificationService === services.notificationService else { return }
        let request = UpdateNotificationPreferencesRequest(
            categories: [
                category: PartialNotificationChannelPreference(
                    toast: channel == "toast" ? enabled : nil,
                    push: channel == "push" ? enabled : nil
                )
            ]
        )

        do {
            let updated = try await services.notificationService.updateNotificationPreferences(request)
            guard self.services?.notificationService === services.notificationService else { return }
            notificationPreferences = updated
            if category == "insights" { invalidateInsights() }
            await PushNotificationManager.shared.syncIfNeeded(
                notificationService: services.notificationService,
                preferences: notificationPreferences
            )
        } catch {
            guard self.services?.notificationService === services.notificationService else { return }
            lastErrorMessage = error.localizedDescription
        }
    }

    func markNotificationRead(_ notificationId: String) async {
        guard let services else { return }

        do {
            let notification = try await services.notificationService.markNotificationRead(notificationId)
            guard self.services?.notificationService === services.notificationService else { return }
            upsertNotification(notification)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func markAllNotificationsRead() async {
        guard let services else { return }

        do {
            let response = try await services.notificationService.markAllNotificationsRead()
            markAllNotificationsReadInState(updatedAt: response.updatedAt, unreadCount: response.unreadCount)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func markNotificationUnread(_ notificationId: String) async {
        guard let services else { return }

        do {
            let notification = try await services.notificationService.markNotificationUnread(notificationId)
            upsertNotification(notification)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func archiveNotification(_ notificationId: String) async {
        guard let services else { return }

        do {
            let notification = try await services.notificationService.archiveNotification(notificationId)
            upsertNotification(notification)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func markNotificationsRead(_ notificationIds: [String]) async {
        let unreadIds = notificationIds.filter { notificationId in
            notifications.first(where: { $0.id == notificationId })?.read == false
        }

        guard !unreadIds.isEmpty else {
            return
        }

        for notificationId in unreadIds {
            await markNotificationRead(notificationId)
        }
    }

    func archiveNotifications(_ notificationIds: [String]) async {
        let unarchivedIds = notificationIds.filter { notificationId in
            notifications.first(where: { $0.id == notificationId })?.archived == false
        }

        guard !unarchivedIds.isEmpty else {
            return
        }

        for notificationId in unarchivedIds {
            await archiveNotification(notificationId)
        }
    }

    func deleteNotification(_ notificationId: String) async {
        guard let services else { return }

        do {
            let removedNotification = notifications.first(where: { $0.id == notificationId })
            try await services.notificationService.deleteNotification(notificationId)
            notifications.removeAll { $0.id == notificationId }
            if let removedNotification {
                unreadNotificationCount = max(0, unreadNotificationCount - unreadContribution(for: removedNotification))
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteNotifications(_ notificationIds: [String]) async {
        guard !notificationIds.isEmpty else {
            return
        }

        for notificationId in notificationIds {
            await deleteNotification(notificationId)
        }
    }

    func markConversationRead(_ conversationId: String, readThroughSequence: Int) async {
        guard activeConversationId == conversationId, let services, readThroughSequence > 0 else { return }
        let session = conversationSession
        let authority = credentials.snapshot().authority
        let resolvedReadThroughSequence = readThroughSequence
        if let acknowledged = acknowledgedReadSequences[conversationId],
           acknowledged >= resolvedReadThroughSequence {
            return
        }

        if let inflight = inflightReadSequences[conversationId],
           inflight >= resolvedReadThroughSequence {
            return
        }

        if let snapshot = conversation(withId: conversationId),
           snapshot.hasUnread == false,
           let lastRead = snapshot.lastReadMessageSequence,
           lastRead >= resolvedReadThroughSequence {
            return
        }

        inflightReadSequences[conversationId] = resolvedReadThroughSequence

        do {
            let receipt = try await services.conversationService.markConversationRead(
                conversationId: conversationId,
                readThroughSequence: resolvedReadThroughSequence
            )
            guard conversationSession == session, credentials.snapshot().authority == authority,
                  !deletedConversationIds.contains(conversationId) else { return }
            guard receipt.conversationId == conversationId else { throw NetworkError.invalidResponse }
            let confirmedReadSequence = receipt.lastReadMessageSequence ?? resolvedReadThroughSequence
            acknowledgedReadSequences[conversationId] = max(
                acknowledgedReadSequences[conversationId] ?? 0,
                confirmedReadSequence
            )

            if inflightReadSequences[conversationId] == resolvedReadThroughSequence {
                inflightReadSequences.removeValue(forKey: conversationId)
            }

            applyConversationReadState(conversationId, readThroughSequence: confirmedReadSequence)
        } catch {
            guard conversationSession == session, credentials.snapshot().authority == authority else { return }
            if inflightReadSequences[conversationId] == resolvedReadThroughSequence {
                inflightReadSequences.removeValue(forKey: conversationId)
            }

            lastErrorMessage = error.localizedDescription
        }
    }

    func markNotificationsReadForConversation(_ conversationId: String) async {
        let matchingNotificationIds = notifications
            .filter { !$0.read && !$0.archived && notification($0, targetsConversationId: conversationId) }
            .map(\.id)

        guard !matchingNotificationIds.isEmpty else {
            return
        }

        for notificationId in matchingNotificationIds {
            await markNotificationRead(notificationId)
        }
    }

    private func startSessionChannel() {
        guard let services else { return }
        guard sessionChannelTask == nil else {
            print("[AppSessionStore] startSessionChannel skipped because a session task is already running")
            return
        }

        print("[AppSessionStore] startSessionChannel launching session task")

        sessionChannelTask = Task {
            var attempt = 0

            while !Task.isCancelled {
                do {
                    print("[AppSessionStore] session channel connect attempt \(attempt + 1)")
                    let resumeCursors = userEventCursors.subscription
                    let result = try await services.userEventsService.streamMeEvents(
                        cursors: resumeCursors,
                        handlers: UserEventStreamHandlers(
                            onEvent: { [weak self] event, metadata in
                                guard let self, self.services?.userEventsService === services.userEventsService else { return }
                                if event.family == "insight", event.sequence <= (self.userEventCursors.insight ?? 0) { return }
                                self.userEventCursors = self.userEventCursors.updating(family: event.family, sequence: event.sequence)
                                self.lastSessionSequence = max(self.lastSessionSequence ?? 0, event.sequence)
                                self.lastSessionEventAt = Date()
                                await self.applyUserEvent(event, delivery: metadata)
                            },
                            onReplayCompleted: { [weak self] replayStatus in
                                guard let self, self.services?.userEventsService === services.userEventsService else { return }
                                await self.handleUserEventsReplayCompleted(replayStatus)
                            },
                            onConnectionStateChanged: { [weak self] isConnected in
                                guard let self, self.services?.userEventsService === services.userEventsService else { return }
                                print("[AppSessionStore] session connection state changed isConnected=\(isConnected)")
                                self.isSessionConnected = isConnected
                                if isConnected {
                                    self.clearTransientSessionErrorIfNeeded()
                                }
                            }
                        )
                    )

                    guard self.services?.userEventsService === services.userEventsService else { return }
                    if let resultCursors = result.cursors { userEventCursors = userEventCursors.merging(resultCursors) }

                    if let lastSequence = result.lastSequence {
                        lastSessionSequence = max(lastSessionSequence ?? 0, lastSequence)
                    }

                    isSessionConnected = false
                    print("[AppSessionStore] session channel loop completed; resetting reconnect attempt counter")
                    attempt = 0
                } catch is CancellationError {
                    print("[AppSessionStore] session channel task cancelled")
                    break
                } catch {
                    guard self.services?.userEventsService === services.userEventsService else { return }
                    isSessionConnected = false
                    lastErrorMessage = error.localizedDescription

                    let delay = reconnectDelaysNanoseconds[min(attempt, reconnectDelaysNanoseconds.count - 1)]
                    attempt += 1
                    print("[AppSessionStore] session channel failed; retrying in \(Double(delay) / 1_000_000_000)s error=\(error.localizedDescription)")

                    do {
                        try await Task.sleep(nanoseconds: delay)
                    } catch {
                        break
                    }
                }
            }

            if self.services?.userEventsService === services.userEventsService {
                isSessionConnected = false
                sessionChannelTask = nil
            }
        }
    }

    private func hasRequiredHydrationForSessionStart() -> Bool {
        userEventHydrationReady.contains(.conversation) && userEventHydrationReady.contains(.notification)
    }

    private func refreshMissingSessionHydrationFamilies() async {
        await withTaskGroup(of: Void.self) { group in
            if !userEventHydrationReady.contains(.conversation) {
                group.addTask { await self.refreshConversations() }
            }

            if !userEventHydrationReady.contains(.notification) {
                group.addTask { await self.refreshNotifications() }
            }
        }
    }

    private func maybeStartSessionChannelAfterHydration(using _: ServiceBundle) async {
        guard hasRequiredHydrationForSessionStart() else {
            print(
                "[AppSessionStore] deferring session start until shell hydration is ready conversationReady=\(userEventHydrationReady.contains(.conversation)) notificationReady=\(userEventHydrationReady.contains(.notification))"
            )
            return
        }

        startSessionChannel()
    }

    private func applyUserEvent(_ event: UserEvent, delivery: UserEventDeliveryMetadata) async {
        switch event.type {
        case "conversation.metadata.updated":
            if let summary = UserEventPayloadMapper.conversationSummary(from: event) {
                applyConversationSummary(summary)
            } else {
                await refreshConversations()
            }
        case "conversation.deleted":
            removeConversation(event.aggregateId)
            invalidateInsights()
        case "activity.changed":
            // The first rollout reuses the authenticated Insights cursor.
            if event.family == "activity" || event.family == "insight" { invalidateActivity() }
        case "insight.changed":
            applyInsightChange(event, replayed: delivery.replayed)
        case "insight.available", "insight.updated", "insight.withdrawn":
            if event.type != "insight.available" {
                insightPolicyRefreshID = UUID()
                NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
            }
            invalidateInsights()
        case "notification.created", "notification.updated":
            if let notification = UserEventPayloadMapper.notification(from: event) {
                if notification.action?.type == "open_activity" { invalidateActivity() }
                if notification.type.hasPrefix("insight.") { invalidateInsights() }
                upsertNotification(notification)
            } else {
                await refreshNotifications()
            }
        case "notification.read":
            if !patchNotification(id: UserEventPayloadMapper.notificationId(from: event), read: true, archived: nil, updatedAt: UserEventPayloadMapper.updatedAt(from: event)) {
                await refreshNotifications()
            }
        case "notification.all_read":
            if let payload = UserEventPayloadMapper.notificationAllRead(from: event) {
                markAllNotificationsReadInState(updatedAt: payload.updatedAt, unreadCount: payload.unreadCount)
            } else {
                await refreshNotifications()
            }
        case "notification.unread":
            if !patchNotification(id: UserEventPayloadMapper.notificationId(from: event), read: false, archived: nil, updatedAt: UserEventPayloadMapper.updatedAt(from: event)) {
                await refreshNotifications()
            }
        case "notification.archived":
            if !patchNotification(id: UserEventPayloadMapper.notificationId(from: event), read: nil, archived: true, updatedAt: UserEventPayloadMapper.updatedAt(from: event)) {
                await refreshNotifications()
            }
        case "notification.deleted":
            if let id = UserEventPayloadMapper.notificationId(from: event) {
                if let removedNotification = notifications.first(where: { $0.id == id }) {
                    notifications.removeAll { $0.id == id }
                    setUnreadNotificationCount(
                        unreadNotificationCount - unreadContribution(for: removedNotification),
                        source: "notification.deleted event id=\(id) replayed=\(delivery.replayed)"
                    )
                } else {
                    await refreshNotifications()
                }
            }
        default:
            break
        }
    }

    private func handleUserEventsReplayCompleted(_ replayStatus: UserEventsReplayStatus) async {
        // Refresh visible private views after reconnect, including when the replay window was lost.
        if !replayStatus.completed || (replayStatus.replayedCount ?? 0) > 0 {
            NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
        }
        insightPolicyRefreshID = UUID()
        invalidateInsights()
        guard replayStatus.completed else {
            return
        }

        if let cursors = replayStatus.cursors {
            userEventCursors = userEventCursors.merging(cursors)
        }

        if let lastSequence = replayStatus.lastSequence {
            lastSessionSequence = max(lastSessionSequence ?? 0, lastSequence)
        } else {
            updateLastSessionSequenceFromCursors()
        }
    }

    private func updateLastSessionSequenceFromCursors() {
        if let maximumSequence = userEventCursors.maximumSequence() {
            lastSessionSequence = maximumSequence
        }
    }

    private func applyConversationReadState(_ conversationId: String, readThroughSequence: Int) {
        let normalizeConversation: (Chat) -> Chat = { conversation in
            guard conversation.id == conversationId else {
                return conversation
            }

            let currentReadSequence = conversation.lastReadMessageSequence
            let resolvedReadSequence = max(currentReadSequence ?? 0, readThroughSequence)
            let hasUnread: Bool
            if let latestMessageSequence = conversation.latestMessageSequence {
                hasUnread = latestMessageSequence > resolvedReadSequence
            } else {
                hasUnread = false
            }

            return Chat(
                id: conversation.id,
                title: conversation.title,
                model: conversation.model,
                createdAt: conversation.createdAt,
                lastActivityAt: conversation.lastActivityAt,
                lastActivityType: conversation.lastActivityType,
                summaryVersion: conversation.summaryVersion,
                lastReadMessageSequence: resolvedReadSequence,
                latestMessageSequence: conversation.latestMessageSequence,
                hasUnread: hasUnread,
                pinRevision: conversation.pinRevision, pinnedAt: conversation.pinnedAt,
                messagePagingSupported: conversation.messagePagingSupported,
                userId: conversation.userId,
                instructions: conversation.instructions,
                includesInstructions: conversation.includesInstructions,
                instructionsVersion: conversation.instructionsVersion,
                assistantId: conversation.assistantId,
                projectId: conversation.projectId,
                source: conversation.source,
                sourceConversationId: conversation.sourceConversationId,
                tools: conversation.tools,
                fresh: conversation.fresh, workUpdates: conversation.workUpdates, delegation: conversation.delegation
            )
        }

        conversations = sortConversations(conversations.map(normalizeConversation))
    }

    // Unknown summaries may still be loading. A known deletion or Fresh switch
    // immediately removes the link, even while the saved reply remains onscreen.
    func allowsSourceLink(to id: String) -> Bool {
        guard !deletedConversationIds.contains(id) else { return false }
        guard let chat = conversation(withId: id) else { return !areConversationSummariesHydrated }
        return chat.fresh != true
    }

    private func conversation(withId conversationId: String) -> Chat? {
        conversations.first(where: { $0.id == conversationId })
    }

    private func registerPushObserversIfNeeded() {
        guard pushObserverTokens.isEmpty else {
            return
        }

        let center = NotificationCenter.default
        pushObserverTokens.append(
            center.addObserver(
                forName: .gaiaPushNotificationReceived,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                Task {
                    await self.handlePushNotificationEvent(notification, markReadOnOpen: false)
                }
            }
        )
        pushObserverTokens.append(
            center.addObserver(
                forName: .gaiaPushNotificationOpened,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                Task {
                    await self.handlePushNotificationEvent(notification, markReadOnOpen: true)
                }
            }
        )
    }

    private func handlePushNotificationEvent(_ notification: Notification, markReadOnOpen: Bool) async {
        if let url = notification.userInfo?[PushNotificationManager.notificationURLUserInfoKey] as? String,
           AppRouter.isActivityLink(url) {
            // The shell verifies the signed-in inbox and exact target before marking an Activity tap read.
            guard !markReadOnOpen,
                  AppRouter.activityDestination(url, frontend: ServerProfile.current?.frontend) != nil else { return }
            invalidateActivity()
            await refreshNotifications()
            return
        }
        if let url = notification.userInfo?[PushNotificationManager.notificationURLUserInfoKey] as? String,
           AppRouter.isInsightLink(url) {
            guard let target = AppRouter.insightDestination(url, frontend: ServerProfile.current?.frontend) else { return }
            // Only the shell can mark a push read, after matching it against this owner's private list.
            if !markReadOnOpen {
                invalidateInsights()
                await refreshNotifications()
                if let notificationID = notification.userInfo?[PushNotificationManager.notificationIdUserInfoKey] as? String {
                    await verifyForegroundReceipt(notificationID, target: target)
                }
            }
            return
        }
        if markReadOnOpen,
           let notificationId = notification.userInfo?[PushNotificationManager.notificationIdUserInfoKey] as? String {
            await markNotificationRead(notificationId)
        } else {
            await refreshNotifications()
        }

        await refreshConversations()
    }

    private func verifyForegroundReceipt(_ notificationID: String, target: AppRouter.InsightDestination) async {
        guard let id = target.id, target.isCurrent, let services,
              let notice = notifications.first(where: { $0.id == notificationID && !$0.archived }),
              notice.type == "insight.available", let action = notice.action, action.type == "open_insight",
              AppRouter.insightTarget(id: action.targetId, href: action.href, frontend: ServerProfile.current?.frontend)?.id == id,
              let item = try? await services.insights.detail(id),
              self.services?.notificationService === services.notificationService, !Task.isCancelled else { return }
        recordInsightReceipt(notificationID, item: item, target: target)
    }

    /// Seeing the notification on this device is distinct from the owner acknowledging it.
    func recordInsightReceipt(_ notificationID: String, item: Insight, target: AppRouter.InsightDestination) {
        guard let services, target.isCurrent, item.id == target.id, item.assistantId == nil,
              item.state == "active", item.delivery?.notificationId == notificationID else { return }
        Task { [weak self] in
            guard let self, self.services?.notificationService === services.notificationService, target.isCurrent else { return }
            _ = try? await services.insights.reportReceipt(notificationId: notificationID, on: item)
        }
    }

    func removeConversation(_ id: String) {
        if presentedConversationId == id {
            NotificationCenter.default.post(name: .gaiaInsightPolicyChanged, object: nil)
        }
        deletedConversationIds.insert(id)
        pendingPins[id] = nil
        services?.voiceService.companion.conversationDeleted(id)
        conversations.removeAll { $0.id == id }
        localUserMessageActivities.removeValue(forKey: id)
        inflightReadSequences.removeValue(forKey: id)
        acknowledgedReadSequences.removeValue(forKey: id)
    }

    func applyConversationSummary(_ summary: UserConversationSummaryProjection) {
        if presentedConversationId == summary.id {
            NotificationCenter.default.post(name: .gaiaInsightConversationChanged, object: nil)
        }
        upsertConversation(mapConversation(summary))
    }

    private func mapConversation(_ summary: UserConversationSummaryProjection) -> Chat {
        Chat(
            id: summary.id,
            title: summary.title,
            model: summary.model,
            createdAt: summary.createdAt,
            lastActivityAt: summary.lastActivityAt,
            lastActivityType: summary.lastActivityType,
            summaryVersion: summary.summaryVersion,
            lastReadMessageSequence: summary.lastReadMessageSequence,
            latestMessageSequence: summary.latestMessageSequence,
            hasUnread: summary.hasUnread,
            pinRevision: summary.pinRevision, pinnedAt: summary.pinnedAt,
            messagePagingSupported: summary.messagePagingSupported,
            userId: summary.userId,
            instructions: summary.instructions,
            includesInstructions: summary.includesInstructions,
            assistantId: summary.assistantId,
            projectId: summary.projectId,
            source: summary.source,
            sourceConversationId: summary.sourceConversationId,
            tools: summary.tools,
            fresh: summary.fresh, workUpdates: summary.workUpdates, delegation: summary.delegation
        )
    }

    private func normalizeConversationForLocalUserMessage(_ conversation: Chat) -> Chat {
        guard let localActivity = localUserMessageActivities[conversation.id] else {
            return conversation
        }

        let localActivityDate = Self.localActivityDateFormatter.date(from: localActivity.activityAt)
        let conversationActivityDate = conversation.activityDate

        if let localActivityDate,
           let conversationActivityDate,
           conversationActivityDate > localActivityDate,
           conversation.lastActivityType != "user_message" {
            localUserMessageActivities.removeValue(forKey: conversation.id)
            return conversation
        }

        let shouldPreferLocalActivity = localActivityDate != nil
            && (
                conversationActivityDate == nil
                || localActivityDate! >= conversationActivityDate!
                || conversation.lastActivityType != "user_message"
            )

        return Chat(
            id: conversation.id,
            title: conversation.title,
            model: conversation.model,
            createdAt: conversation.createdAt ?? localActivity.createdAt,
            lastActivityAt: shouldPreferLocalActivity ? localActivity.activityAt : conversation.lastActivityAt,
            lastActivityType: shouldPreferLocalActivity ? "user_message" : conversation.lastActivityType,
            summaryVersion: conversation.summaryVersion,
            lastReadMessageSequence: conversation.lastReadMessageSequence,
            latestMessageSequence: conversation.latestMessageSequence,
            hasUnread: conversation.hasUnread,
            pinRevision: conversation.pinRevision, pinnedAt: conversation.pinnedAt,
            messagePagingSupported: conversation.messagePagingSupported,
            userId: conversation.userId,
            instructions: conversation.instructions,
            includesInstructions: conversation.includesInstructions,
            instructionsVersion: conversation.instructionsVersion,
            assistantId: localActivity.assistantId ?? conversation.assistantId,
            projectId: conversation.projectId,
            source: conversation.source,
            sourceConversationId: conversation.sourceConversationId,
            tools: conversation.tools,
            fresh: conversation.fresh, workUpdates: conversation.workUpdates, delegation: conversation.delegation
        )
    }

    private static let localActivityDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func upsertConversation(_ conversation: Chat, mergingDetail: Bool = false) {
        guard !deletedConversationIds.contains(conversation.id) else { return }
        let normalizedConversation = normalizeConversationForLocalUserMessage(conversation)

        if let index = conversations.firstIndex(where: { $0.id == normalizedConversation.id }) {
            let current = conversations[index]

            if let currentVersion = current.summaryVersion,
               let incomingVersion = normalizedConversation.summaryVersion,
               currentVersion > incomingVersion {
                // A newer summary can arrive before detail hydration finishes. Keep its
                // metadata, but merge newer instruction details using their own version.
                if mergingDetail {
                    conversations[index] = current.mergingHydratedInstructions(from: normalizedConversation)
                }
                return
            }

            conversations[index] = normalizedConversation.preservingOmittedInstructions(from: current)
                .reconcilingCapabilities(with: current)
        } else {
            conversations.append(normalizedConversation)
        }
        VoiceSessionManager.recheckPolicy(for: normalizedConversation)

        conversations = sortConversations(conversations)
    }

    private func upsertNotification(_ notification: AppNotification) {
        let existingNotification = notifications.first(where: { $0.id == notification.id })

        if let index = notifications.firstIndex(where: { $0.id == notification.id }) {
            if notification.archived && !showingArchivedNotifications {
                notifications.remove(at: index)
            } else {
                notifications[index] = notification
            }
        } else {
            if !notification.archived || showingArchivedNotifications {
                notifications.append(notification)
            }
        }

        notifications = sortNotifications(notifications)
        setUnreadNotificationCount(
            unreadNotificationCount - unreadContribution(for: existingNotification) + unreadContribution(for: notification),
            source: "upsertNotification id=\(notification.id) read=\(notification.read) archived=\(notification.archived)"
        )
    }

    private func markAllNotificationsReadInState(updatedAt: String, unreadCount: Int) {
        notifications = sortNotifications(
            notifications.map { notification in
                guard !notification.archived, !notification.read else {
                    return notification
                }

                return AppNotification(
                    id: notification.id,
                    userId: notification.userId,
                    type: notification.type,
                    title: notification.title,
                    preview: notification.preview,
                    body: notification.body,
                    read: true,
                    archived: notification.archived,
                    priority: notification.priority,
                    action: notification.action,
                    sourceType: notification.sourceType,
                    sourceId: notification.sourceId,
                    metadata: notification.metadata,
                    createdAt: notification.createdAt,
                    updatedAt: updatedAt,
                    readAt: updatedAt,
                    archivedAt: notification.archivedAt
                )
            }
        )

        setUnreadNotificationCount(
            unreadCount,
            source: "notification.all_read updatedAt=\(updatedAt)"
        )
    }

        @discardableResult
        private func patchNotification(id: String?, read: Bool?, archived: Bool?, updatedAt: String?) -> Bool {
        guard let id,
                            let index = notifications.firstIndex(where: { $0.id == id }) else {
                        return false
        }

        let current = notifications[index]
        let readTimestamp: String? = if read == true {
            (updatedAt ?? current.updatedAt)
        } else if read == false { nil } else { current.readAt }
        let updatedNotification = AppNotification(
            id: current.id,
            userId: current.userId,
            type: current.type,
            title: current.title,
            preview: current.preview,
            body: current.body,
            read: read ?? current.read,
            archived: archived ?? current.archived,
            priority: current.priority,
            action: current.action,
            sourceType: current.sourceType,
            sourceId: current.sourceId,
            metadata: current.metadata,
            createdAt: current.createdAt,
            updatedAt: updatedAt ?? current.updatedAt,
            readAt: readTimestamp,
            archivedAt: archived == true ? (updatedAt ?? current.updatedAt) : current.archivedAt
        )

        notifications[index] = updatedNotification

        if updatedNotification.archived && !showingArchivedNotifications {
            notifications.removeAll { $0.id == id }
        }

        notifications = sortNotifications(notifications)
        setUnreadNotificationCount(
            unreadNotificationCount - unreadContribution(for: current) + unreadContribution(for: updatedNotification),
            source: "patchNotification id=\(id) read=\(String(describing: read)) archived=\(String(describing: archived))"
        )

        return true
    }

    private func setUnreadNotificationCount(_ nextValue: Int, source: String) {
        let normalizedValue = max(0, nextValue)

        if unreadNotificationCount != normalizedValue {
            print(
                "[AppSessionStore] unread count changed old=\(unreadNotificationCount) new=\(normalizedValue) source=\(source) notifications=\(notifications.count)"
            )
        }

        unreadNotificationCount = normalizedValue
    }

    private func unreadContribution(for notification: AppNotification?) -> Int {
        guard let notification else {
            return 0
        }

        return (!notification.read && !notification.archived) ? 1 : 0
    }

    private func notification(_ notification: AppNotification, targetsConversationId targetConversationId: String) -> Bool {
        guard !notification.type.hasPrefix("activity."), notification.action?.type != "open_activity",
              notification.action?.href.map(AppRouter.isActivityLink) != true else { return false }
        if let action = notification.action {
            if action.type == "open_conversation", action.targetId == targetConversationId {
                return true
            }

            if let href = action.href, resolvedConversationId(from: href) == targetConversationId {
                return true
            }
        }

        return notification.sourceType == "conversation" && notification.sourceId == targetConversationId
    }

    private func resolvedConversationId(from href: String) -> String? {
        if let url = URL(string: href), let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let pathComponents = components.path.split(separator: "/")
            if let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) {
                return String(pathComponents[index + 1])
            }
        }

        let pathComponents = href.split(separator: "/")
        if let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) {
            return String(pathComponents[index + 1])
        }

        return nil
    }

    private func sortConversations(_ items: [Chat]) -> [Chat] {
        items.sorted {
            let leftDate = $0.activityDate ?? $0.createdDate ?? .distantPast
            let rightDate = $1.activityDate ?? $1.createdDate ?? .distantPast
            return leftDate > rightDate
        }
    }

    private func sortNotifications(_ items: [AppNotification]) -> [AppNotification] {
        items.sorted {
            ($0.createdAt) > ($1.createdAt)
        }
    }
}
