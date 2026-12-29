import GaiaSDK
import SwiftUI

struct NotificationsView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case inbox
        case archived

        var id: String { rawValue }

        var title: String {
            switch self {
            case .inbox:
                return "Inbox"
            case .archived:
                return "Archived"
            }
        }
    }

    struct ConversationDestination: Hashable, Identifiable {
        let id: String
        let runId: String?
        let approvalRequestId: String?
    }

    private struct WebDestination: Identifiable {
        let url: URL

        var id: String {
            url.absoluteString
        }
    }

    @EnvironmentObject private var appSession: AppSessionStore
    @EnvironmentObject private var appRouter: AppRouter
    let services: ServiceBundle
    @State private var selectedConversation: ConversationDestination?
    @State private var selectedWatcherID: String?
    @State private var presentedWebDestination: WebDestination?
    @State private var selectedFilter: Filter = .inbox
    @State private var isSwitchingFilter = false
    @State private var loadedFilter: Filter = .inbox
    @State private var isEditing = false
    @State private var selectedNotificationIDs = Set<String>()
    @State private var isShowingDeleteConfirmation = false

    private var displayedNotifications: [AppNotification] {
        switch selectedFilter {
        case .inbox:
            return appSession.notifications.filter { !$0.archived }
        case .archived:
            return appSession.notifications.filter { $0.archived }
        }
    }

    private var isAwaitingSelectedFilterResults: Bool {
        isSwitchingFilter || loadedFilter != selectedFilter
    }

    private var displayedNotificationIDs: [String] {
        displayedNotifications.map(\.id)
    }

    private var hasSelection: Bool {
        !selectedNotificationIDs.isEmpty
    }

    private var areAllDisplayedNotificationsSelected: Bool {
        !displayedNotificationIDs.isEmpty
            && Set(displayedNotificationIDs).isSubset(of: selectedNotificationIDs)
    }

    private var canEnterSelectionMode: Bool {
        !isAwaitingSelectedFilterResults && !displayedNotifications.isEmpty
    }

    private var shouldShowReadAll: Bool {
        !isEditing && selectedFilter == .inbox && appSession.unreadNotificationCount > 0
    }

    private var topTrailingModeActionTitle: String? {
        if canEnterSelectionMode || isEditing {
            return isEditing ? "Done" : "Select"
        }

        return nil
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            filterControls
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            if isAwaitingSelectedFilterResults {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(selectedFilter == .inbox ? "Loading inbox..." : "Loading archived notifications...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if displayedNotifications.isEmpty {
                ContentUnavailableView(
                    selectedFilter == .inbox ? "No Notifications" : "No Archived Notifications",
                    systemImage: "bell.slash",
                    description: Text(
                        selectedFilter == .inbox
                            ? "Scheduled tasks, security events, and other durable notifications will appear here."
                            : "Archived notifications will appear here once you archive them."
                    )
                )
            } else {
                Section {
                    ForEach(displayedNotifications) { notification in
                        notificationRow(for: notification)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if !isEditing {
                                    Button(notification.read ? "Unread" : "Read") {
                                        Task {
                                            if notification.read {
                                                await appSession.markNotificationUnread(notification.id)
                                            } else {
                                                await appSession.markNotificationRead(notification.id)
                                            }
                                        }
                                    }
                                    .tint(.blue)

                                    if notification.archived {
                                        Button("Delete", role: .destructive) {
                                            Task {
                                                await appSession.deleteNotification(notification.id)
                                            }
                                        }
                                    } else {
                                        Button("Archive", role: .destructive) {
                                            Task {
                                                await appSession.archiveNotification(notification.id)
                                            }
                                        }
                                    }
                                }
                            }
                    }
                }
                .textCase(nil)
                .listSectionSpacing(0)
            }
        }
        .gaiaReadableListContent()
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let topTrailingModeActionTitle {
                    Button(topTrailingModeActionTitle) {
                        if isEditing {
                            finishBulkEditing()
                        } else {
                            isEditing = true
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isEditing {
                bulkActionBar
            }
        }
        .navigationDestination(item: $selectedConversation) { destination in
            ChatView(
                viewModel: ChatViewModel(services: services, id: destination.id, pendingRunId: destination.runId),
                services: services
            )
        }
        .navigationDestination(item: $selectedWatcherID) { id in
            WatchersView(
                service: services.watchersService,
                tools: services.toolService,
                devices: services.connectedDeviceService,
                initialID: id,
                onCloseLinkedWatcher: { selectedWatcherID = nil }
            )
        }
        .sheet(item: $presentedWebDestination) { destination in
            SafariView(url: destination.url)
        }
        .task {
            selectedFilter = appSession.showingArchivedNotifications ? .archived : .inbox
            loadedFilter = selectedFilter
        }
        .onChange(of: selectedFilter) { _, newValue in
            isEditing = false
            selectedNotificationIDs.removeAll()

            Task {
                isSwitchingFilter = true
                defer { isSwitchingFilter = false }
                await appSession.setShowingArchivedNotifications(newValue == .archived)
                loadedFilter = newValue
            }
        }
        .refreshable {
            await appSession.refreshNotifications()
        }
        .alert("Delete Notifications", isPresented: $isShowingDeleteConfirmation) {
            Button("Delete", role: .destructive) {
                let selectedIDs = displayedNotificationIDs.filter { selectedNotificationIDs.contains($0) }

                Task {
                    await appSession.deleteNotifications(selectedIDs)
                    finishBulkEditing()
                }
            }
            Button(dismissing: "Cancel", role: .cancel)
        } message: {
            Text("Are you sure you want to delete the selected notifications?")
        }
    }

    private var filterControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Notification Filter", selection: $selectedFilter) {
                ForEach(Filter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)

            HStack {
                Spacer()

                if isEditing && canEnterSelectionMode {
                    Button(areAllDisplayedNotificationsSelected ? "Deselect All" : "Select All") {
                        toggleSelectAllDisplayedNotifications()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .layoutPriority(1)
                } else if shouldShowReadAll {
                    Button("Read All") {
                        Task {
                            await appSession.markAllNotificationsRead()
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .layoutPriority(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 10)
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 2)
    }

    private var bulkActionBar: some View {
        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))) {
            if selectedFilter == .inbox {
                bulkActionButton(title: "Mark Read") {
                    let selectedIDs = displayedNotificationIDs.filter { selectedNotificationIDs.contains($0) }

                    Task {
                        await appSession.markNotificationsRead(selectedIDs)
                        finishBulkEditing()
                    }
                }

                bulkActionButton(title: "Archive") {
                    let selectedIDs = displayedNotificationIDs.filter { selectedNotificationIDs.contains($0) }

                    Task {
                        await appSession.archiveNotifications(selectedIDs)
                        finishBulkEditing()
                    }
                }
            }

            bulkActionButton(title: "Delete", role: .destructive) {
                isShowingDeleteConfirmation = true
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .gaiaReadableContent()
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func bulkActionButton(title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .background {
            if #available(iOS 26.0, *) {
                Capsule(style: .continuous)
                    .fill(.clear)
                    .glassEffect(.regular.interactive())
            } else {
                Capsule(style: .continuous)
                    .fill(.regularMaterial)
            }
        }
        .overlay {
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.08))
        }
        .opacity(hasSelection ? 1 : 0.45)
        .disabled(!hasSelection)
    }

    @ViewBuilder
    private func notificationRow(for notification: AppNotification) -> some View {
        if isEditing {
            Button(action: {
                toggleSelection(for: notification.id)
            }) {
                notificationContent(
                    for: notification,
                    isActionable: false,
                    isEditing: true,
                    isSelected: selectedNotificationIDs.contains(notification.id)
                )
            }
            .buttonStyle(.plain)
        } else if let action = resolvedAction(for: notification) {
            Button(action: {
                // The shell rechecks Activity rows before marking them read.
                if !notification.read, notification.type != "activity.updated" {
                    Task {
                        await appSession.markNotificationRead(notification.id)
                    }
                }

                switch action {
                case .conversation(destination: let destination, label: _):
                    selectedConversation = destination
                case .watcher(let id, _):
                    selectedWatcherID = id
                case .workflow(let destination, _):
                    appRouter.workflowRequest = destination
                case .activity(let destination, _):
                    var target = destination
                    target.inboxNotificationID = notification.id
                    appRouter.activityRequest = target
                case .insight(let destination, _):
                    var target = destination
                    if notification.type == "insight.available", !notification.archived {
                        target.inboxNotificationID = notification.id
                    }
                    appRouter.insightRequest = target
                case .library(let destination, _):
                    appRouter.libraryRequest = destination
                case .connectedDevices:
                    appRouter.requestConnectedDevices()
                case .web(let url, _):
                    presentedWebDestination = WebDestination(url: url)
                }
            }) {
                notificationContent(for: notification, isActionable: true, isEditing: false, isSelected: false)
            }
            .buttonStyle(.plain)
            .accessibilityHint(action.label)
        } else {
            notificationContent(for: notification, isActionable: false, isEditing: false, isSelected: false)
        }
    }

    private func notificationContent(
        for notification: AppNotification,
        isActionable: Bool,
        isEditing: Bool,
        isSelected: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if isEditing {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.35))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(notification.title)
                        .font(.headline)
                    Text(notification.preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Circle()
                        .fill(notification.archived ? Color.gray : Color.blue)
                        .frame(width: 10, height: 10)
                        .opacity(notification.read ? 0 : 1)

                    if isActionable && !isEditing {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: isActionable && !isEditing ? 26 : 10, alignment: .trailing)
            }

            HStack {
                Text(relativeTimestamp(notification.createdAt))
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                if notification.archived {
                    Text("Archived")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Spacer()
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func toggleSelection(for notificationId: String) {
        if selectedNotificationIDs.contains(notificationId) {
            selectedNotificationIDs.remove(notificationId)
        } else {
            selectedNotificationIDs.insert(notificationId)
        }
    }

    private func toggleSelectAllDisplayedNotifications() {
        let displayedIDs = Set(displayedNotificationIDs)

        if areAllDisplayedNotificationsSelected {
            selectedNotificationIDs.subtract(displayedIDs)
        } else {
            selectedNotificationIDs.formUnion(displayedIDs)
        }
    }

    private func finishBulkEditing() {
        selectedNotificationIDs.removeAll()
        isEditing = false
    }

    private func resolvedAction(for notification: AppNotification) -> NotificationListAction? {
        if let action = notification.action {
            if action.type == "open_activity" {
                let target = AppRouter.activityTarget(notification, frontend: ServerProfile.current?.frontend)
                return target.map { .activity($0, label: "Open activity") }
            }
            if notification.type.hasPrefix("activity.") || action.href.map(AppRouter.isActivityLink) == true { return nil }
            if action.type == "open_insight" {
                let destination = AppRouter.insightTarget(id: action.targetId, href: action.href,
                                                           frontend: ServerProfile.current?.frontend)
                return destination.map { .insight($0, label: "Open insight") }
            }
            if notification.type.hasPrefix("insight.") || action.href.map(AppRouter.isInsightLink) == true { return nil }
            if let href = action.href, let destination = AppRouter.libraryDestination(href, frontend: ServerProfile.current?.frontend) {
                return .library(destination, label: actionLabel(for: action))
            }
            if let href = action.href, let destination = AppRouter.workflowDestination(href, frontend: ServerProfile.current?.frontend) {
                return .workflow(destination, label: actionLabel(for: action))
            }
            if action.type == "open_workflow_run", let id = action.targetId ?? notification.sourceId,
               UUID(uuidString: id) != nil {
                return .workflow(.execution(id), label: actionLabel(for: action))
            }
            if action.type == "open_watcher", let id = action.targetId ?? notification.sourceId, !id.isEmpty {
                return .watcher(id: id, label: actionLabel(for: action))
            }
            if action.type == "open_conversation", let targetId = action.targetId, !targetId.isEmpty {
                return .conversation(
                    destination: ConversationDestination(
                        id: targetId,
                        runId: action.data?["runId"]?.stringValue,
                        approvalRequestId: action.data?["approvalRequestId"]?.stringValue
                    ),
                    label: actionLabel(for: action)
                )
            }

            if action.type == "open_settings",
               action.data?["tab"]?.stringValue == "connected-devices" {
                return .connectedDevices(label: actionLabel(for: action))
            }

            if let href = action.href, let destination = conversationDestination(from: href) {
                return .conversation(destination: destination, label: actionLabel(for: action))
            }

            if let href = action.href,
               let url = resolvedURL(from: href) {
                return .web(url: url, label: actionLabel(for: action))
            }
        }

        if notification.type.hasPrefix("insight.") || notification.type.hasPrefix("activity.") { return nil }
        if notification.sourceType == "conversation", let sourceId = notification.sourceId, !sourceId.isEmpty {
            return .conversation(
                destination: ConversationDestination(id: sourceId, runId: nil, approvalRequestId: nil),
                label: "Open conversation"
            )
        }

        return nil
    }

    private func actionLabel(for action: NotificationAction) -> String {
        if let label = action.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }

        switch action.type {
        case "open_conversation":
            return "Open conversation"
        case "open_watcher":
            return "Open watcher"
        case "open_workflow_run":
            return "Open workflow run"
        case "open_settings":
            return "Open settings"
        default:
            return "Open"
        }
    }

    private func conversationDestination(from href: String) -> ConversationDestination? {
        if let url = URL(string: href), let destination = conversationDestination(from: url) {
            return destination
        }

        let trimmedHref = href.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathAndQuery = trimmedHref.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathComponents = pathAndQuery[0].split(separator: "/")
        guard let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) else {
            return nil
        }

        let queryItems = pathAndQuery.count > 1
            ? URLComponents(string: "https://gaia.invalid/?" + pathAndQuery[1])?.queryItems
            : nil

        return ConversationDestination(
            id: String(pathComponents[index + 1]),
            runId: queryItems?.first(where: { $0.name == "runId" })?.value,
            approvalRequestId: queryItems?.first(where: { $0.name == "approvalRequestId" })?.value
        )
    }

    private func conversationDestination(from url: URL) -> ConversationDestination? {
        let pathComponents = url.path.split(separator: "/")
        guard let index = pathComponents.firstIndex(of: "conversations"), pathComponents.indices.contains(index + 1) else {
            return nil
        }

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        return ConversationDestination(
            id: String(pathComponents[index + 1]),
            runId: components?.queryItems?.first(where: { $0.name == "runId" })?.value,
            approvalRequestId: components?.queryItems?.first(where: { $0.name == "approvalRequestId" })?.value
        )
    }

    private func resolvedURL(from href: String) -> URL? {
        guard let url = URL(string: href), url.scheme != nil else {
            return nil
        }

        return url
    }

    private func relativeTimestamp(_ value: String) -> String {
        guard let date = ISO8601DateFormatter.withFractionalSeconds.date(from: value)
            ?? ISO8601DateFormatter().date(from: value) else {
            return value
        }

        return RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
    }
}

private enum NotificationListAction {
    case library(AppRouter.LibraryDestination, label: String)
    case conversation(destination: NotificationsView.ConversationDestination, label: String)
    case watcher(id: String, label: String)
    case workflow(AppRouter.WorkflowDestination, label: String)
    case activity(AppRouter.PrivateDestination, label: String)
    case insight(AppRouter.InsightDestination, label: String)
    case connectedDevices(label: String)
    case web(url: URL, label: String)

    var label: String {
        switch self {
        case .activity(_, let label), .insight(_, let label), .library(_, let label), .conversation(_, let label), .connectedDevices(let label), .watcher(_, let label), .workflow(_, let label), .web(_, let label):
            return label
        }
    }
}

private extension ISO8601DateFormatter {
    static let withFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
