import Combine
import CryptoKit
import Foundation
import GaiaSDK

struct CompanionPreferences: Codable, Equatable {
    enum Chat: String, Codable { case off, activity, expressive }
    enum Background: String, Codable { case off, important, all }

    var enabled = true
    var auto = false
    var chat: Chat = .off
    var background: Background = .off
    var style: CompanionDirection.Style = .balanced
    var personalize = false
    var still = false

    var showsChat: Bool { enabled && chat != .off }
    var tracksWork: Bool { enabled && background != .off }
    var canDirectChat: Bool { enabled && !still && chat == .expressive }
}

struct CompanionWork: Identifiable, Equatable {
    let id: String
    let conversation: String
    var activity: CompanionDirection.Activity
    var statusLabel: String?
    var needsAttention = false
    var refreshFailures = 0
    var terminal: Bool { [.completed, .failed, .cancelled].contains(activity) }

    // Pauses have their own inline card, but still need to follow the user out of the chat.
    static func background(id: String, conversation: String, approval: Bool, pause: RunExecutionPause?) -> Self {
        var item = Self(id: id, conversation: conversation, activity: approval ? .approval : .working)
        if !approval, let pause, pause.runId == id {
            item.statusLabel = pause.title
            item.needsAttention = true
        }
        return item
    }

    var title: String {
        if let statusLabel { return statusLabel }
        return switch activity {
        case .approval: "Waiting for approval"
        case .completed: "Completed"
        case .failed: "Task failed"
        case .cancelled: "Cancelled"
        case .tool: "Using a tool"
        case .researching: "Researching"
        case .working: "Working on your request"
        }
    }

    func updating(from response: RunRecoveryResponse) -> Self? {
        guard response.runId == id, response.conversationId == conversation else { return nil }
        var next = self
        switch response.status {
        case .completed: next.activity = .completed
        case .failed: next.activity = .failed
        case .cancelled: next.activity = .cancelled
        case .running, .queued:
            next.activity = response.pendingApproval?.status == .pending ? .approval : .working
        }
        return next
    }

    func updating(from run: RunDTO, owner: String?) -> Self? {
        guard run.id == id && run.conversationId == conversation else { return nil }
        if let owner, let user = run.userId, user != owner { return nil }
        var next = self
        next.refreshFailures = 0
        switch run.status {
        case .completed: next.activity = .completed
        case .failed: next.activity = .failed
        case .cancelled: next.activity = .cancelled
        case .running, .queued:
            next.activity = run.statusDetail == "waiting_for_approval" ? .approval : .working
        }
        next.needsAttention = run.isActive && ["waiting_for_budget", "waiting_for_recovery", "waiting_for_voice_context"]
            .contains(run.statusDetail ?? "")
        next.statusLabel = RunStatusPresentation.label(for: run)
        return next
    }

    func retrying(after error: Error) -> Self? {
        guard refreshFailures < 3 else { return nil }
        switch error {
        case NetworkError.apiError(let code, _, _), NetworkError.httpError(let code, _):
            guard [408, 429].contains(code) || (500...599).contains(code) else { return nil }
        case let failure as URLError:
            guard [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
                   .cannotFindHost, .dnsLookupFailed, .resourceUnavailable].contains(failure.code) else { return nil }
        default: return nil
        }
        var retry = self
        retry.refreshFailures += 1
        return retry
    }
}

/// Belongs to one service bundle. Never persist captions, work, approval details or reactions.
@MainActor
final class CompanionCenter: ObservableObject {
    let client: GaiaClient
    private var preferenceKey: String?
    private var owner: String?
    private var sessionEnding: AnyCancellable?
    fileprivate private(set) var chatConsentVersion = UUID()
    @Published var prefs: CompanionPreferences {
        didSet {
            if prefs.canDirectChat != oldValue.canDirectChat || prefs.personalize != oldValue.personalize {
                chatConsentVersion = UUID()
            }
            if !prefs.tracksWork { tasks = [] }
            if !prefs.enabled { activeManager?.showsCompanion = false }
            if !prefs.enabled || prefs.still { activeManager?.reactions.cancel(clear: true) }
            if let preferenceKey, let value = try? JSONEncoder().encode(prefs) {
                UserDefaults.standard.set(value, forKey: preferenceKey)
            }
        }
    }
    @Published private(set) var tasks: [CompanionWork] = []
    @Published private(set) var call: VoiceSessionManager?
    @Published var expanded = false
    @Published var previewing = false
    @Published private(set) var voicePresented = false
    private weak var activeManager: VoiceSessionManager?
    private var runKeys: [String] = []
    private var lastRunCue = Date.distantPast

