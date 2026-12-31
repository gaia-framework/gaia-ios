import GaiaSDK
import SwiftUI
import UIKit

struct ConnectedDevicesView: View {
    private enum PendingDeviceAction: Identifiable {
        case revoke(ConnectedDevice)
        case rotate(ConnectedDevice)
        case forget(ConnectedDevice)

        var id: String {
            switch self {
            case .revoke(let device):
                return "revoke-\(device.id)"
            case .rotate(let device):
                return "rotate-\(device.id)"
            case .forget(let device):
                return "forget-\(device.id)"
            }
        }

        var title: String {
            switch self {
            case .revoke:
                return "Revoke device?"
            case .rotate:
                return "Rotate device key?"
            case .forget:
                return "Forget revoked device?"
            }
        }

        var message: String {
            switch self {
            case .revoke(let device):
                return "Revoke \(device.displayName)? This disconnects the device, invalidates its credentials, and disables associated rules. It must enroll again before reconnecting. Its history remains until you separately choose Forget."
            case .rotate:
                return "GAIA will create a new device key and show it once. Old keys stop working for future sessions, but an already-connected runtime can stay active until it disconnects."
            case .forget(let device):
                return "Forget \(device.displayName)? This removes the revoked device from your connected-device list and cannot be undone. Security audit records may remain for accountability."
            }
        }
    }

    private enum PendingRuleAction: Identifiable {
        case delete(ConnectedDeviceEventRule)

        var id: String {
            switch self {
            case .delete(let rule):
                return "delete-rule-\(rule.id)"
            }
        }

        var title: String {
            "Delete device rule?"
        }

        var message: String {
            switch self {
            case .delete(let rule):
                return "Delete \(rule.name)? This stops future deliveries for matching device events."
            }
        }
    }

    private enum PendingConfirmation: Identifiable {
        case device(PendingDeviceAction)
        case rule(PendingRuleAction)
        var id: String {
            switch self { case .device(let value): return value.id; case .rule(let value): return value.id }
        }
    }

    let services: ServiceBundle

    @StateObject private var viewModel: ConnectedDevicesViewModel
    @State private var pendingDeviceAction: PendingDeviceAction?
    @State private var pendingRuleAction: PendingRuleAction?
    @State private var capabilitiesDevice: ConnectedDevice?
    @State private var selectedEvent: ConnectedDeviceEvent?
    @Environment(\.scenePhase) private var scenePhase

    init(services: ServiceBundle) {
        self.services = services
        _viewModel = StateObject(wrappedValue: ConnectedDevicesViewModel(services: services))
    }

    var body: some View {
        content
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                headerContent

                if let errorMessage = viewModel.errorMessage {
                    errorBanner(errorMessage)
                        .connectedDevicesCard()
                }

                fleetTabSelector

                if let rotationResult = viewModel.rotationResult {
                    RotationResultPanel(
                        result: rotationResult,
                        onCopyKey: {
                            UIPasteboard.general.string = rotationResult.response.deviceKey
                        },
                        onCopyCommand: {
                            UIPasteboard.general.string = rotationResult.importCommand
                        },
                        onClose: {
                            viewModel.dismissRotationResult()
                        }
                    )
                    .connectedDevicesCard()
                }

                tabContent
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
            .gaiaReadableContent(maxWidth: 1000)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Connected Devices")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await initialLoad()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { break }
                await viewModel.refresh()
            }
        }
        .refreshable {
            await viewModel.refresh()
        }
        .onChange(of: viewModel.selectedFleetTab) { _, _ in
            loadSelectedTab()
        }
        .onChange(of: viewModel.fleetEventDeviceId) { _, _ in
            refreshFleetEventsIfNeeded()
        }
        .onChange(of: viewModel.fleetEventType) { _, _ in
            refreshFleetEventsIfNeeded()
        }
        .onChange(of: viewModel.fleetEventSeverity) { _, _ in
            refreshFleetEventsIfNeeded()
        }
        .onChange(of: viewModel.fleetEventsHasMedia) { _, _ in
            refreshFleetEventsIfNeeded()
        }
        .onChange(of: viewModel.commandDeviceId) { _, _ in
            refreshCommandsIfNeeded()
        }
        .onChange(of: viewModel.commandStatus) { _, _ in
            refreshCommandsIfNeeded()
        }
        .onChange(of: viewModel.commandAction) { _, _ in
            refreshCommandsIfNeeded()
        }
        .onChange(of: viewModel.commandRuntimeKind) { _, _ in
            refreshCommandsIfNeeded()
        }
        .alert(item: confirmationBinding) { confirmation in
            switch confirmation {
            case .device(let action):
                return Alert(title: Text(action.title), message: Text(action.message),
                    primaryButton: primaryButton(for: action) { Task { await performDeviceAction(action) } }, secondaryButton: .cancel())
            case .rule(let action):
                return Alert(title: Text(action.title), message: Text(action.message),
                    primaryButton: primaryButton(for: action), secondaryButton: .cancel())
            }
        }
        .sheet(isPresented: $viewModel.isShowingRuleEditor) {
            NavigationStack {
                DeviceRuleEditorView(
                    form: $viewModel.ruleForm,
                    devices: viewModel.nonRevokedDevices,
                    eventTypeOptions: viewModel.eventTypeOptions,
                    errorMessage: viewModel.ruleErrorMessage,
                    isSaving: viewModel.isSavingRule,
                    onCancel: {
                        viewModel.closeRuleEditor()
                    },
                    onSave: {
                        Task { await viewModel.saveRule() }
                    }
                )
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $viewModel.isShowingEnrollment, onDismiss: { viewModel.closeEnrollment() }) {
            DeviceEnrollmentView(viewModel: viewModel)
        }
        .sheet(item: $capabilitiesDevice) { device in
            NavigationStack {
                DeviceCapabilitiesDetailView(device: device)
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: isShowingEventDetail) {
            selectedEventDetailSheet
        }
    }

    private var confirmationBinding: Binding<PendingConfirmation?> {
        Binding(get: {
            if let pendingDeviceAction { return .device(pendingDeviceAction) }
            if let pendingRuleAction { return .rule(pendingRuleAction) }
            return nil
        }, set: { value in
            if value == nil { pendingDeviceAction = nil; pendingRuleAction = nil }
        })
    }

    private func initialLoad() async {
        if viewModel.devices.isEmpty {
            await viewModel.refresh()
        }
        await viewModel.loadSelectedTabIfNeeded()
    }

    private func loadSelectedTab() {
        Task {
            await viewModel.loadSelectedTabIfNeeded()
        }
    }

    private func refreshFleetEventsIfNeeded() {
        guard viewModel.selectedFleetTab == .events else { return }
        Task {
            await viewModel.refreshFleetEvents()
        }
    }

    private func refreshCommandsIfNeeded() {
        guard viewModel.selectedFleetTab == .commands else { return }
        Task {
            await viewModel.refreshCommands()
        }
    }

    private var isShowingEventDetail: Binding<Bool> {
        Binding(
            get: { selectedEvent != nil },
            set: { isPresented in
                if !isPresented {
                    selectedEvent = nil
                }
            }
        )
    }

    @ViewBuilder
    private var selectedEventDetailSheet: some View {
        if let event = selectedEvent {
            let device = viewModel.devices.first { $0.id == event.deviceId }
            NavigationStack {
                VStack {
                    DeviceEventDetailView(event: event, device: device)
                    if let mediaId = event.payload?.mediaId {
                        NavigationLink { MediaLibraryView(services: services, initialMediaId: mediaId) } label: {
                            Label("Open Media", systemImage: "photo.on.rectangle")
                        }.padding()
                    }
                }
            }
            .presentationDetents([.medium, .large])
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch viewModel.selectedFleetTab {
        case .overview:
            FleetOverviewPanel(
                devices: viewModel.visibleDevices,
                rules: viewModel.eventRules,
                latestEvent: viewModel.recentEventsByDeviceId.values.flatMap { $0 }.max { $0.occurredAt < $1.occurredAt },
                isLoading: viewModel.isLoading,
                latestCommand: viewModel.commandHistory.first,
                degradedComponentCount: viewModel.degradedComponentCount,
                onOpenDevices: { viewModel.openFleetTab(.devices) },
                onOpenRules: { viewModel.openFleetTab(.rules) },
                onOpenEvents: { viewModel.openEvents() },
                onOpenCommands: { viewModel.openCommands() }
            )

        case .devices:
            if viewModel.isLoading && viewModel.devices.isEmpty {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading connected devices...")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 14)
                .connectedDevicesCard()
            } else if viewModel.devices.isEmpty || viewModel.visibleDevices.isEmpty {
                ContentUnavailableView(
                    viewModel.devices.isEmpty ? "No Connected Devices" : "Revoked Devices Hidden",
                    systemImage: viewModel.devices.isEmpty ? "desktopcomputer.trianglebadge.exclamationmark" : "eye.slash",
                    description: Text(viewModel.devices.isEmpty ? "Start a local agent with gaia agent start and it will appear here after it connects." : "Turn on Show Revoked to review devices you no longer trust.")
                )
                .padding(.vertical, 12)
                .connectedDevicesCard()
            } else {
                sectionLabel("Your Devices")

                ForEach(viewModel.visibleDevices) { device in
                    ConnectedDeviceCard(
                        device: device,
                        recentEvents: viewModel.recentEventsByDeviceId[device.id] ?? [],
                        isBusy: viewModel.deviceActionId != nil,
                        onViewCapabilities: {
                            capabilitiesDevice = device
                        },
                        onViewEvents: {
                            viewModel.openEvents(for: device)
                        },
                        onViewCommands: {
                            viewModel.openCommands(for: device)
                        },
                        onDisconnect: {
                            Task { await viewModel.disconnectDevice(device) }
                        },
                        onRotate: {
                            pendingDeviceAction = .rotate(device)
                        },
                        onRevoke: {
                            pendingDeviceAction = .revoke(device)
                        },
                        onForget: {
                            pendingDeviceAction = .forget(device)
                        }
                    )
                }
            }

            if !viewModel.enrollments.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionLabel("Recent Pairing Codes")
                    ForEach(viewModel.enrollments) { enrollment in
                        EnrollmentHistoryRow(
                            enrollment: enrollment,
                            isBusy: viewModel.enrollmentActionId == enrollment.id,
                            onCancel: {
                                Task { await viewModel.cancelEnrollment(enrollment) }
                            }
                        )
                    }
                }
                .connectedDevicesCard()
            }

        case .live:
            RealtimeMediaFleetView(services: services, devices: viewModel.nonRevokedDevices)
        case .rules:
            DeviceRulesSection(
                rules: viewModel.eventRules,
                devices: viewModel.devices,
                busyRuleId: viewModel.ruleActionId,
                onCreate: {
                    viewModel.openCreateRule()
                },
                onEdit: { rule in
                    viewModel.openEditRule(rule)
                },
                onToggle: { rule in
                    Task { await viewModel.toggleRule(rule) }
                },
                onDelete: { rule in
                    pendingRuleAction = .delete(rule)
                }
            )

        case .events:
            FleetEventsPanel(
                devices: viewModel.devices,
                events: viewModel.fleetEvents,
                isLoading: viewModel.isLoadingFleetEvents,
                errorMessage: viewModel.fleetEventsErrorMessage,
                hasMore: viewModel.hasMoreFleetEvents,
                deviceId: $viewModel.fleetEventDeviceId,
                eventType: $viewModel.fleetEventType,
                severity: $viewModel.fleetEventSeverity,
                hasMedia: $viewModel.fleetEventsHasMedia,
                onRefresh: {
                    Task { await viewModel.refreshFleetEvents() }
                },
                onLoadMore: {
                    Task { await viewModel.loadMoreFleetEvents() }
                },
                onSelectEvent: { event in
                    selectedEvent = event
                }
            )

        case .commands:
            FleetCommandsPanel(
                devices: viewModel.devices,
                commands: viewModel.commandHistory,
                isLoading: viewModel.isLoadingCommands,
                errorMessage: viewModel.commandsErrorMessage,
                hasMore: viewModel.hasMoreCommands,
                deviceId: $viewModel.commandDeviceId,
                status: $viewModel.commandStatus,
                action: $viewModel.commandAction,
                runtimeKind: $viewModel.commandRuntimeKind,
                onRefresh: {
                    Task { await viewModel.refreshCommands() }
                },
                onLoadMore: {
                    Task { await viewModel.loadMoreCommands() }
                }
            )
        }
    }

    private var headerContent: some View {
        HStack {
            HStack(spacing: 8) {
                if viewModel.isLoading && viewModel.devices.isEmpty {
                    ProgressView().controlSize(.small)
                    Text("Loading devices…")
                } else {
                    Circle().fill(viewModel.onlineDeviceCount > 0 ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text("\(viewModel.onlineDeviceCount) online · \(viewModel.visibleDevices.count) devices")
                }
            }.font(.subheadline).foregroundStyle(.secondary)

            Spacer()
            Button { Task { await viewModel.openEnrollment() } } label: {
                Image(systemName: "plus").frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("Enroll device")
            Menu {
                Toggle("Show revoked devices", isOn: $viewModel.showRevoked)
                Button { Task { await viewModel.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            } label: { Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44) }
                .accessibilityLabel("Fleet options")
        }
    }

    private var fleetTabSelector: some View {
        FleetTabBar(selection: $viewModel.selectedFleetTab)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.gaiaMutedText)
            .padding(.top, 2)
            .padding(.horizontal, 2)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.primary)

            Spacer(minLength: 0)

            Button {
                viewModel.clearError()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss error")
        }
        .padding(.vertical, 6)
    }

    private func primaryButton(for action: PendingDeviceAction, perform: @escaping () -> Void) -> Alert.Button {
        switch action {
        case .revoke:
            return .destructive(Text("Revoke"), action: perform)
        case .rotate:
            return .default(Text("Rotate Key Now"), action: perform)
        case .forget:
            return .destructive(Text("Forget Device"), action: perform)
        }
    }

    private func primaryButton(for action: PendingRuleAction) -> Alert.Button {
        switch action {
        case .delete(let rule):
            return .destructive(Text("Delete Rule")) {
                deleteRule(rule)
            }
        }
    }

    private func deleteRule(_ rule: ConnectedDeviceEventRule) {
        Task {
            await viewModel.deleteRule(rule)
        }
    }

    private func performDeviceAction(_ action: PendingDeviceAction) async {
        switch action {
        case .revoke(let device):
            await viewModel.revokeDevice(device)
        case .rotate(let device):
            await viewModel.rotateDeviceCredential(device)
        case .forget(let device):
            await viewModel.forgetDevice(device)
        }
    }
}

