import Foundation
import GaiaSDK

/// Describe the side effect before the owner confirms a preview.
enum InsightConfirmation: String {
    case approval = "Create approval chat"
    case checklist = "Start Fresh chat"
    case other = "Confirm action"

    init(action: String?) {
        switch action {
        case "create_reminder", "create_watcher", "create_workflow_draft": self = .approval
        case "delegate_checklist": self = .checklist
        default: self = .other
        }
    }

    var explanation: String? {
        switch self {
        case .approval:
            "Confirming starts a regular chat that can use memory. Open it to approve the automation. Cancel to leave without creating a chat."
        case .checklist:
            "Confirming starts a new Fresh chat for this checklist. Cancel to leave without creating a chat."
        case .other:
            nil
        }
    }
}

extension InsightActivity {
    /// Reopen an outstanding approval or running checklist after a cold launch.
    var pendingRunID: String? {
        switch status {
        case "review_requested", "queued", "running": runId
        default: nil
        }
    }
}

@MainActor
final class InsightDetailModel: ObservableObject {
    @Published private(set) var item: Insight?
    @Published private(set) var busy = false
    @Published private(set) var clock: InsightClock?
    @Published private(set) var actionsAvailable = false
    @Published private(set) var timedReminders = false
    @Published private(set) var learnOutcomes = false
    @Published private(set) var deliveryHint: String?
    @Published private(set) var reminderZone: TimeZone?
    @Published private(set) var previewAction: String?
    @Published private(set) var error: String?
    @Published private(set) var receipt: InsightActionReceipt?
    @Published var preview: InsightActionPreview?
    @Published var discussion: InsightDiscussion?
    private let api: InsightsClient
    private let id: String
    private let scope: InsightScope
    let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private var generation = UUID()
    private var previewRevision: Int?

    init(api: InsightsClient, id: String, scope: InsightScope) {
        self.api = api
        self.id = id
        self.scope = scope
    }