    init(client: GaiaClient, persistent: Bool = true) {
        self.client = client
        var initial = CompanionPreferences()
        if persistent, let token = KeychainHelper.getFromKeychain(key: "BEARER_TOKEN"),
           let user = JWTUtility.decodePayload(token)?["sub"] as? String, !user.isEmpty {
            owner = user
            let digest = SHA256.hash(data: Data("\(client.apiRoot)|\(user)".utf8))
            let key = "companion.v1." + Data(digest).base64EncodedString()
            preferenceKey = key
            if let data = UserDefaults.standard.data(forKey: key),
               let saved = try? JSONDecoder().decode(CompanionPreferences.self, from: data) {
                initial = saved
            }
        }
        prefs = initial
        sessionEnding = NotificationCenter.default.publisher(for: .gaiaSessionEnding).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.preferenceKey = nil
                self.owner = nil
                self.prefs = CompanionPreferences(enabled: false)
                self.runKeys = []
                self.voicePresented = false
                self.activeManager = nil
                self.call?.dispose()
                self.call = nil
                self.expanded = false
            }
        }
    }

    /// Legacy realtime approval handlers belong to the presenting view. Only Live sessions
    /// have an independent task review owner capable of surviving navigation.
    func minimize(_ manager: VoiceSessionManager) {
        guard activeManager === manager, manager.canMinimize else { return }
        call = manager
        expanded = false
    }

    func release(_ manager: VoiceSessionManager) {
        manager.reactions.cancel(clear: true)
        manager.showsCompanion = false
        if call === manager { expanded = false; call = nil }
        if activeManager === manager {
            activeManager = nil
            voicePresented = false
        }
    }

    func presenting(_ manager: VoiceSessionManager) {
        activeManager = manager
        voicePresented = true
    }

    func resumeInline(_ manager: VoiceSessionManager) -> Bool {
        guard call === manager, !expanded, manager.isConnected else { return false }
        call = nil
        return true
    }

    // The inline panel can stay open after hang-up or a failed connection.
    var canPresentChat: Bool { prefs.showsChat && !voicePresented && !previewing }

    // Capture this on Send, before uploads or admission. A later opt-in cannot authorize old text.
    func chatConsent(reduceMotion: Bool) -> UUID? {
        guard canPresentChat, prefs.canDirectChat, !reduceMotion else { return nil }
        return chatConsentVersion
    }

    /// Remounting a row or moving it between screens must never repeat a paid cue.
    func claimRunCue(_ key: String, now: Date = Date()) -> Bool {
        guard canPresentChat, prefs.canDirectChat,
              !runKeys.contains(key), now.timeIntervalSince(lastRunCue) >= 2.4 else { return false }
        runKeys = Array((runKeys + [key]).suffix(128))
        lastRunCue = now
        return true
    }

    func follow(_ item: CompanionWork) {
        guard prefs.tracksWork, !item.terminal else { return }
        tasks = [item] + tasks.filter { $0.id != item.id && $0.conversation != item.conversation }.prefix(5)
    }

    func remove(conversation: String?) {
        tasks.removeAll { $0.conversation == conversation }
    }

    /// A deletion can arrive from another device while the call is minimized.
    /// Dismissing the dock or reopening the chat must never trigger this path.
    func conversationDeleted(_ id: String) {
        remove(conversation: id)
        activeManager?.disconnectIfDeleted(id)
    }

    var visible: [CompanionWork] {
        guard prefs.tracksWork else { return [] }
        return tasks.filter {
            $0.refreshFailures == 0 && (prefs.background == .all || $0.activity == .approval || $0.needsAttention || $0.terminal)
        }
    }

    func refreshWork() async {
        while prefs.tracksWork && !tasks.isEmpty && !Task.isCancelled {
            await pollWork { id in
                // Fetch only the run metadata, never its partial message or approval arguments.
                try await client.runs.getRun(client.voice.pathIdentity(id))
            }
            if tasks.allSatisfy(\.terminal) { return }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func pollWork(fetch: (String) async throws -> RunDTO) async {
        for item in tasks where !item.terminal {
            guard prefs.tracksWork, !Task.isCancelled else { return }
            guard tasks.contains(item) else { continue }
            let next: CompanionWork?
            do {
                let run = try await fetch(item.id)
                next = item.updating(from: run, owner: owner)
            } catch {
                // Keep transient failures hidden until a fresh, authorized snapshot restores the row.
                next = item.retrying(after: error)
            }
            guard !Task.isCancelled, let index = tasks.firstIndex(of: item) else { continue }
            if let next {
                if item != next { tasks[index] = next }
            } else {
                tasks.remove(at: index)
            }
        }
    }
}

/// One short-lived request per event. Rendering and audio never wait on a decision.
@MainActor
final class CompanionDirector: ObservableObject {
    @Published private(set) var direction: CompanionDirection?
    @Published private(set) var cue = 0
    private var history: [CompanionDirection] = []
    private var request: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var generation = UUID()
    private var lastKey: String?

    func cancel(clear: Bool = false) {
        generation = UUID()
        request?.cancel()
        expiry?.cancel()
        request = nil
        expiry = nil
        // A replacement surface must not replay the last gesture. Keep recent
        // direction history for the next turn in the same call.
        if direction != nil { direction = nil }
        if clear {
            history = []
            lastKey = nil
        }
    }

    func direct(_ event: CompanionEvent, key: String, center: CompanionCenter, delay: Int = 100) {
        guard key != lastKey, center.prefs.enabled, !center.prefs.still else { return }
        cancel()
        let token = generation
        let client = center.client
        let prefs = center.prefs
        let consentVersion = center.chatConsentVersion
        let previous = history
        request = Task { [weak self, weak center] in
            do {
                try await Task.sleep(for: .milliseconds(delay))
                guard self?.generation == token, center?.prefs == prefs else { return }
                switch event {
                case .message, .runActivity:
                    guard center?.chatConsentVersion == consentVersion,
                          center?.claimRunCue(key) == true else { return }
                default: break
                }
                self?.lastKey = key
                let reply = try await client.decideCompanion(event, style: prefs.style, history: previous)
                guard !Task.isCancelled, let self, generation == token, center?.prefs == prefs else { return }
                history = Array((previous + [reply]).suffix(4))
                cue += 1
                direction = reply
                expiry?.cancel()
            } catch {
                // A network or validation failure leaves ordinary activity motion intact.
            }
        }
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(3200 + delay))
            guard !Task.isCancelled, self?.generation == token else { return }
            self?.cancel()
        }
    }
}