private struct ConnectedDevicesCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
            )
    }
}

private extension View {
    func connectedDevicesCard() -> some View {
        modifier(ConnectedDevicesCardModifier())
    }
}

private struct FleetTabBar: View {
    @Binding var selection: ConnectedDevicesViewModel.FleetTab
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 2 : 3), spacing: 6) {
            ForEach(ConnectedDevicesViewModel.FleetTab.allCases) { tab in
                Button { selection = tab } label: {
                    Label(tab.title, systemImage: tab.systemImage)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selection == tab ? Color.accentColor : .secondary)
                        .background(selection == tab ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab ? [.isSelected] : [])
            }
        }
        .padding(4)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct FleetOverviewPanel: View {
    let devices: [ConnectedDevice]
    let rules: [ConnectedDeviceEventRule]
    let latestEvent: ConnectedDeviceEvent?
    let isLoading: Bool
    let latestCommand: ConnectedDeviceCommandHistoryItem?
    let degradedComponentCount: Int
    let onOpenDevices: () -> Void
    let onOpenRules: () -> Void
    let onOpenEvents: () -> Void
    let onOpenCommands: () -> Void

    private var activeRules: Int { rules.filter(\.enabled).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if isLoading && devices.isEmpty {
                ProgressView("Loading overview…").frame(maxWidth: .infinity).padding()
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("Device Status")
                    VStack(spacing: 0) {
                        if devices.isEmpty {
                            Text("No devices connected yet. Tap + to pair your first device.")
                                .font(.subheadline).foregroundStyle(.secondary).padding(16)
                        }
                        ForEach(Array(devices.prefix(3).enumerated()), id: \.element.id) { index, device in
                            if index > 0 { Divider().padding(.leading, 52) }
                            overviewRow(device.displayName, detail: device.status.capitalized,
                                icon: device.platformIconName, tint: device.statusTint, action: onOpenDevices)
                        }
                        if devices.count > 3 {
                            Divider().padding(.leading, 52)
                            overviewRow("View all \(devices.count) devices", detail: nil, icon: "desktopcomputer", tint: .blue, action: onOpenDevices)
                        }
                        if degradedComponentCount > 0 {
                            Divider().padding(.leading, 52)
                            overviewRow("\(degradedComponentCount) components need attention", detail: "Review device health",
                                icon: "exclamationmark.triangle", tint: .orange, action: onOpenDevices)
                        }
                        Divider().padding(.leading, 52)
                        let automationSummary: String = if rules.isEmpty {
                            "No automations yet"
                        } else if activeRules == 0 {
                            "All rules paused"
                        } else {
                            "\(activeRules) rules active"
                        }
                        overviewRow(automationSummary,
                            detail: rules.isEmpty ? "Create a rule for device events" : "\(rules.count) configured · \(rules.count - activeRules) paused",
                            icon: "slider.horizontal.3", tint: .mint, action: onOpenRules)
                    }.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeading("Recent Activity")
                    VStack(spacing: 0) {
                        if let event = latestEvent {
                            let device = devices.first { $0.id == event.deviceId }
                            let descriptors = (device?.eventDescriptors ?? []) + (device?.latestConnection?.eventDescriptors ?? [])
                            let title = descriptors.first { $0.event == event.eventType }?.label
                                ?? event.eventType.replacingOccurrences(of: "sensor.", with: "").replacingOccurrences(of: ".", with: " ").capitalized
                            overviewRow(title, detail: device?.displayName, date: event.occurredAt,
                                icon: "dot.radiowaves.left.and.right", tint: .teal, action: onOpenEvents)
                        } else {
                            overviewRow("No recent events", detail: "Device observations appear here", icon: "dot.radiowaves.left.and.right", tint: .secondary, action: onOpenEvents)
                        }
                        Divider().padding(.leading, 52)
                        if let command = latestCommand {
                            overviewRow(command.action.replacingOccurrences(of: "_", with: " ").capitalized,
                                detail: "\(command.status.capitalized) · \(command.deviceLabel ?? "Device")", date: command.createdAt,
                                icon: "terminal", tint: command.status.statusTint, action: onOpenCommands)
                        } else {
                            overviewRow("No commands yet", detail: "Command results appear here", icon: "terminal", tint: .secondary, action: onOpenCommands)
                        }
                    }.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.headline).padding(.horizontal, 4)
    }

    private func overviewRow(_ title: String, detail: String?, date: String? = nil, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: icon).font(.body).foregroundStyle(tint).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                    if let date { Text(ConnectedDeviceDateFormatter.display(date)).font(.caption2).foregroundStyle(.secondary) }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(16).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct FleetEventsPanel: View {
    let devices: [ConnectedDevice]
    let events: [ConnectedDeviceEvent]
    let isLoading: Bool
    let errorMessage: String?
    let hasMore: Bool
    @Binding var deviceId: String
    @Binding var eventType: String
    @Binding var severity: String
    @Binding var hasMedia: Bool
    let onRefresh: () -> Void
    let onLoadMore: () -> Void
    let onSelectEvent: (ConnectedDeviceEvent) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            panelHeader(
                title: "Events",
                subtitle: "Fleet-wide device observations, snapshots, and health signals.",
                refreshAction: onRefresh,
                isLoading: isLoading
            )

            DisclosureGroup(deviceId.isEmpty && eventType.isEmpty && severity.isEmpty && !hasMedia ? "Filter Events" : "Filter Events · Active") {
                Picker("Device", selection: $deviceId) {
                    Text("All devices").tag("")
                    ForEach(devices) { device in
                        Text(device.displayName).tag(device.id)
                    }
                }
                .pickerStyle(.menu)

                TextField("Event type", text: $eventType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Picker("Severity", selection: $severity) {
                    Text("Any severity").tag("")
                    Text("Info").tag("info")
                    Text("Warn").tag("warn")
                    Text("Error").tag("error")
                }
                .pickerStyle(.menu)

                Toggle("Has media", isOn: $hasMedia)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            )

            if let errorMessage {
                HistoryStateView(message: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .orange)
            }

            if isLoading && events.isEmpty {
                ProgressView("Loading events...")
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else if events.isEmpty {
                HistoryStateView(message: "No device events match these filters.", systemImage: "tray", tint: Color.gaiaMutedText)
            } else {
                VStack(spacing: 10) {
                    ForEach(events) { event in
                        Button {
                            onSelectEvent(event)
                        } label: {
                            FleetEventRow(event: event, device: devices.first(where: { $0.id == event.deviceId }))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if hasMore {
                Button(action: onLoadMore) {
                    Label(isLoading ? "Loading..." : "Load More", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isLoading)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }
}

private struct FleetCommandsPanel: View {
    let devices: [ConnectedDevice]
    let commands: [ConnectedDeviceCommandHistoryItem]
    let isLoading: Bool
    let errorMessage: String?
    let hasMore: Bool
    @Binding var deviceId: String
    @Binding var status: String
    @Binding var action: String
    @Binding var runtimeKind: String
    let onRefresh: () -> Void
    let onLoadMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            panelHeader(
                title: "Commands",
                subtitle: "Read-only history for action invokes and embedded command jobs.",
                refreshAction: onRefresh,
                isLoading: isLoading
            )

            DisclosureGroup(deviceId.isEmpty && status.isEmpty && action.isEmpty && runtimeKind.isEmpty ? "Filter Commands" : "Filter Commands · Active") {
                Picker("Device", selection: $deviceId) {
                    Text("All devices").tag("")
                    ForEach(devices) { device in
                        Text(device.displayName).tag(device.id)
                    }
                }
                .pickerStyle(.menu)

                Picker("Status", selection: $status) {
                    Text("Any status").tag("")
                    ForEach(["success", "error", "blocked", "timeout", "pending", "leased", "succeeded", "failed", "expired", "canceled"], id: \.self) { value in
                        Text(value.capitalized).tag(value)
                    }
                }
                .pickerStyle(.menu)

                TextField("Action", text: $action)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Picker("Runtime", selection: $runtimeKind) {
                    Text("Any runtime").tag("")
                    Text("Local agent").tag("local_agent")
                    Text("Embedded HTTP").tag("embedded_http")
                }
                .pickerStyle(.menu)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            )

            if let errorMessage {
                HistoryStateView(message: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .orange)
            }

            if isLoading && commands.isEmpty {
                ProgressView("Loading command history...")
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else if commands.isEmpty {
                HistoryStateView(message: "No command history matches these filters.", systemImage: "tray", tint: Color.gaiaMutedText)
            } else {
                VStack(spacing: 10) {
                    ForEach(commands) { command in
                        FleetCommandRow(command: command)
                    }
                }
            }

            if hasMore {
                Button(action: onLoadMore) {
                    Label(isLoading ? "Loading..." : "Load More", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(isLoading)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }
}

private struct FleetEventRow: View {
    let event: ConnectedDeviceEvent
    let device: ConnectedDevice?

    private var title: String {
        let descriptors = (device?.eventDescriptors ?? []) + (device?.latestConnection?.eventDescriptors ?? [])
        return descriptors.first { $0.event == event.eventType }?.label ?? event.eventType.replacingOccurrences(of: "sensor.", with: "").replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ").capitalized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Label(title, systemImage: event.severity.lowercased() == "error" ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(event.severity.eventTint)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                RuleBadge(title: event.severity.capitalized, tint: event.severity.eventTint)
            }

            Text(device?.displayName ?? event.deviceId)
                .font(.caption)
                .foregroundStyle(Color.gaiaMutedText)

            HStack(spacing: 8) {
                Text(ConnectedDeviceDateFormatter.display(event.occurredAt.nilIfBlank ?? event.receivedAt))
                if event.payload?.mediaId != nil {
                    Label("Image", systemImage: "photo")
                }
                Spacer(minLength: 8)
                Label("Details", systemImage: "chevron.right")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.gaiaMutedText)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
        )
    }
}

private struct FleetCommandRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let command: ConnectedDeviceCommandHistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                RuleBadge(title: command.status.capitalized, tint: command.status.statusTint)

                VStack(alignment: .leading, spacing: 3) {
                    Text(command.action.replacingOccurrences(of: "_", with: " ").capitalized)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(command.deviceLabel ?? command.deviceId ?? "Device")
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                }

                Spacer(minLength: 8)
            }

            Text(ConnectedDeviceDateFormatter.display(command.createdAt)).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Delivery Details") {
                LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 126), spacing: 10)], alignment: .leading, spacing: 8) {
                    RuleMetric(label: "Kind", value: command.kind)
                    RuleMetric(label: "Runtime", value: command.transportLabel)
                    RuleMetric(label: "Attempts", value: String(command.attemptCount ?? 0))
                    RuleMetric(label: "Created", value: ConnectedDeviceDateFormatter.display(command.createdAt))
                    RuleMetric(label: "Delivered", value: ConnectedDeviceDateFormatter.display(command.deliveredAt))
                    RuleMetric(label: "Completed", value: ConnectedDeviceDateFormatter.display(command.completedAt))
                }

            }

            if let errorSummary = command.errorSummary?.nilIfBlank {
                Label(errorSummary, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let resultSummary = command.resultSummary?.nilIfBlank {
                Label(resultSummary, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
        )
    }
}

private struct HistoryStateView: View {
    let message: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label(message, systemImage: systemImage)
            .font(.subheadline)
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            )
    }
}

private func panelHeader(title: String, subtitle: String, refreshAction: @escaping () -> Void, isLoading: Bool) -> some View {
    HStack(alignment: .top, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline.weight(.semibold))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Color.gaiaMutedText)
                .fixedSize(horizontal: false, vertical: true)
        }

        Spacer(minLength: 8)

        Button(action: refreshAction) {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .buttonStyle(.bordered)
        .disabled(isLoading)
        .accessibilityLabel("Refresh \(title.lowercased())")
    }
}