    var isCurrent: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }

    var plannableAppointment: Insight? {
        guard isCurrent, let item, item.kind == "meeting", item.classification == "verified",
              item.state == "active", item.assistantId == nil, item.projectId == nil else { return nil }
        return item
    }

    func invalidate() {
        generation = UUID()
        item = nil
        preview = nil
        discussion = nil
        previewRevision = nil
        actionsAvailable = false
        timedReminders = false
        learnOutcomes = false
        deliveryHint = nil
        reminderZone = nil
        previewAction = nil
        clock = nil
        receipt = nil
        busy = false
        error = nil
    }

    private func validate(_ record: Insight) throws {
        guard record.id == id, scope.contains(record), clock?.isCurrent(record.expiresAt) == true,
              !["withdrawn", "expired"].contains(record.state) else { throw NetworkError.invalidResponse }
    }

    func load() async {
        guard isCurrent else { invalidate(); return }
        let token = UUID()
        generation = token
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let status = try await api.status()
            guard accepts(token) else { return }
            guard status.available, !status.shadow else { throw NetworkError.invalidResponse }
            actionsAvailable = status.actionsEnabled
            if !actionsAvailable || timedReminders != (status.timedReminders == true) {
                preview = nil
                previewRevision = nil
            }
            timedReminders = status.timedReminders == true
            clock = try InsightClock(serverTime: status.serverTime)
            let record = try await api.detail(id)
            guard accepts(token) else { return }
            try validate(record)
            let needsZone = actionsAvailable && timedReminders && record.actions.contains("create_reminder")
            let hasDelivery = status.reliabilityEnabled == true && record.delivery != nil
            let prefs = needsZone || hasDelivery ? try await deliveryPreferences() : nil
            guard accepts(token) else { return }
            try validate(record)
            // Publish once after verification so controls don't disappear during each poll.
            let zone = prefs.flatMap { InsightTimeZone.resolve($0.timeZone) }
            if previewAction == "create_reminder", zone != reminderZone {
                preview = nil
                previewRevision = nil
            }
            reminderZone = zone
            learnOutcomes = hasDelivery && prefs?.personalize == true && prefs?.reliability?.learnOutcomes == true
            deliveryHint = hasDelivery ? alertRestriction(prefs, status: status) : nil
            if item?.revision != record.revision {
                preview = nil
                if receipt?.conversationId == nil { receipt = nil }
            }
            if item?.revision != record.revision || item?.summary != record.summary || record.state != "active" {
                discussion = nil
            }
            item = record
            error = nil
        } catch {
            guard accepts(token) else { return }
            invalidate()
            self.error = "This insight couldn’t be verified. It may have changed, expired, or become unavailable."
        }
    }

    private func deliveryPreferences() async throws -> InsightPreferences? {
        let prefs: InsightPreferences
        do {
            prefs = try await api.preferences()
        } catch let failure as NetworkError where [401, 403].contains(failure.insightStatusCode ?? 0) {
            throw failure
        } catch {
            // The verified detail can still be read without optional delivery controls.
            return nil
        }
        guard prefs.enabled, !prefs.paused, prefs.shadow != true, !prefs.sources.isEmpty,
              prefs.grantsAccess(to: scope) else { throw NetworkError.invalidResponse }
        return prefs
    }

    private func alertRestriction(_ prefs: InsightPreferences?, status: InsightsStatus) -> String? {
        guard let prefs else { return "Reload to check which alerts are available." }
        if scope.assistantId != nil { return "Assistant updates stay in this inbox." }
        if let project = scope.projectId, prefs.reliability?.alertProjects.contains(project) != true {
            return "This project is inbox only. Choose it under Project alerts to allow a generic alert."
        }
        if prefs.effectiveAlertLimit(on: status) == 0 { return "Your daily limit is zero. Alerts are off." }
        if prefs.level == "minimal" { return "Briefing only is on. Individual deadline alerts are off." }
        let notifications = status.allowsNotifications && (prefs.push || prefs.toast)
        if notifications { return nil }
        if scope == .personal && status.allowsVoice && prefs.voice {
            return "An update can be offered only during an eligible call. In-app alerts and push are off."
        }
        return "No alert channel is active. Review Sources and delivery to receive alerts."
    }

    func respond(_ action: InsightFeedback, until: Date? = nil) async -> Bool {
        await change { record, token in
            let updated = try await self.api.feedback(action, on: record, until: until)
            guard self.accepts(token) else { return }
            try self.validate(updated)
            self.item = updated
            self.preview = nil
            self.receipt = nil
        }
    }

    func respondToDelivery(_ action: InsightResponseAction, revision: Int) async -> Bool {
        await change { record, token in
            guard revision == record.revision, !action.isOutcome || self.learnOutcomes else {
                throw NetworkError.invalidResponse
            }
            let updated = try await self.api.respond(action, on: record)
            guard self.accepts(token) else { return }
            try self.validate(updated)
            self.item = updated
            self.preview = nil
            self.discussion = nil
            self.receipt = nil
        }
    }

    func prepareDiscussion(model: String) async {
        guard !busy, isCurrent, profile != nil, let item, item.state == "active" else { return }
        let token = generation
        busy = true
        defer { if token == generation { busy = false } }
        do {
            try validate(item)
            let review = try await api.prepareDiscussion(on: item, scope: scope, preferredModel: model)
            guard accepts(token) else { return }
            error = nil
            discussion = review
        } catch {
            guard accepts(token) else { return }
            await load()
            if self.item != nil { self.error = "This update or its destination changed. Review it before discussing." }
        }
    }

    func submitDiscussion(_ review: InsightDiscussion, message: String, confirmed: Bool,
                          streaming: Bool) async -> CreateRunResponse? {
        guard !busy, isCurrent, confirmed, discussion?.id == review.id, let item, item.state == "active" else {
            return nil
        }
        let token = generation
        busy = true
        defer { if token == generation { busy = false } }
        do {
            try validate(item)
            let result = try await api.sendDiscussion(review, message: message, regularChatConfirmed: confirmed,
                                                      providerStreamingEnabled: streaming)
            guard accepts(token), discussion?.id == review.id else { return nil }
            discussion = nil
            return result
        } catch {
            guard accepts(token) else { return nil }
            invalidate()
            self.error = "GAIA couldn’t confirm this message. Check Chats before trying again."
            return nil
        }
    }

    func review(_ action: String, timing: InsightReminderTiming? = nil, remindAt: Date? = nil) async {
        _ = await change { record, token in
            guard self.actionsAvailable, record.state == "active", record.actions.contains(action) else {
                throw NetworkError.invalidResponse
            }
            if self.timedReminders && action == "create_reminder" {
                guard let timing, let zone = self.reminderZone, let now = self.clock?.now else {
                    throw NetworkError.invalidResponse
                }
                let due = record.confirmedDueAt.flatMap(InsightClock.date)
                guard record.confirmedDueAt == nil || due != nil,
                      timing.reminderDate(now: now, due: due, timeZone: zone, custom: remindAt) != nil else {
                    throw NetworkError.invalidResponse
                }
            }
            let preview = try await self.api.preview(action, on: record, reminderTiming: timing, remindAt: remindAt)
            guard self.accepts(token) else { return }
            guard self.clock?.isCurrent(preview.expiresAt) == true else { throw NetworkError.invalidResponse }
            self.previewRevision = record.revision
            self.previewAction = action
            self.preview = preview
        }
    }

    func confirm(_ shown: InsightActionPreview) async {
        guard !busy, actionsAvailable, let item, previewRevision == item.revision,
              preview?.id == shown.id else { return }
        previewRevision = nil
        preview = nil
        let confirmed = await change(submitting: true) { record, token in
            guard record.state == "active", self.clock?.isCurrent(shown.expiresAt) == true else {
                throw NetworkError.invalidResponse
            }
            let response = try await self.api.confirm(shown, on: record)
            guard self.accepts(token) else { return }
            self.receipt = response
        }
        if confirmed { await load() }
    }

    private func accepts(_ token: UUID) -> Bool {
        isCurrent && generation == token && !Task.isCancelled
    }

    private func change(
        submitting: Bool = false, perform: (Insight, UUID) async throws -> Void
    ) async -> Bool {
        guard let item, isCurrent, !busy else { return false }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            try validate(item)
            error = nil
            try await perform(item, token)
            return accepts(token)
        } catch {
            guard accepts(token) else { return false }
            await load()
            guard isCurrent, !Task.isCancelled else { return false }
            self.error = submitting
                ? "The result couldn’t be confirmed. Check the latest state before requesting another action."
                : "This change couldn’t be applied. Review the latest state before trying again."
            return false
        }
    }
}
