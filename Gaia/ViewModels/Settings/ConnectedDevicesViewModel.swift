import GaiaSDK
import Foundation
import Combine

@MainActor
final class ConnectedDevicesViewModel: ObservableObject {
    enum RuleActionType: String, CaseIterable, Identifiable {
        case notify
        case postMessage = "post_message"
        case runAI = "run_ai"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .notify:
                return "Notification"
            case .postMessage:
                return "Post Message"
            case .runAI:
                return "Run GAIA"
            }
        }
    }

    enum RuleDelivery: String, CaseIterable, Identifiable {
        case notificationOnly = "notification_only"
        case dedicatedConversation = "dedicated_conversation"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .notificationOnly:
                return "Notification Only"
            case .dedicatedConversation:
                return "Dedicated Conversation"
            }
        }
    }

    enum RuleConditionMode: String, CaseIterable, Identifiable {
        case none
        case payloadEquals = "payload_equals"
        case numberGreaterThan = "number_greater_than"
        case numberLessThan = "number_less_than"
        case timeWindow = "time_window"
        case unsupported

        var id: String { rawValue }

        var title: String {
            switch self {
            case .none:
                return "None"
            case .payloadEquals:
                return "Payload Equals"
            case .numberGreaterThan:
                return "Number Greater Than"
            case .numberLessThan:
                return "Number Less Than"
            case .timeWindow:
                return "Time Window"
            case .unsupported:
                return "Unsupported"
            }
        }
    }

    enum FleetTab: String, CaseIterable, Identifiable {
        case overview
        case devices
        case live
        case rules
        case events
        case commands

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview:
                return "Overview"
            case .devices:
                return "Devices"
            case .live:
                return "Live"
            case .rules:
                return "Rules"
            case .events:
                return "Events"
            case .commands:
                return "Commands"
            }
        }
    }

    struct RuleForm: Equatable {
        var id: String?
        var name = ""
        var deviceId = ""
        var eventType = ""
        var usesCustomEventType = false
        var conditionMode: RuleConditionMode = .none
        var conditionPath = ""
        var conditionValue = ""
        var unsupportedCondition: ConnectedDeviceEventRuleCondition?
        var actionType: RuleActionType = .notify
        var delivery: RuleDelivery = .notificationOnly
        var title = ""
        var message = ""
        var instructions = ""
        var cooldownSeconds = 300
        var failureBackoffSeconds = 60
        var hourlyAttemptLimit = 12
        var cooldownSecondsText = "300"
        var failureBackoffSecondsText = "60"
        var hourlyAttemptLimitText = "12"
        var enabled = true
        var effects: [DeviceRuleEffect] = [DeviceRuleEffect()]
        var originalCondition: ConnectedDeviceEventRuleCondition?
        var originalConditionPath = ""
        var originalConditionValue = ""
        var conditionTimezone = ""
        var conditionStart = "09:00"
        var conditionEnd = "17:00"
    }

    struct EventTypeOption: Identifiable, Equatable {
        let value: String
        let label: String
        let deviceIds: Set<String>

        var id: String { value }
    }

    struct RotationResult: Equatable {
        let device: ConnectedDevice
        let runtime: String
        let response: RotateConnectedDeviceCredentialResponse
        let backendApiURL: String

        var importCommand: String {
            "GAIA_DEVICE_KEY=<paste-key-from-GAIA> yarn device:credentials import --runtime \(runtime) --backend \(backendApiURL) --device-id \(response.deviceId)"
        }
    }

    @Published private(set) var devices: [ConnectedDevice] = []
    @Published private(set) var enrollments: [ConnectedDeviceEnrollment] = []
    @Published private(set) var isLoading = false
    @Published var deviceActionId: String?
    @Published var enrollmentActionId: String?
    @Published var errorMessage: String?
    @Published var showRevoked = false
    @Published var rotationResult: RotationResult?
    @Published private(set) var eventRules: [ConnectedDeviceEventRule] = []
    @Published private(set) var recentEventsByDeviceId: [String: [ConnectedDeviceEvent]] = [:]
    @Published var ruleActionId: String?
    @Published var isShowingRuleEditor = false
    @Published var editingRule: ConnectedDeviceEventRule?
    @Published var ruleForm = RuleForm()
    @Published var ruleErrorMessage: String?
    @Published var isSavingRule = false
    @Published var selectedFleetTab: FleetTab = .overview
    @Published private(set) var fleetEvents: [ConnectedDeviceEvent] = []
    @Published private(set) var isLoadingFleetEvents = false
    @Published var fleetEventsErrorMessage: String?
    @Published private(set) var hasMoreFleetEvents = false
    @Published var fleetEventDeviceId = ""
    @Published var fleetEventType = ""
    @Published var fleetEventSeverity = ""
    @Published var fleetEventsHasMedia = false
    @Published private(set) var commandHistory: [ConnectedDeviceCommandHistoryItem] = []
    @Published private(set) var isLoadingCommands = false
    @Published var commandsErrorMessage: String?
    @Published private(set) var hasMoreCommands = false
    @Published var commandDeviceId = ""
    @Published var commandStatus = ""
    @Published var commandAction = ""
    @Published var commandRuntimeKind = ""
    @Published var isShowingEnrollment = false
    @Published var enrollmentForm = DeviceEnrollmentForm()
    @Published private(set) var runtimeCatalog: [ConnectedDeviceRuntime] = []
    @Published private(set) var createdEnrollment: CreateDeviceEnrollmentResponse?
    @Published private(set) var isCreatingEnrollment = false
    @Published var enrollmentError: String?

    var enrollmentCommand: String? {
        createdEnrollment.map { enrollmentForm.command(code: $0.userCode, backend: connectedDeviceService.backendApiURL) }
    }

    func openEnrollment() async {
        isShowingEnrollment = true
        enrollmentError = nil
        do { runtimeCatalog = try await connectedDeviceService.listRuntimeCatalog() }
        catch { enrollmentError = "Runtime catalog is unavailable. Enter a custom runtime or retry." }
    }

    func createEnrollment() async {
        guard !isCreatingEnrollment, createdEnrollment == nil else { return }
        isCreatingEnrollment = true
        enrollmentError = nil
        defer { isCreatingEnrollment = false }
        do {
            let request = try enrollmentForm.request(catalog: runtimeCatalog)
            createdEnrollment = try await connectedDeviceService.createEnrollment(request)
            await refresh()
        } catch { enrollmentError = "Could not create a pairing code. Check the fields and retry." }
    }

    func closeEnrollment() {
        guard !isCreatingEnrollment else { return }
        createdEnrollment = nil
        isShowingEnrollment = false
    }

    func chooseRuntime(_ name: String) {
        let old = runtimeCatalog.first { $0.name == enrollmentForm.runtimeName }
        enrollmentForm.runtimeName = name
        guard let runtime = runtimeCatalog.first(where: { $0.name == name }) else { return }
        if enrollmentForm.label.isEmpty || enrollmentForm.label == old?.defaultLabel { enrollmentForm.label = runtime.defaultLabel ?? "" }
        if enrollmentForm.deviceKind.isEmpty || enrollmentForm.deviceKind == old?.defaultDeviceKind || old == nil {
            enrollmentForm.deviceKind = runtime.defaultDeviceKind ?? ""
        }
        enrollmentForm.transport = runtime.transport ?? runtime.supportedTransports?.first ?? "local_agent_websocket"
    }

    private let connectedDeviceService: ConnectedDeviceService
    private let fleetHistoryPageSize = 50

    init(services: ServiceBundle) {
        self.connectedDeviceService = services.connectedDeviceService
    }

    init(connectedDeviceService: ConnectedDeviceService) {
        self.connectedDeviceService = connectedDeviceService
    }

    var visibleDevices: [ConnectedDevice] {
        showRevoked ? devices : devices.filter { $0.status.lowercased() != "revoked" }
    }

    var onlineDeviceCount: Int {
        devices.filter { $0.status.lowercased() == "online" }.count
    }

    var revokedDeviceCount: Int {
        devices.filter { $0.status.lowercased() == "revoked" }.count
    }

    var offlineDeviceCount: Int {
        devices.filter { $0.status.lowercased() != "online" && $0.status.lowercased() != "revoked" }.count
    }

    var degradedComponentCount: Int {
        devices.reduce(0) { count, device in
            count + (device.components ?? []).filter { component in
                let status = component.status.lowercased()
                return status == "degraded" || status == "offline"
            }.count
        }
    }

    var failedCommandCount: Int {
        commandHistory.filter { command in
            ["error", "failed", "timeout", "expired", "blocked", "canceled"].contains(command.status.lowercased())
        }.count
    }

    var nonRevokedDevices: [ConnectedDevice] {
        devices.filter { $0.status.lowercased() != "revoked" }
    }

    var eventTypeOptions: [EventTypeOption] {
        var options: [String: EventTypeOption] = [:]

        func addOption(eventType: String?, label: String? = nil, deviceId: String? = nil) {
            guard let value = eventType?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return
            }

            var deviceIds = options[value]?.deviceIds ?? []
            if let deviceId {
                deviceIds.insert(deviceId)
            }

            let existingLabel = options[value]?.label ?? value
            let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedLabel = if let trimmedLabel, !trimmedLabel.isEmpty, existingLabel == value {
                "\(trimmedLabel) (\(value))"
            } else {
                existingLabel
            }

            options[value] = EventTypeOption(value: value, label: resolvedLabel, deviceIds: deviceIds)
        }

        for device in devices {
            for descriptor in (device.eventDescriptors ?? []) + (device.latestConnection?.eventDescriptors ?? []) {
                addOption(eventType: descriptor.event, label: descriptor.label, deviceId: device.id)
            }

            for eventType in (device.supportedEvents ?? []) + (device.latestConnection?.supportedEvents ?? []) {
                addOption(eventType: eventType, deviceId: device.id)
            }

            for event in recentEventsByDeviceId[device.id] ?? [] {
                addOption(eventType: event.eventType, deviceId: device.id)
            }
        }

        for rule in eventRules {
            addOption(eventType: rule.eventType, deviceId: rule.deviceId)
        }

        return options.values.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            async let deviceList = connectedDeviceService.listDevices()
            async let enrollmentList = connectedDeviceService.listEnrollments(limit: 8)
            async let ruleList = connectedDeviceService.listEventRules(limit: 100)
            let loadedDevices = try await deviceList
            try Task.checkCancellation()
            devices = loadedDevices
            enrollments = (try? await enrollmentList) ?? []
            eventRules = (try? await ruleList) ?? []
            await loadRecentEvents(for: loadedDevices)
            await refreshCommands(showError: false)
            if selectedFleetTab == .events {
                await refreshFleetEvents(showError: false)
            }
        } catch is CancellationError { /* Cancellation needs no error message. */ }
        catch {
            errorMessage = "Could not refresh connected devices. Your previous device list is retained."
        }
    }

    func disconnectDevice(_ device: ConnectedDevice) async {
        await runDeviceAction(id: device.id) {
            _ = try await connectedDeviceService.disconnectDevice(device.id)
        }
    }

    func revokeDevice(_ device: ConnectedDevice) async {
        await runDeviceAction(id: device.id) {
            _ = try await connectedDeviceService.revokeDevice(device.id)
        }
    }

    func forgetDevice(_ device: ConnectedDevice) async {
        guard device.status == "revoked" else { return }
        await runDeviceAction(id: device.id) {
            try await connectedDeviceService.deleteDevice(device.id)
        }
    }

    func rotateDeviceCredential(_ device: ConnectedDevice) async {
        guard deviceActionId == nil, device.mqttProvider != "azure_event_grid" else { return }
        deviceActionId = device.id
        errorMessage = nil
        rotationResult = nil
        defer { deviceActionId = nil }

        do {
            let response = try await connectedDeviceService.rotateDeviceCredential(device.id)
            rotationResult = RotationResult(
                device: device,
                runtime: device.rotationRuntimeName,
                response: response,
                backendApiURL: connectedDeviceService.backendApiURL
            )
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancelEnrollment(_ enrollment: ConnectedDeviceEnrollment) async {
        guard enrollmentActionId == nil else { return }
        enrollmentActionId = enrollment.id
        errorMessage = nil
        defer { enrollmentActionId = nil }

        do {
            _ = try await connectedDeviceService.revokeEnrollment(enrollment.id)
            enrollments = try await connectedDeviceService.listEnrollments(limit: 8)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openCreateRule(deviceId: String = "", eventType: String = "") {
        editingRule = nil
        ruleForm = RuleForm(deviceId: deviceId, eventType: eventType, usesCustomEventType: !eventType.isEmpty)
        ruleErrorMessage = nil
        isShowingRuleEditor = true
    }

    func openEditRule(_ rule: ConnectedDeviceEventRule) {
        editingRule = rule
        ruleForm = form(for: rule)
        ruleErrorMessage = nil
        isShowingRuleEditor = true
    }

    func closeRuleEditor() {
        guard !isSavingRule else {
            return
        }

        isShowingRuleEditor = false
        editingRule = nil
        ruleErrorMessage = nil
        ruleForm = RuleForm()
    }

    func saveRule() async {
        guard !isSavingRule else { return }
        ruleErrorMessage = nil

        let payload: RulePayload
        do {
            payload = try buildRulePayload()
        } catch {
            ruleErrorMessage = error.localizedDescription
            return
        }

        isSavingRule = true
        defer { isSavingRule = false }

        do {
            if let ruleId = ruleForm.id {
                _ = try await connectedDeviceService.updateEventRule(ruleId: ruleId, payload.update)
            } else {
                _ = try await connectedDeviceService.createEventRule(payload.create)
            }
            isShowingRuleEditor = false
            editingRule = nil
            ruleForm = RuleForm()
            await refresh()
        } catch {
            ruleErrorMessage = error.localizedDescription
        }
    }

    func toggleRule(_ rule: ConnectedDeviceEventRule) async {
        guard ruleActionId == nil else { return }
        ruleActionId = rule.id
        errorMessage = nil
        defer { ruleActionId = nil }

        do {
            _ = try await connectedDeviceService.updateEventRule(
                ruleId: rule.id,
                UpdateConnectedDeviceEventRuleRequest(
                    name: nil,
                    enabled: !rule.enabled,
                    deviceId: rule.deviceId,
                    eventType: nil,
                    condition: rule.condition,
                    cooldownSeconds: nil,
                    failureBackoffSeconds: nil,
                    hourlyAttemptLimit: nil,
                    effects: nil,
                    originConversationId: nil
                )
            )
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteRule(_ rule: ConnectedDeviceEventRule) async {
        guard ruleActionId == nil else { return }
        ruleActionId = rule.id
        errorMessage = nil
        defer { ruleActionId = nil }

        do {
            try await connectedDeviceService.deleteEventRule(rule.id)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func dismissRotationResult() {
        rotationResult = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func loadSelectedTabIfNeeded() async {
        switch selectedFleetTab {
        case .overview, .commands:
            if commandHistory.isEmpty {
                await refreshCommands(showError: selectedFleetTab == .commands)
            }
        case .events:
            if fleetEvents.isEmpty {
                await refreshFleetEvents(showError: true)
            }
        case .devices, .rules, .live:
            break
        }
    }

    func openFleetTab(_ tab: FleetTab) {
        selectedFleetTab = tab
    }

    func openEvents(for device: ConnectedDevice? = nil) {
        if let device {
            fleetEventDeviceId = device.id
        }
        selectedFleetTab = .events
        Task { await refreshFleetEvents(showError: true) }
    }

    func openCommands(for device: ConnectedDevice? = nil) {
        if let device {
            commandDeviceId = device.id
        }
        selectedFleetTab = .commands
        Task { await refreshCommands(showError: true) }
    }

    func refreshFleetEvents(showError: Bool = true) async {
        isLoadingFleetEvents = true
        if showError {
            fleetEventsErrorMessage = nil
        }
        defer { isLoadingFleetEvents = false }

        do {
            let events = try await connectedDeviceService.listFleetEvents(
                deviceId: fleetEventDeviceId.nilIfBlank,
                eventType: fleetEventType.nilIfBlank,
                severity: fleetEventSeverity.nilIfBlank,
                hasMedia: fleetEventsHasMedia ? true : nil,
                limit: fleetHistoryPageSize,
                offset: 0
            )
            fleetEvents = events
            hasMoreFleetEvents = events.count == fleetHistoryPageSize
        } catch {
            if showError {
                fleetEventsErrorMessage = error.localizedDescription
            }
        }
    }

    func loadMoreFleetEvents() async {
        guard hasMoreFleetEvents, !isLoadingFleetEvents else {
            return
        }

        isLoadingFleetEvents = true
        fleetEventsErrorMessage = nil
        defer { isLoadingFleetEvents = false }

        do {
            let events = try await connectedDeviceService.listFleetEvents(
                deviceId: fleetEventDeviceId.nilIfBlank,
                eventType: fleetEventType.nilIfBlank,
                severity: fleetEventSeverity.nilIfBlank,
                hasMedia: fleetEventsHasMedia ? true : nil,
                limit: fleetHistoryPageSize,
                offset: fleetEvents.count
            )
            fleetEvents.append(contentsOf: events)
            hasMoreFleetEvents = events.count == fleetHistoryPageSize
        } catch {
            fleetEventsErrorMessage = error.localizedDescription
        }
    }

    func refreshCommands(showError: Bool = true) async {
        isLoadingCommands = true
        if showError {
            commandsErrorMessage = nil
        }
        defer { isLoadingCommands = false }

        do {
            let commands = try await connectedDeviceService.listCommands(
                deviceId: commandDeviceId.nilIfBlank,
                status: commandStatus.nilIfBlank,
                action: commandAction.nilIfBlank,
                runtimeKind: commandRuntimeKind.nilIfBlank,
                limit: fleetHistoryPageSize,
                offset: 0
            )
            commandHistory = commands
            hasMoreCommands = commands.count == fleetHistoryPageSize
        } catch {
            if showError {
                commandsErrorMessage = error.localizedDescription
            }
        }
    }

    func loadMoreCommands() async {
        guard hasMoreCommands, !isLoadingCommands else {
            return
        }

        isLoadingCommands = true
        commandsErrorMessage = nil
        defer { isLoadingCommands = false }

        do {
            let commands = try await connectedDeviceService.listCommands(
                deviceId: commandDeviceId.nilIfBlank,
                status: commandStatus.nilIfBlank,
                action: commandAction.nilIfBlank,
                runtimeKind: commandRuntimeKind.nilIfBlank,
                limit: fleetHistoryPageSize,
                offset: commandHistory.count
            )
            commandHistory.append(contentsOf: commands)
            hasMoreCommands = commands.count == fleetHistoryPageSize
        } catch {
            commandsErrorMessage = error.localizedDescription
        }
    }

    private func runDeviceAction(id: String, action: () async throws -> Void) async {
        guard deviceActionId == nil else { return }
        deviceActionId = id
        errorMessage = nil
        defer { deviceActionId = nil }

        do {
            try await action()
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadRecentEvents(for loadedDevices: [ConnectedDevice]) async {
        var eventsByDeviceId: [String: [ConnectedDeviceEvent]] = [:]

        await withTaskGroup(of: (String, [ConnectedDeviceEvent]).self) { group in
            for device in loadedDevices where device.status.lowercased() != "revoked" {
                group.addTask { [connectedDeviceService] in
                    let events = (try? await connectedDeviceService.listEvents(deviceId: device.id, limit: 10)) ?? []
                    return (device.id, events)
                }
            }

            for await (deviceId, events) in group {
                eventsByDeviceId[deviceId] = events
            }
        }

        recentEventsByDeviceId = eventsByDeviceId
    }

    private struct RulePayload {
        let create: CreateConnectedDeviceEventRuleRequest
        let update: UpdateConnectedDeviceEventRuleRequest
    }

    private func buildRulePayload() throws -> RulePayload {
        var form = ruleForm
        form.eventType = form.eventType.trimmingCharacters(in: .whitespacesAndNewlines)
        form.name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        form.conditionPath = form.conditionPath.trimmingCharacters(in: .whitespacesAndNewlines)
        form.conditionValue = form.conditionValue.trimmingCharacters(in: .whitespacesAndNewlines)
        form.title = form.title.trimmingCharacters(in: .whitespacesAndNewlines)
        form.message = form.message.trimmingCharacters(in: .whitespacesAndNewlines)
        form.instructions = form.instructions.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !form.eventType.isEmpty else {
            throw RuleValidationError("Choose or enter an event type.")
        }

        guard (1...10).contains(form.effects.count) else { throw RuleValidationError("A rule needs 1 to 10 effects.") }
        for effect in form.effects {
            if !effect.supported, editingRule?.effects.contains(where: { $0.fields == effect.fields }) == true { continue }
            try effect.validate(devices: nonRevokedDevices, eventDeviceId: form.deviceId, eventType: form.eventType)
        }
        let hasAI = form.effects.contains { $0.type == "run_ai" }

        let condition = try condition(from: form)
        let cooldownSeconds = try safetyValue(
            form.cooldownSecondsText,
            fallback: form.id == nil ? 300 : nil,
            range: hasAI ? 30...86400 : 0...86400,
            name: "Cooldown"
        )
        let failureBackoffSeconds = try safetyValue(
            form.failureBackoffSecondsText,
            fallback: form.id == nil ? 60 : nil,
            range: hasAI ? 60...86400 : 0...86400,
            name: "Failure backoff"
        )
        let hourlyAttemptLimit = try safetyValue(
            form.hourlyAttemptLimitText,
            fallback: form.id == nil ? 12 : nil,
            range: 1...10000,
            name: "Hourly attempt limit"
        )
        let deviceId = form.deviceId.isEmpty ? nil : form.deviceId

        let create = CreateConnectedDeviceEventRuleRequest(
            name: form.name.nilIfBlank,
            enabled: form.enabled,
            deviceId: deviceId,
            eventType: form.eventType,
            condition: condition,
            cooldownSeconds: cooldownSeconds,
            failureBackoffSeconds: failureBackoffSeconds,
            hourlyAttemptLimit: hourlyAttemptLimit,
            effects: form.effects,
            originConversationId: nil
        )
        let update = UpdateConnectedDeviceEventRuleRequest(
            name: form.name.nilIfBlank,
            enabled: form.enabled,
            deviceId: deviceId,
            eventType: form.eventType,
            condition: condition,
            cooldownSeconds: cooldownSeconds,
            failureBackoffSeconds: failureBackoffSeconds,
            hourlyAttemptLimit: hourlyAttemptLimit,
            effects: form.effects,
            originConversationId: nil
        )

        return RulePayload(create: create, update: update)
    }

    private func condition(from form: RuleForm) throws -> ConnectedDeviceEventRuleCondition? {
        switch form.conditionMode {
        case .none:
            return nil
        case .payloadEquals:
            guard !form.conditionPath.isEmpty else {
                throw RuleValidationError("Condition path is required.")
            }
            if form.conditionPath == form.originalConditionPath, form.conditionValue == form.originalConditionValue,
               case .payloadEquals = form.originalCondition { return form.originalCondition }
            let value = (try? JSONDecoder().decode(JSONValue.self, from: Data(form.conditionValue.utf8))) ?? .string(form.conditionValue)
            return .payloadEquals(path: form.conditionPath, value: value)
        case .numberGreaterThan:
            guard !form.conditionPath.isEmpty else {
                throw RuleValidationError("Condition path is required.")
            }
            guard let value = Double(form.conditionValue) else {
                throw RuleValidationError("Numeric conditions need a number.")
            }
            return .numberGreaterThan(path: form.conditionPath, value: value)
        case .numberLessThan:
            guard !form.conditionPath.isEmpty else {
                throw RuleValidationError("Condition path is required.")
            }
            guard let value = Double(form.conditionValue) else {
                throw RuleValidationError("Numeric conditions need a number.")
            }
            return .numberLessThan(path: form.conditionPath, value: value)
        case .timeWindow:
            for time in [form.conditionStart, form.conditionEnd] {
                guard time.range(of: "^([01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) != nil else {
                    throw RuleValidationError("Time windows use 24-hour HH:mm values.")
                }
            }
            return .timeWindow(timezone: form.conditionTimezone.nilIfBlank, start: form.conditionStart, end: form.conditionEnd)
        case .unsupported:
            return form.unsupportedCondition
        }
    }

    private func safetyValue(_ text: String, fallback: Int?, range: ClosedRange<Int>, name: String) throws -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, let fallback {
            return min(max(fallback, range.lowerBound), range.upperBound)
        }

        guard let value = Int(trimmed) else {
            throw RuleValidationError("\(name) must be a whole number.")
        }

        guard range.contains(value) else { throw RuleValidationError("\(name) is outside its allowed range.") }
        return value
    }

    private func normalizedActionType(for actionType: RuleActionType) -> RuleActionType {
        actionType
    }

    private func normalizedDelivery(for actionType: RuleActionType, selectedDelivery: RuleDelivery) -> RuleDelivery {
        switch actionType {
        case .notify:
            return selectedDelivery
        case .postMessage, .runAI:
            return .dedicatedConversation
        }
    }

    private func form(for rule: ConnectedDeviceEventRule) -> RuleForm {
        var form = RuleForm()
        form.id = rule.id
        form.name = rule.name
        form.deviceId = rule.deviceId ?? ""
        form.eventType = rule.eventType
        form.usesCustomEventType = !eventTypeOptions.contains { $0.value == rule.eventType }
        form.enabled = rule.enabled
        form.cooldownSeconds = rule.cooldownSeconds
        form.failureBackoffSeconds = rule.failureBackoffSeconds
        form.hourlyAttemptLimit = rule.hourlyAttemptLimit
        form.cooldownSecondsText = String(rule.cooldownSeconds)
        form.failureBackoffSecondsText = String(rule.failureBackoffSeconds)
        form.hourlyAttemptLimitText = String(rule.hourlyAttemptLimit)
        form.effects = rule.effects
        form.originalCondition = rule.condition

        switch rule.condition {
        case .payloadEquals(let path, let value):
            form.conditionMode = .payloadEquals
            form.conditionPath = path
            form.conditionValue = value.displayString
        case .numberGreaterThan(let path, let value):
            form.conditionMode = .numberGreaterThan
            form.conditionPath = path
            form.conditionValue = String(value)
        case .numberLessThan(let path, let value):
            form.conditionMode = .numberLessThan
            form.conditionPath = path
            form.conditionValue = String(value)
        case .timeWindow(let timezone, let start, let end):
            form.conditionMode = .timeWindow
            form.conditionTimezone = timezone ?? ""
            form.conditionStart = start
            form.conditionEnd = end
        case .some:
            form.conditionMode = .unsupported
            form.unsupportedCondition = rule.condition
        case .none:
            form.conditionMode = .none
        }

        form.originalConditionPath = form.conditionPath
        form.originalConditionValue = form.conditionValue
        return form
    }
}

private struct RuleValidationError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

private extension ConnectedDevice {
    var rotationRuntimeName: String {
        guard let clientKind = clientKind?.trimmingCharacters(in: .whitespacesAndNewlines), !clientKind.isEmpty else {
            return "<runtime>"
        }

        let suffix = "-device-runtime"
        if clientKind.hasSuffix(suffix) {
            let runtime = String(clientKind.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return runtime.isEmpty ? "<runtime>" : runtime
        }

        return clientKind
    }
}

private extension JSONValue {
    var displayString: String {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            return String(value)
        case .bool(let value):
            return String(value)
        case .object, .array:
            return String(describing: self)
        case .null:
            return ""
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