private struct DeviceRulesSection: View {
    let rules: [ConnectedDeviceEventRule]
    let devices: [ConnectedDevice]
    let busyRuleId: String?
    let onCreate: () -> Void
    let onEdit: (ConnectedDeviceEventRule) -> Void
    let onToggle: (ConnectedDeviceEventRule) -> Void
    let onDelete: (ConnectedDeviceEventRule) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Device Rules")
                        .font(.headline.weight(.semibold))
                    Text("Watch device events, then notify you, post a message, or run GAIA.")
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button(action: onCreate) {
                    Label("Create Rule", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }

            if rules.isEmpty {
                Text("No device rules yet.")
                    .font(.subheadline)
                    .foregroundStyle(Color.gaiaMutedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 10) {
                    ForEach(rules) { rule in
                        DeviceRuleRow(
                            rule: rule,
                            deviceName: deviceName(for: rule),
                            isBusy: busyRuleId == rule.id,
                            onToggle: { onToggle(rule) },
                            onEdit: { onEdit(rule) },
                            onDelete: { onDelete(rule) }
                        )
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
        )
    }

    private func deviceName(for rule: ConnectedDeviceEventRule) -> String {
        guard let deviceId = rule.deviceId else {
            return "Any device"
        }

        return devices.first(where: { $0.id == deviceId })?.displayName ?? deviceId
    }
}

private struct DeviceRuleRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var router: AppRouter
    let rule: ConnectedDeviceEventRule
    let deviceName: String
    let isBusy: Bool
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rule.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("\(deviceName) - \(rule.eventType)")
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }

