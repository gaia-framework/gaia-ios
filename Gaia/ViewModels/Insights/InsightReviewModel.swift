import Foundation
import GaiaSDK

enum InsightReviewKind: Hashable {
    case catchUp, quiet

    var title: String {
        switch self {
        case .catchUp: "Since my last visit"
        case .quiet: "Why was GAIA quiet?"
        }
    }
}

enum InsightReviewGroup: String, CaseIterable {
    case urgent = "Urgent"
    case review = "For review"
    case suggestions = "Suggestions"

    init(_ item: Insight) {
        if item.urgent { self = .urgent }
        else if ["verified", "supported"].contains(item.classification) { self = .review }
        else { self = .suggestions }
    }
}

/// Keeps the experiment local. Only explicitly changed delivery fields go to the simulator.
struct InsightDeliveryDraft: Equatable {
    var quietStart: String
    var quietEnd: String
    var dailyLimit: Int
    var level: String
    var toast: Bool
    var push: Bool
    var voice: Bool

    init(_ prefs: InsightPreferences) {
        quietStart = prefs.quietStart
        quietEnd = prefs.quietEnd
        dailyLimit = prefs.dailyLimit
        level = prefs.level
        toast = prefs.toast
        push = prefs.push
        voice = prefs.voice
    }

    func changes(from saved: Self) -> InsightDeliveryPreview {
        InsightDeliveryPreview(
            quietStart: quietStart == saved.quietStart ? nil : quietStart,
            quietEnd: quietEnd == saved.quietEnd ? nil : quietEnd,
            dailyLimit: dailyLimit == saved.dailyLimit ? nil : dailyLimit,
            level: level == saved.level ? nil : .init(rawValue: level),
            toast: toast == saved.toast ? nil : toast,
            push: push == saved.push ? nil : push,
            voice: voice == saved.voice ? nil : voice
        )
    }
}

@MainActor
final class InsightReviewModel: ObservableObject {
    let scope: InsightScope
    let kind: InsightReviewKind
    private let api: InsightsClient
    private let authority = OAuthCredentialState.shared.currentAuthority
    private let profile = ServerProfile.current
    private var generation = UUID()
    private var clock: InsightClock?
    @Published private(set) var status: InsightsStatus?
    @Published private(set) var batch: InsightCatchUp?
    @Published private(set) var report: InsightQuietReport?
    @Published private(set) var saved: InsightDeliveryDraft?
    @Published private(set) var timeZone = ""
    @Published private(set) var busy = false
    @Published private(set) var acknowledging = false
    @Published private(set) var notice: String?
    @Published private(set) var error: String?
    @Published private(set) var simulated: InsightDeliveryDraft?
    @Published var draft: InsightDeliveryDraft? {
        didSet {
            if oldValue != draft {
                simulated = nil
                if kind == .quiet { notice = nil }
            }
        }
    }

    init(api: InsightsClient, scope: InsightScope, kind: InsightReviewKind) {
        self.api = api
        self.scope = scope
        self.kind = kind
    }

    var isCurrent: Bool { authority == OAuthCredentialState.shared.currentAuthority && profile == ServerProfile.current }
    var canCompare: Bool { !busy && draft != nil && saved != draft && simulated != draft }
    var comparison: InsightQuietReport.Simulation? { draft == simulated ? report?.preview : nil }
    var canReview: Bool {
        guard let batch, !busy, !batch.items.isEmpty, batch.checkpoint?.isEmpty == false else { return false }
        return batch.items.allSatisfy { clock?.isCurrent($0.expiresAt) == true }
    }

    func clear() {
        generation = UUID()
        busy = false
        acknowledging = false
        clock = nil
        status = nil
        batch = nil
        report = nil
        draft = nil
        simulated = nil
        saved = nil
        timeZone = ""
        error = nil
        notice = nil
    }

    private func accepts(_ token: UUID) -> Bool {
        isCurrent && token == generation && !Task.isCancelled
    }

    func load() async {
        guard isCurrent else { clear(); return }
        let token = UUID()
        generation = token
        busy = true
        error = nil
        defer { if generation == token { busy = false } }
        do {
            let health = try await api.status()
            guard accepts(token) else { return }
            guard health.reviewEnabled == true else { clear(); error = "Review is unavailable on this server."; return }
            status = health
            switch kind {
            case .catchUp:
                guard health.available, !health.shadow else {
                    clear()
                    error = "No updates are available while the service is off or in evaluation mode."
                    return
                }
                let page = try await api.catchUp(scope: scope)
                guard accepts(token) else { return }
                let time = try InsightClock(serverTime: page.asOf)
                guard page.items.allSatisfy({ time.isCurrent($0.expiresAt) }) else { throw NetworkError.invalidResponse }
                clock = time
                batch = page
            case .quiet:
                // The explanation stays accessible even when collection or delivery is off.
                let current = try await api.quiet(scope: scope)
                guard accepts(token) else { return }
                report = current
                simulated = nil
                let prefs = try? await api.preferences()
                guard accepts(token) else { return }
                let latest = prefs.map { prefs in
                    var current = InsightDeliveryDraft(prefs)
                    current.dailyLimit = prefs.effectiveAlertLimit(on: health)
                    return current
                }
                if saved != latest || timeZone != prefs?.timeZone { draft = latest }
                timeZone = prefs?.timeZone ?? ""
                saved = latest
            }
        } catch {
            guard accepts(token) else { return }
            clear()
            self.error = "GAIA couldn’t verify this view. Reconnect and try again."
        }
    }

    func acknowledge(_ shown: InsightCatchUp) async {
        guard isCurrent, canReview, batch?.checkpoint == shown.checkpoint, shown.scope == scope else { return }
        let token = generation
        acknowledging = true
        busy = true
        notice = nil
        defer {
            if generation == token {
                acknowledging = false
                busy = false
            }
        }
        do {
            let count = try await api.acknowledge(shown)
            guard accepts(token) else { return }
            notice = count == 1 ? "1 update reviewed. Your inbox is unchanged." :
                "\(count) updates reviewed. Your inbox is unchanged."
        } catch {
            guard accepts(token) else { return }
            notice = (error as? NetworkError)?.insightStatusCode == 409
                ? "These updates changed. Review the latest batch before marking it reviewed."
                : "GAIA couldn’t confirm the review. Check the latest updates before trying again."
        }
        // Even after a lost acknowledgement, re-read once. Never repeat the write automatically.
        batch = nil
        acknowledging = false
        await load()
    }

    func compare() async {
        guard isCurrent, canCompare, let saved, let draft else { return }
        let token = generation
        busy = true
        notice = nil
        defer { if token == generation { busy = false } }
        do {
            let result = try await api.quiet(scope: scope, preview: draft.changes(from: saved))
            guard accepts(token), self.draft == draft else { return }
            report = result
            simulated = draft
        } catch {
            guard accepts(token) else { return }
            if [401, 403, 404, 409].contains((error as? NetworkError)?.insightStatusCode ?? 0) {
                clear()
                await load()
            } else {
                notice = "Couldn’t preview these changes. No settings were saved."
            }
        }
    }
}