                (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))) {
                    RuleBadge(title: rule.actionDisplayName, tint: rule.actionTint)
                    RuleBadge(title: rule.enabled ? "Enabled" : "Paused", tint: rule.enabled ? .green : .orange)
                }
            }

            if let lastError = rule.lastError?.nilIfBlank {
                Label(lastError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 126), spacing: 10)], alignment: .leading, spacing: 8) {
                RuleMetric(label: "Attempted", value: rule.lastAttemptedAt.map(ConnectedDeviceDateFormatter.display) ?? "Never")
                RuleMetric(label: "Succeeded", value: rule.lastTriggeredAt.map(ConnectedDeviceDateFormatter.display) ?? "Never")
                RuleMetric(label: "Attempts", value: String(rule.attemptCount))
                RuleMetric(label: "Successes", value: String(rule.triggerCount))
            }

            DeviceActionsView {
                if let conversationId = rule.targetConversationId {
                    DeviceActionButton(
                        title: "Conversation", systemImage: "bubble.left.and.text.bubble.right",
                        tint: .blue, isLoading: false, isDisabled: false
                    ) {
                        router.activeConversationDestination = AppRouter.ConversationDestination(id: conversationId, runId: nil, approvalRequestId: nil)
                        router.navigateToHome()
                    }
                }
                DeviceActionButton(
                    title: rule.enabled ? "Pause" : "Enable",
                    systemImage: rule.enabled ? "pause.fill" : "play.fill",
                    tint: rule.enabled ? .orange : .green,
                    isLoading: isBusy,
                    isDisabled: isBusy,
                    action: onToggle
                )
                DeviceActionButton(
                    title: "Edit",
                    systemImage: "slider.horizontal.3",
                    tint: .blue,
                    isLoading: false,
                    isDisabled: isBusy,
                    action: onEdit
                )
                DeviceActionButton(
                    title: "Delete",
                    systemImage: "trash.fill",
                    tint: .red,
                    isLoading: false,
                    isDisabled: isBusy,
                    action: onDelete
                )
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
        )
    }
}

private struct RuleBadge: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(title)
            .font(.caption2.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(tint.opacity(0.12)))
            .overlay(Capsule(style: .continuous).strokeBorder(tint.opacity(0.28), lineWidth: 1))
    }
}

private struct RuleMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.gaiaMutedText)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct KeyboardDismissTapView: UIViewRepresentable {
    let onTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap)
    }

    func makeUIView(context: Context) -> CaptureView {
        let view = CaptureView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: CaptureView, context: Context) {
        context.coordinator.onTap = onTap
        uiView.installRecognizerIfNeeded()
    }

    static func dismantleUIView(_ uiView: CaptureView, coordinator _: Coordinator) {
        uiView.removeRecognizer()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: () -> Void

        init(onTap: @escaping () -> Void) {
            self.onTap = onTap
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else {
                return
            }

            onTap()
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let touchedView = touch.view else {
                return true
            }

            return !touchedView.isKeyboardDismissIgnoredControl
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool {
            true
        }
    }

    final class CaptureView: UIView {
        weak var coordinator: Coordinator?
        private weak var installedWindow: UIWindow?
        private var recognizer: UITapGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            installRecognizerIfNeeded()
        }

        func installRecognizerIfNeeded() {
            guard let window, installedWindow !== window else {
                return
            }

            removeRecognizer()

            guard let coordinator else {
                return
            }

            let recognizer = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = coordinator
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
            installedWindow = window
        }

        func removeRecognizer() {
            if let recognizer, let installedWindow {
                installedWindow.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
            installedWindow = nil
        }
    }
}

private struct DeviceRuleEditorView: View {
    @Binding var form: ConnectedDevicesViewModel.RuleForm
    let devices: [ConnectedDevice]
    let eventTypeOptions: [ConnectedDevicesViewModel.EventTypeOption]
    let errorMessage: String?
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    @FocusState private var focusedField: RuleEditorFocusedField?
    @State private var keyboardToolbarRefreshID = UUID()

    private var scopedEventTypeOptions: [ConnectedDevicesViewModel.EventTypeOption] {
        eventTypeOptions.filter { option in
            form.deviceId.isEmpty || option.deviceIds.isEmpty || option.deviceIds.contains(form.deviceId)
        }
    }

    var body: some View {
        ZStack {
            KeyboardDismissTapView {
                clearEditorFocus()
            }
            .frame(width: 0, height: 0)

            Form {
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                Section("Rule") {
                    TextField("Motion alert", text: $form.name)
                        .focused($focusedField, equals: .name)
                    Toggle("Enabled", isOn: $form.enabled)
                }

                Section("Trigger") {
                    Picker("Device", selection: $form.deviceId) {
                        Text("Any Device").tag("")
                        ForEach(devices) { device in
                            Text(device.displayName).tag(device.id)
                        }
                    }

                    Picker("Event Type", selection: eventTypeSelection) {
                        Text("Choose an event").tag("")
                        ForEach(scopedEventTypeOptions) { option in
                            Text(option.label).tag(option.value)
                        }
                        Text("Custom event type").tag("__custom__")
                    }

                    if form.usesCustomEventType {
                        TextField("sensor.motion.detected", text: $form.eventType)
                            .focused($focusedField, equals: .customEventType)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("Condition") {
                    Picker("Condition", selection: $form.conditionMode) {
                        ForEach(ConnectedDevicesViewModel.RuleConditionMode.allCases) { mode in
                            if mode != .unsupported || form.conditionMode == .unsupported {
                                Text(mode.title).tag(mode)
                            }
                        }
                    }

                    if form.conditionMode == .unsupported {
                        Text("This condition is preserved unchanged. Select another condition only to replace it.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if form.conditionMode == .timeWindow {
                        TextField("Timezone (optional)", text: $form.conditionTimezone).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("Start HH:mm", text: $form.conditionStart)
                        TextField("End HH:mm", text: $form.conditionEnd)
                    } else if form.conditionMode != .none {
                        TextField("payload.path", text: $form.conditionPath)
                            .focused($focusedField, equals: .conditionPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField(form.conditionMode == .payloadEquals ? "motion" : "70", text: $form.conditionValue)
                            .focused($focusedField, equals: .conditionValue)
                            .keyboardType(form.conditionMode == .payloadEquals ? .default : .decimalPad)
                    }
                }

                DeviceRuleEffectsEditor(effects: $form.effects, devices: devices, eventDeviceId: form.deviceId, eventType: form.eventType)

                Section("Safety") {
                    SafetyThresholdRow(
                        title: "Cooldown",
                        valueText: $form.cooldownSecondsText,
                        focusedField: $focusedField,
                        field: .cooldown,
                        range: cooldownRange,
                        step: 30,
                        presets: [(30, "30s"), (60, "1m"), (300, "5m"), (900, "15m"), (3600, "1h")],
                        unit: "seconds"
                    )

                    SafetyThresholdRow(
                        title: "Failure Backoff",
                        valueText: $form.failureBackoffSecondsText,
                        focusedField: $focusedField,
                        field: .failureBackoff,
                        range: failureBackoffRange,
                        step: 30,
                        presets: [(30, "30s"), (60, "1m"), (300, "5m"), (900, "15m"), (3600, "1h")],
                        unit: "seconds"
                    )

                    SafetyThresholdRow(
                        title: "Hourly Attempt Limit",
                        valueText: $form.hourlyAttemptLimitText,
                        focusedField: $focusedField,
                        field: .hourlyAttemptLimit,
                        range: 1...10000,
                        step: 1,
                        presets: [(1, "1"), (6, "6"), (12, "12"), (24, "24"), (100, "100")],
                        unit: "attempts"
                    )
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle(form.id == nil ? "Create Device Rule" : "Edit Device Rule")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: focusedField) { oldValue, newValue in
            if let oldValue, oldValue.isSafetyField {
                clampSafetyField(oldValue)
            }
            if newValue != nil {
                keyboardToolbarRefreshID = UUID()
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    clearEditorFocus()
                    onCancel()
                } label: {
                    Text("Cancel")
                }
                    .disabled(isSaving)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    normalizeSafetyFields()
                    clearEditorFocus()
                    onSave()
                } label: {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text(form.id == nil ? "Create" : "Save")
                    }
                }
                .disabled(isSaving)
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    clearEditorFocus()
                }
                .id(keyboardToolbarRefreshID)
            }
        }
    }

    private var eventTypeSelection: Binding<String> {
        Binding(
            get: {
                form.usesCustomEventType ? "__custom__" : form.eventType
            },
            set: { value in
                if value == "__custom__" {
                    form.usesCustomEventType = true
                    if scopedEventTypeOptions.contains(where: { $0.value == form.eventType }) {
                        form.eventType = ""
                    }
                } else {
                    form.usesCustomEventType = false
                    form.eventType = value
                }
            }
        )
    }

    private var cooldownRange: ClosedRange<Int> {
        (form.effects.contains { $0.type == "run_ai" } ? 30 : 0)...86400
    }

    private var failureBackoffRange: ClosedRange<Int> {
        (form.effects.contains { $0.type == "run_ai" } ? 60 : 0)...86400
    }

    private func normalizeSafetyFields() {
        RuleEditorFocusedField.safetyFields.forEach(clampSafetyField)
    }

    private func clampSafetyField(_ field: RuleEditorFocusedField) {
        switch field {
        case .cooldown:
            form.cooldownSecondsText = clampedText(form.cooldownSecondsText, range: cooldownRange)
        case .failureBackoff:
            form.failureBackoffSecondsText = clampedText(form.failureBackoffSecondsText, range: failureBackoffRange)
        case .hourlyAttemptLimit:
            form.hourlyAttemptLimitText = clampedText(form.hourlyAttemptLimitText, range: 1...10000)
        default:
            break
        }
    }

    private func clampedText(_ valueText: String, range: ClosedRange<Int>) -> String {
        guard let value = Int(valueText) else {
            return valueText
        }

        return String(min(max(value, range.lowerBound), range.upperBound))
    }

    private func clearEditorFocus() {
        if let focusedField, focusedField.isSafetyField {
            clampSafetyField(focusedField)
        }
        focusedField = nil
        dismissKeyboard()
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private enum RuleEditorFocusedField: CaseIterable, Hashable {
    case name
    case customEventType
    case conditionPath
    case conditionValue
    case message
    case instructions
    case cooldown
    case failureBackoff
    case hourlyAttemptLimit

    static let safetyFields: [RuleEditorFocusedField] = [.cooldown, .failureBackoff, .hourlyAttemptLimit]

    var isSafetyField: Bool {
        Self.safetyFields.contains(self)
    }
}

private struct SafetyThresholdRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    @Binding var valueText: String
    @FocusState.Binding var focusedField: RuleEditorFocusedField?
    let field: RuleEditorFocusedField
    let range: ClosedRange<Int>
    let step: Int
    let presets: [(value: Int, label: String)]
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(unit)
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    adjustButton(systemImage: "minus", delta: -step, isDisabled: currentValue.map { $0 <= range.lowerBound } ?? true)

                    TextField("0", text: $valueText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .font(.body.monospacedDigit())
                        .focused($focusedField, equals: field)
                        .frame(minWidth: 72, maxWidth: typeSize.isAccessibilitySize ? .infinity : 72)
                        .padding(.vertical, 7)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(focusedField == field ? Color.accentColor.opacity(0.55) : Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
                        )
                        .onChange(of: valueText) { _, newValue in
                            let digitsOnly = newValue.filter(\.isNumber)
                            if digitsOnly != newValue {
                                valueText = digitsOnly
                            }
                        }
                        .accessibilityLabel("\(title) value")

                    adjustButton(systemImage: "plus", delta: step, isDisabled: currentValue.map { $0 >= range.upperBound } ?? false)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.value) { preset in
                        Button {
                            valueText = String(clamped(preset.value))
                        } label: {
                            Text(preset.label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .foregroundStyle(isSelected(preset.value) ? Color.accentColor : .primary)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(isSelected(preset.value) ? Color.accentColor.opacity(0.16) : Color(uiColor: .tertiarySystemGroupedBackground))
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(isSelected(preset.value) ? Color.accentColor.opacity(0.45) : Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func adjustButton(systemImage: String, delta: Int, isDisabled: Bool) -> some View {
        Button {
            adjust(by: delta)
        } label: {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(isDisabled ? Color.gaiaMutedText.opacity(0.55) : Color.accentColor)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityLabel(delta < 0 ? "Decrease \(title)" : "Increase \(title)")
    }

    private var currentValue: Int? {
        Int(valueText)
    }

    private func adjust(by delta: Int) {
        valueText = String(clamped((currentValue ?? range.lowerBound) + delta))
    }

    private func clamped(_ value: Int) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func isSelected(_ presetValue: Int) -> Bool {
        currentValue == presetValue
    }
}

private struct ConnectedDeviceCard: View {
    let device: ConnectedDevice
    let recentEvents: [ConnectedDeviceEvent]
    let isBusy: Bool
    let onViewCapabilities: () -> Void
    let onViewEvents: () -> Void
    let onViewCommands: () -> Void
    let onDisconnect: () -> Void
    let onRotate: () -> Void
    let onRevoke: () -> Void
    let onForget: () -> Void

    private var connection: ConnectedDeviceConnection? {
        device.latestConnection
    }

    private var isRevoked: Bool {
        device.status.lowercased() == "revoked"
    }

    var body: some View {
        DeviceCardContainer(accent: device.statusTint) {
            DeviceCardHeader(
                iconName: device.platformIconName,
                title: device.displayName,
                subtitle: device.deviceSubtitle,
                status: device.status,
                statusTint: device.statusTint
            )

            DisclosureGroup("Capabilities & Components") {
                DeviceCapabilitiesView(device: device, onViewAll: onViewCapabilities)
                DeviceComponentsView(components: device.components)
                CapabilityStateView(device: device)
            }
            DisclosureGroup("Health & Connection") {
                DeviceHealthView(health: device.health)
                if let delivery = connection?.metadata?.eventDeliveryHealth {
                    DeviceFieldGrid(fields: [
                        DeviceField(label: "Pending Events", value: String(delivery.pendingCount)),
                        DeviceField(label: "Queued Bytes", value: String(delivery.pendingBytes)),
                        DeviceField(label: "Oldest Pending (ms)", value: delivery.oldestPendingAgeMs.map { String($0) }),
                        DeviceField(label: "Delivery", value: delivery.overflowed ? "Overflowed" : "Healthy")
                    ])
                }
                if let runtime = connection?.metadata?.runtime {
                    DeviceFieldGrid(fields: [
                        DeviceField(label: "Runtime", value: "\(runtime.name):\(runtime.instance)"),
                        DeviceField(label: "Profile", value: runtime.profile),
                        DeviceField(label: "Execution Identity", value: runtime.executionIdentity),
                        DeviceField(label: "Effective User", value: runtime.effectiveUserClass),
                        DeviceField(label: "Display", value: runtime.displayBackend)
                    ])
                }
                DeviceEventsSummaryView(device: device, recentEvents: recentEvents)

                DeviceFieldGrid(fields: [
                    DeviceField(label: "Device Kind", value: device.deviceKind),
                    DeviceField(label: "Transport", value: DeviceEnrollmentView.transportName(device.transport ?? "local_agent_websocket")),
                    DeviceField(label: "MQTT Provider", value: device.mqttProvider),
                    DeviceField(label: "Working Directory", value: connection?.workingDirectory ?? device.defaultWorkingDirectory),
                    DeviceField(label: "Allowed Roots", roots: connection?.allowedRoots ?? device.defaultAllowedRoots),
                    DeviceField(label: "Permissions", permissions: connection?.permissions ?? device.defaultPermissions),
                    DeviceField(label: "Created", value: ConnectedDeviceDateFormatter.display(device.createdAt)),
                    DeviceField(label: "Connected", value: ConnectedDeviceDateFormatter.display(connection?.connectedAt)),
                    DeviceField(label: "Disconnected", value: ConnectedDeviceDateFormatter.display(connection?.disconnectedAt)),
                    DeviceField(label: "Last Seen", value: ConnectedDeviceDateFormatter.display(connection?.lastHeartbeatAt ?? device.lastSeenAt)),
                    DeviceField(label: "Expires", value: ConnectedDeviceDateFormatter.display(connection?.expiresAt))
                ])

            }

            HStack(spacing: 12) {
                Button(action: onViewEvents) { Label("Events", systemImage: "dot.radiowaves.left.and.right") }
                Button(action: onViewCommands) { Label("Commands", systemImage: "terminal") }
            }.buttonStyle(.bordered).controlSize(.large).font(.subheadline)
            Menu {
                Button(action: onDisconnect) { Label("Disconnect", systemImage: "bolt.slash") }
                    .disabled(device.status.lowercased() != "online")
                Button(action: onRotate) { Label("Rotate Key", systemImage: "key") }
                    .disabled(isRevoked || device.mqttProvider == "azure_event_grid")
                Button(role: .destructive, action: onRevoke) { Label("Revoke Device", systemImage: "xmark.shield") }
                    .disabled(isRevoked)
                if isRevoked {
                    Button(role: .destructive, action: onForget) { Label("Forget Device", systemImage: "trash") }
                }
            } label: {
                HStack {
                    Label("Manage Device", systemImage: "ellipsis.circle")
                    Spacer()
                    if isBusy { ProgressView() }
                }.frame(minHeight: 44)
            }.disabled(isBusy)

        }
    }
}

private struct RotationResultPanel: View {
    let result: ConnectedDevicesViewModel.RotationResult
    let onCopyKey: () -> Void
    let onCopyCommand: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "key.fill")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Color.gaiaAccentMint)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Color.gaiaAccentMint.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text("New device key created")
                        .font(.headline.weight(.semibold))

                    Text("Copy this key now. GAIA stores only its hash and cannot show it again.")
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.gaiaMutedText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss rotated device key")
            }

            CommandCopyRow(label: "Device Key", command: result.response.deviceKey, onCopy: onCopyKey)
            CommandCopyRow(label: "Import On Device", command: result.importCommand, onCopy: onCopyCommand)
        }
        .padding(.vertical, 6)
    }
}

private struct CommandCopyRow: View {
    let label: String
    let command: String
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label.uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.gaiaMutedText)

                Spacer(minLength: 8)

                Button(action: onCopy) {
                    Label("Copy", systemImage: "doc.on.doc")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }

            Text(command)
                .font(.caption.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
                )
        }
    }
}

private struct EnrollmentHistoryRow: View {
    let enrollment: ConnectedDeviceEnrollment
    let isBusy: Bool
    let onCancel: () -> Void

    private var canCancel: Bool {
        enrollment.status.lowercased() == "pending" && enrollment.revokedAt == nil && enrollment.consumedAt == nil
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(enrollment.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text("\(enrollment.status.capitalized) • expires \(ConnectedDeviceDateFormatter.display(enrollment.expiresAt))")
                    .font(.caption)
                    .foregroundStyle(Color.gaiaMutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if canCancel {
                Button(action: onCancel) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Cancel")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isBusy)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct DeviceCapabilitySummary {
    let actionItems: [CapabilityDisplayItem]
    let eventItems: [CapabilityDisplayItem]
    let issueSummaries: [CapabilityIssueSummary]

    init(device: ConnectedDevice) {
        self.actionItems = CapabilityDisplayItem.actionItems(for: device)
        self.eventItems = CapabilityDisplayItem.eventItems(for: device)
        self.issueSummaries = CapabilityIssueSummary.items(for: device)
    }

    var actionLabels: [String] {
        actionItems.map(\.previewLabel)
    }

    var totalCount: Int {
        actionItems.count + eventItems.count + issueSummaries.reduce(0) { $0 + $1.affectedActions.count }
    }

    var hasContent: Bool {
        totalCount > 0
    }

    var viewAllTitle: String {
        totalCount > 4 ? "View all \(totalCount)" : "Details"
    }
}

struct CapabilityDisplayItem: Identifiable {
    enum Kind: String, CaseIterable, Identifiable {
        case action = "Actions"
        case event = "Events"

        var id: String { rawValue }
    }

    let id: String
    let title: String
    let identifier: String
    let subtitle: String?
    let kind: Kind
    let status: ConnectedDeviceActionAvailability?

    var previewLabel: String {
        title == identifier ? identifier : "\(title) (\(identifier))"
    }

    static func actionItems(for device: ConnectedDevice) -> [CapabilityDisplayItem] {
        let descriptors = (device.latestConnection?.actionDescriptors ?? []) + (device.actionDescriptors ?? [])
        let availabilityByAction = Dictionary(
            uniqueAvailability(for: device).map { ($0.action, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var items = descriptors.compactMap { descriptor -> CapabilityDisplayItem? in
            guard let action = descriptor.action?.nilIfBlank else {
                return nil
            }

            let title = descriptor.label?.nilIfBlank ?? action
            let subtitle = [descriptor.capabilityLabel?.nilIfBlank, descriptor.kind?.nilIfBlank, descriptor.permissionCategory?.nilIfBlank]
                .compactMap { $0 }
                .joined(separator: " • ")
                .nilIfBlank

            return CapabilityDisplayItem(
                id: "action-\(action)",
                title: title,
                identifier: action,
                subtitle: subtitle,
                kind: .action,
                status: availabilityByAction[action]
            )
        }

        let knownActions = Set(items.map(\.identifier))
        let fallbackActions = uniqueStrings((device.latestConnection?.supportedActions ?? []) + (device.supportedActions ?? []))
            .filter { !knownActions.contains($0) }
            .map { action in
                CapabilityDisplayItem(
                    id: "action-\(action)",
                    title: action,
                    identifier: action,
                    subtitle: nil,
                    kind: .action,
                    status: availabilityByAction[action]
                )
            }

        items.append(contentsOf: fallbackActions)
        return uniqueItems(items)
    }

    static func eventItems(for device: ConnectedDevice) -> [CapabilityDisplayItem] {
        let descriptors = (device.eventDescriptors ?? []) + (device.latestConnection?.eventDescriptors ?? [])
        var items = descriptors.map { descriptor in
            CapabilityDisplayItem(
                id: "event-\(descriptor.event)",
                title: descriptor.label?.nilIfBlank ?? descriptor.event,
                identifier: descriptor.event,
                subtitle: [descriptor.capabilityLabel?.nilIfBlank, descriptor.severity?.nilIfBlank, descriptor.description?.nilIfBlank]
                    .compactMap { $0 }
                    .joined(separator: " • ")
                    .nilIfBlank,
                kind: .event,
                status: nil
            )
        }

        let knownEvents = Set(items.map(\.identifier))
        let fallbackEvents = uniqueStrings((device.supportedEvents ?? []) + (device.latestConnection?.supportedEvents ?? []))
            .filter { !knownEvents.contains($0) }
            .map { event in
                CapabilityDisplayItem(
                    id: "event-\(event)",
                    title: event,
                    identifier: event,
                    subtitle: nil,
                    kind: .event,
                    status: nil
                )
            }

        items.append(contentsOf: fallbackEvents)
        return uniqueItems(items)
    }

    private static func uniqueItems(_ items: [CapabilityDisplayItem]) -> [CapabilityDisplayItem] {
        var seen = Set<String>()
        return items.filter { item in
            guard !seen.contains(item.id) else {
                return false
            }
            seen.insert(item.id)
            return true
        }
    }
}

private struct CapabilityIssueSummary: Identifiable {
    let id: String
    let status: String
    let reason: String
    let affectedActions: [String]
    let updatedAt: String?

    var title: String {
        let count = affectedActions.count
        if count == 1 {
            return "Capability issue"
        }
        return "\(count) capability issues"
    }

    var detail: String {
        let actionDetail = affectedActions.prefix(2).joined(separator: ", ")
        let suffix = affectedActions.count > 2 ? " +\(affectedActions.count - 2) more" : ""
        return [friendlyReason, "\(actionDetail)\(suffix)"].filter { !$0.isEmpty }.joined(separator: " • ")
    }

    var friendlyReason: String {
        reason
            .replacingOccurrences(of: "Error: ", with: "")
            .nilIfBlank
            ?? status.capitalized
    }

    var iconName: String {
        status.lowercased() == "degraded" ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill"
    }

    var tint: Color {
        switch status.lowercased() {
        case "failed", "error":
            return .red
        default:
            return .orange
        }
    }

    static func items(for device: ConnectedDevice) -> [CapabilityIssueSummary] {
        let unavailable = uniqueAvailability(for: device).filter {
            $0.status.lowercased() != "available"
        }

        let grouped = Dictionary(grouping: unavailable) { availability in
            [
                availability.status.lowercased(),
                availability.reason?.nilIfBlank ?? "\(availability.action) is \(availability.status)"
            ].joined(separator: "|")
        }

        return grouped.values.map { values in
            let first = values[0]
            return CapabilityIssueSummary(
                id: "\(first.status)-\(first.reason ?? first.action)",
                status: first.status,
                reason: first.reason?.nilIfBlank ?? "\(first.action) is \(first.status)",
                affectedActions: uniqueStrings(values.map(\.action)),
                updatedAt: values.compactMap(\.updatedAt).sorted().last
            )
        }
        .sorted { lhs, rhs in
            if lhs.status == rhs.status {
                return lhs.reason < rhs.reason
            }
            return lhs.status < rhs.status
        }
    }
}

private func uniqueAvailability(for device: ConnectedDevice) -> [ConnectedDeviceActionAvailability] {
    var seen = Set<String>()
    return ((device.latestConnection?.actionAvailability ?? []) + (device.actionAvailability ?? [])).filter { availability in
        let key = [availability.action, availability.status, availability.reason ?? ""].joined(separator: "|")
        guard !seen.contains(key) else {
            return false
        }
        seen.insert(key)
        return true
    }
}

private func uniqueStrings(_ values: [String]) -> [String] {
    var seen = Set<String>()
    return values.compactMap { value in
        guard let trimmed = value.nilIfBlank, !seen.contains(trimmed) else {
            return nil
        }
        seen.insert(trimmed)
        return trimmed
    }
}

private struct DeviceCapabilitiesView: View {
    let device: ConnectedDevice
    let onViewAll: () -> Void

    private var summary: DeviceCapabilitySummary {
        DeviceCapabilitySummary(device: device)
    }

    var body: some View {
        if summary.hasContent {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Capabilities".uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.gaiaMutedText)

                    Spacer(minLength: 8)

                    Button(action: onViewAll) {
                        Text(summary.viewAllTitle)
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }

                if !summary.actionLabels.isEmpty {
                    FlowChipList(values: summary.actionLabels, limit: 4)
                }

                if let issue = summary.issueSummaries.first {
                    Button(action: onViewAll) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: issue.iconName)
                                .foregroundStyle(issue.tint)
                                .font(.caption.weight(.semibold))
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(issue.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text(issue.detail)
                                    .font(.caption2)
                                    .foregroundStyle(Color.gaiaMutedText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.gaiaMutedText)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(issue.tint.opacity(0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(issue.tint.opacity(0.24), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct DeviceCapabilitiesDetailView: View {
    let device: ConnectedDevice

    @Environment(\.dismiss) private var dismiss
    @State private var selectedKind: CapabilityDisplayItem.Kind = .action
    @State private var searchText = ""

    private var summary: DeviceCapabilitySummary {
        DeviceCapabilitySummary(device: device)
    }

    private var filteredItems: [CapabilityDisplayItem] {
        let source = selectedKind == .action ? summary.actionItems : summary.eventItems
        guard let query = searchText.nilIfBlank?.lowercased() else {
            return source
        }

        return source.filter { item in
            [item.title, item.identifier, item.subtitle ?? "", item.status?.reason ?? ""]
                .contains { $0.lowercased().contains(query) }
        }
    }

    private var filteredIssues: [CapabilityIssueSummary] {
        guard let query = searchText.nilIfBlank?.lowercased() else {
            return summary.issueSummaries
        }

        return summary.issueSummaries.filter { issue in
            ([issue.status, issue.reason] + issue.affectedActions)
                .contains { $0.lowercased().contains(query) }
        }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.displayName)
                        .font(.headline.weight(.semibold))
                    Text("Actions, events, and availability reported by this connected device.")
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }

            Section {
                Picker("Capability type", selection: $selectedKind) {
                    ForEach(CapabilityDisplayItem.Kind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
            }

            if !summary.issueSummaries.isEmpty {
                Section("Capability Issues") {
                    ForEach(filteredIssues) { issue in
                        CapabilityIssueDetailRow(issue: issue)
                    }
                }
            }

            Section(selectedKind.rawValue) {
                if filteredItems.isEmpty {
                    ContentUnavailableView(
                        "No \(selectedKind.rawValue.lowercased()) found",
                        systemImage: selectedKind == .action ? "bolt.slash" : "tray",
                        description: Text(searchText.nilIfBlank == nil ? "This device has not reported any \(selectedKind.rawValue.lowercased())." : "Try a different search.")
                    )
                } else {
                    ForEach(filteredItems) { item in
                        CapabilityDetailRow(item: item)
                    }
                }
            }
        }
        .navigationTitle("Capabilities")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search capabilities")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    dismiss()
                }
            }
        }
    }
}

private struct CapabilityDetailRow: View {
    let item: CapabilityDisplayItem

    private var statusTint: Color {
        guard let status = item.status?.status.lowercased() else {
            return Color.gaiaAccentMint
        }

        switch status {
        case "available":
            return .green
        case "failed", "error":
            return .red
        default:
            return .orange
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(item.identifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.gaiaMutedText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if let status = item.status?.status {
                    RuleBadge(title: status.capitalized, tint: statusTint)
                }
            }

            if let subtitle = item.subtitle?.nilIfBlank {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Color.gaiaMutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let reason = item.status?.reason?.nilIfBlank {
                Label(reason.replacingOccurrences(of: "Error: ", with: ""), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(statusTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct CapabilityIssueDetailRow: View {
    let issue: CapabilityIssueSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(issue.friendlyReason, systemImage: issue.iconName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(issue.tint)
                .fixedSize(horizontal: false, vertical: true)

            FlowChipList(values: issue.affectedActions, limit: 6)

            if let updatedAt = issue.updatedAt?.nilIfBlank {
                Text("Updated \(ConnectedDeviceDateFormatter.display(updatedAt))")
                    .font(.caption2)
                    .foregroundStyle(Color.gaiaMutedText)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct DeviceEventDetailView: View {
    let event: ConnectedDeviceEvent
    let device: ConnectedDevice?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Label(event.eventType, systemImage: event.severity.lowercased() == "error" ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(event.severity.eventTint)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 8)

                        RuleBadge(title: event.severity.capitalized, tint: event.severity.eventTint)
                    }

                    Text(device?.displayName ?? event.deviceId)
                        .font(.caption)
                        .foregroundStyle(Color.gaiaMutedText)
                }
            }

            Section("Timing") {
                DeviceDetailField(label: "Occurred", value: ConnectedDeviceDateFormatter.display(event.occurredAt))
                DeviceDetailField(label: "Received", value: ConnectedDeviceDateFormatter.display(event.receivedAt))
                DeviceDetailField(label: "Connection", value: event.connectionId ?? "Not reported")
                DeviceDetailField(label: "Session", value: event.sessionId)
            }

            if let payload = event.payload {
                Section("Payload") {
                    Text(payload.prettyDisplay)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .navigationTitle("Event Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") {
                    dismiss()
                }
            }
        }
    }
}

private struct DeviceDetailField: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text(label)
                .foregroundStyle(Color.gaiaMutedText)
            Spacer(minLength: 12)
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }
}

private struct DeviceComponentsView: View {
    let components: [ConnectedDeviceComponent]?

    var body: some View {
        if let components, !components.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Components".uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.gaiaMutedText)

                VStack(spacing: 8) {
                    ForEach(components.prefix(4)) { component in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(component.label?.nilIfBlank ?? component.id)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text([component.type, component.role, component.connection].compactMap { $0?.nilIfBlank }.joined(separator: " - "))
                                    .font(.caption2)
                                    .foregroundStyle(Color.gaiaMutedText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 8)

                            RuleBadge(title: component.status.capitalized, tint: component.status.componentTint)
                        }
                    }
                }

                if components.count > 4 {
                    Text("+\(components.count - 4) more")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.gaiaMutedText)
                }
            }
        }
    }
}

private struct CapabilityStateView: View {
    let device: ConnectedDevice

    private var acceptedAt: String? {
        device.latestConnection?.capabilitySnapshotAcceptedAt ?? device.capabilitySnapshotAcceptedAt
    }

    var body: some View {
        if let acceptedAt = acceptedAt?.nilIfBlank {
            Label("Capability state accepted \(ConnectedDeviceDateFormatter.display(acceptedAt))", systemImage: "checkmark.seal.fill")
                .font(.caption)
                .foregroundStyle(Color.gaiaMutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DeviceHealthView: View {
    let health: ConnectedDeviceHealthSummary?

    var body: some View {
        if let health {
            VStack(alignment: .leading, spacing: 10) {
                Text("Health".uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.gaiaMutedText)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 12)], alignment: .leading, spacing: 10) {
                    HealthMetric(label: "Heartbeat", value: ConnectedDeviceDateFormatter.display(health.lastHeartbeatAt ?? health.lastSeenAt))
                    HealthMetric(label: "Last Event", value: ConnectedDeviceDateFormatter.display(health.lastEventAt))
                    HealthMetric(label: "Active Connections", value: String(health.activeConnectionCount))
                    HealthMetric(label: "Reconnects 24h", value: String(health.recentReconnectCount))
                    HealthMetric(label: "Pending Artifacts", value: health.artifactPendingCount.map { String($0) } ?? "Not reported")
                    HealthMetric(label: "Staged Bytes", value: health.artifactPendingBytes.map { String($0) } ?? "Not reported")
                }

                if let issue = health.lastIssue {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: issue.severity.lowercased() == "error" ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(issue.severity.lowercased() == "error" ? .red : .orange)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Last Issue")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.gaiaMutedText)

                            Text(issue.eventType)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

private struct DeviceEventsSummaryView: View {
    let device: ConnectedDevice
    let recentEvents: [ConnectedDeviceEvent]

    private var eventLabels: [String] {
        var values: [String] = []

        for descriptor in (device.eventDescriptors ?? []) + (device.latestConnection?.eventDescriptors ?? []) {
            let label = descriptor.label?.nilIfBlank.map { "\($0) (\(descriptor.event))" } ?? descriptor.event
            values.append(label)
        }

        values.append(contentsOf: (device.supportedEvents ?? []) + (device.latestConnection?.supportedEvents ?? []))

        var seen = Set<String>()
        return values.filter { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else {
                return false
            }
            seen.insert(trimmed)
            return true
        }
    }

    var body: some View {
        if !eventLabels.isEmpty || !recentEvents.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Events".uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.gaiaMutedText)

                if !eventLabels.isEmpty {
                    FlowChipList(values: eventLabels, limit: 4)
                }

                if let latestEvent = recentEvents.first {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: latestEvent.severity.lowercased() == "error" ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                            .foregroundStyle(latestEvent.severity.eventTint)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Latest Event")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.gaiaMutedText)

                            Text("\(latestEvent.eventType) - \(ConnectedDeviceDateFormatter.display(latestEvent.receivedAt))")
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

private struct HealthMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.gaiaMutedText)

            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DeviceCardContainer<Content: View>: View {
    let accent: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(accent)
                .frame(width: 3)
                .clipShape(Capsule(style: .continuous))
                .padding(.vertical, 14)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
        )
    }
}

private struct DeviceCardHeader: View {
    let iconName: String
    let title: String
    let subtitle: String
    let status: String
    let statusTint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: iconName)
                .font(.headline.weight(.semibold))
                .foregroundStyle(statusTint)
                .frame(width: 34, height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(statusTint.opacity(0.13))
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Color.gaiaMutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            StatusPill(status: status, tint: statusTint)
        }
    }
}

private struct StatusPill: View {
    let status: String
    let tint: Color

    var body: some View {
        Text(status.capitalized)
            .font(.caption2.weight(.bold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.12))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(tint.opacity(0.28), lineWidth: 1)
            )
    }
}

private struct DeviceField: Identifiable {
    enum Value {
        case text(String?)
        case roots([String]?)
        case permissions(ConnectedDevicePermissions?)
    }

    let id = UUID()
    let label: String
    let value: Value

    init(label: String, value: String?) {
        self.label = label
        self.value = .text(value)
    }

    init(label: String, roots: [String]?) {
        self.label = label
        self.value = .roots(roots)
    }

    init(label: String, permissions: ConnectedDevicePermissions?) {
        self.label = label
        self.value = .permissions(permissions)
    }
}

private struct DeviceFieldGrid: View {
    let fields: [DeviceField]

    private let columns = [GridItem(.adaptive(minimum: 138), spacing: 14, alignment: .topLeading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 6) {
                    Text(field.label.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.gaiaMutedText)

                    fieldValue(field.value)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func fieldValue(_ value: DeviceField.Value) -> some View {
        switch value {
        case .text(let text):
            if let text = text?.nilIfBlank {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                mutedText("Not reported")
            }
        case .roots(let roots):
            if let roots, !roots.isEmpty {
                FlowChipList(values: roots, limit: 3)
            } else {
                mutedText("Not reported")
            }
        case .permissions(let permissions):
            if let permissions {
                let allowedKeys = permissions.allowedKeys
                if allowedKeys.isEmpty {
                    mutedText("None")
                } else {
                    FlowChipList(values: allowedKeys, limit: 4)
                }
            } else {
                mutedText("Not reported")
            }
        }
    }

    private func mutedText(_ value: String) -> some View {
        Text(value)
            .font(.caption)
            .foregroundStyle(Color.gaiaMutedText)
    }
}

private struct FlowChipList: View {
    let values: [String]
    let limit: Int

    private var visibleValues: [String] {
        Array(values.prefix(limit))
    }

    private var remainingCount: Int {
        max(values.count - visibleValues.count, 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(visibleValues, id: \.self) { value in
                Text(value)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
                    )
            }

            if remainingCount > 0 {
                Text("+\(remainingCount) more")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.gaiaMutedText)
            }
        }
    }
}

private struct DeviceActionsView<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                content()
            }

            VStack(spacing: 10) {
                content()
            }
        }
    }
}

private struct DeviceActionButton: View {
    let title: String
    let systemImage: String
    let tint: Color
    let isLoading: Bool
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemImage)
                }

                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(isDisabled ? 0.08 : 0.13))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(tint.opacity(isDisabled ? 0.18 : 0.32), lineWidth: 1)
            )
            .foregroundStyle(isDisabled ? Color.gaiaMutedText : tint)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

private enum ConnectedDeviceDateFormatter {
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let internetFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func display(_ value: String?) -> String {
        guard let value = value?.nilIfBlank else {
            return "Not reported"
        }

        guard let date = fractionalFormatter.date(from: value) ?? internetFormatter.date(from: value) else {
            return value
        }

        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

private extension ConnectedDevice {
    var displayName: String {
        label?.nilIfBlank ?? deviceName?.nilIfBlank ?? "Connected device"
    }

    var deviceSubtitle: String {
        [platform?.nilIfBlank ?? "Unknown platform", clientVersion?.nilIfBlank ?? "Unknown version"]
            .joined(separator: " • ")
    }

    var statusTint: Color {
        switch status.lowercased() {
        case "online", "connected":
            return .green
        case "revoked":
            return .red
        case "offline", "disconnected", "expired":
            return .orange
        default:
            return Color.gaiaMutedText
        }
    }

    var platformIconName: String {
        switch platform?.lowercased() {
        case let value? where value.contains("mac"):
            return "macbook.and.iphone"
        case let value? where value.contains("windows"):
            return "desktopcomputer"
        case let value? where value.contains("linux"):
            return "terminal.fill"
        default:
            return "desktopcomputer"
        }
    }
}

private extension ConnectedDeviceCommandHistoryItem {
    var transportLabel: String {
        if runtimeKind == "embedded_http" || transport == "embedded_http" {
            return "Embedded HTTP"
        }

        switch transport {
        case "usb_serial_bridge":
            return "USB serial bridge"
        case "local_agent_websocket":
            return "Local-agent WebSocket"
        default:
            return runtimeKind?.nilIfBlank ?? "Unknown transport"
        }
    }
}

private extension ConnectedDevicesViewModel.FleetTab {
    var systemImage: String {
        switch self {
        case .overview:
            return "square.grid.2x2"
        case .devices:
            return "desktopcomputer"
        case .live:
            return "video"
        case .rules:
            return "slider.horizontal.3"
        case .events:
            return "dot.radiowaves.left.and.right"
        case .commands:
            return "terminal"
        }
    }
}

private extension String {
    var statusTint: Color {
        switch lowercased() {
        case "success", "succeeded", "online", "connected":
            return .green
        case "pending", "leased":
            return .blue
        case "blocked", "timeout", "expired", "canceled":
            return .orange
        case "error", "failed", "revoked":
            return .red
        default:
            return Color.gaiaMutedText
        }
    }

    var componentTint: Color {
        switch lowercased() {
        case "online":
            return .green
        case "degraded":
            return .orange
        case "offline":
            return .red
        default:
            return Color.gaiaMutedText
        }
    }
}

private extension JSONValue {
    var shortDisplay: String {
        let text: String
        switch self {
        case .string(let value):
            text = value
        case .number(let value):
            text = String(value)
        case .bool(let value):
            text = String(value)
        case .null:
            text = "null"
        case .array, .object:
            text = compactJSONString
        }

        return text.count > 72 ? "\(text.prefix(69))..." : text
    }

    var eventPreview: String {
        if let reason = nestedString(for: ["reason", "message", "error", "summary"]) {
            return reason.count > 96 ? "\(reason.prefix(93))..." : reason
        }

        if case .object(let object) = self,
           case .object(let details)? = object["details"] {
            for key in ["reason", "message", "error", "summary"] {
                if case .string(let value)? = details[key],
                   let trimmed = value.nilIfBlank {
                    return trimmed.count > 96 ? "\(trimmed.prefix(93))..." : trimmed
                }
            }
        }

        return shortDisplay
    }

    var prettyDisplay: String {
        guard let data = try? JSONEncoder.prettyConnectedDevicePayload.encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return shortDisplay
        }

        return string
    }

    var mediaId: String? {
        guard case .object(let object) = self else {
            return nil
        }

        for key in ["mediaId", "media_id", "imageMediaId", "snapshotMediaId"] {
            if case .string(let value)? = object[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }

        if case .object(let media)? = object["media"],
           case .string(let value)? = media["id"],
           !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return value
        }

        return nil
    }

    private func nestedString(for keys: [String]) -> String? {
        guard case .object(let object) = self else {
            return nil
        }

        for key in keys {
            if case .string(let value)? = object[key],
               let trimmed = value.nilIfBlank {
                return trimmed
            }
        }

        return nil
    }

    private var compactJSONString: String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return String(describing: self)
        }
        return string
    }
}

private extension JSONEncoder {
    static var prettyConnectedDevicePayload: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension ConnectedDeviceEnrollment {
    var displayName: String {
        requestedLabel?.nilIfBlank
            ?? requestedDeviceName?.nilIfBlank
            ?? requestedDeviceKind?.nilIfBlank
            ?? "Device enrollment"
    }
}

private extension ConnectedDeviceEventRule {
    var actionDisplayName: String {
        if effects.count > 1 { return "\(effects.count) effects" }
        switch effects.first?.type {
        case "run_ai":
            return "AI Run"
        case "post_message":
            return "Message"
        case "invoke_device_action": return "Device Action"
        case "realtime_media": return "Camera"
        default:
            return "Notify"
        }
    }

    var actionTint: Color {
        switch effects.first?.type {
        case "run_ai":
            return .purple
        case "post_message":
            return .blue
        default:
            return Color.gaiaAccentMint
        }
    }
}

private extension UIView {
    var isKeyboardDismissIgnoredControl: Bool {
        var currentView: UIView? = self

        while let view = currentView {
            let className = NSStringFromClass(type(of: view))
            if view is UIControl ||
                view is UITextField ||
                view is UITextView ||
                className.localizedCaseInsensitiveContains("TextField") ||
                className.localizedCaseInsensitiveContains("TextView") ||
                className.localizedCaseInsensitiveContains("TextInput") ||
                className.localizedCaseInsensitiveContains("Button") ||
                className.localizedCaseInsensitiveContains("Picker") {
                return true
            }

            currentView = view.superview
        }

        return false
    }
}

private extension String {
    var eventTint: Color {
        switch lowercased() {
        case "error":
            return .red
        case "warn", "warning":
            return .orange
        default:
            return Color.gaiaAccentMint
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
