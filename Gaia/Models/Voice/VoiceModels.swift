import GaiaSDK
import Foundation

/// Only a successful refresh can offer a model for a new call.
enum VoiceModelCatalog {
    case idle, loading, loaded([VoiceModel]), failed

    var models: [VoiceModel] {
        if case let .loaded(models) = self { return models }
        return []
    }

    var unavailableReason: String? {
        switch self {
        case .idle, .loading: nil
        case .failed: "Voice models couldn’t be loaded."
        case .loaded(let models):
            models.contains(where: \.canStartCall) ? nil : "No voice models are available right now."
        }
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

enum LiveToolHandling: String, CaseIterable {
    case automatic, client, responses

    var label: String {
        switch self {
        case .automatic: "Use default"
        case .client: "GAIA (client)"
        case .responses: "Provider (Responses)"
        }
    }
}

extension VoiceModel {
    var toolHandlingModes: [LiveToolHandling] {
        guard isLive, capabilities.delegatedWork else { return [] }
        let known: [LiveToolHandling] = [.client, .responses]
        guard let modes = capabilities.delegationModes else {
            // Older servers list only the deployment default for multi-mode models.
            return known.contains { $0.rawValue == defaultDelegationMode } ? known : []
        }
        return known.filter { modes.contains($0.rawValue) }
    }

    func delegationMode(for choice: LiveToolHandling) -> String? {
        let modes = toolHandlingModes
        if modes.count == 1 { return modes.first?.rawValue }
        return modes.contains(choice) ? choice.rawValue : nil
    }

    var needsVoiceSearch: Bool { voices.count > 30 }

    func matchingVoices(_ search: String) -> [RealtimeVoiceInfo] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return voices }

        return voices.filter { voice in
            [voice.displayName, voice.tone, voice.type].contains { $0?.localizedCaseInsensitiveContains(query) == true }
        }
    }

    var callLabel: String {
        let name: String = switch provider.lowercased() {
        case "azure": "Azure"
        case "google": "Google"
        case "meta": "Meta"
        case "openai": "OpenAI"
        case "xai": "xAI"
        default: provider
        }
        if name.isEmpty || displayName.lowercased().hasSuffix("(\(name.lowercased()))") { return displayName }
        return "\(displayName) · \(name)"
    }

    var canStartCall: Bool {
        compatible && availability.configured && !voices.isEmpty
    }

    /// Preserve the existing provider order, then choose within OpenAI. Older
    /// catalogs can offer GPT-Live 1.2 without marking a Live default.
    private static func initialCallModel(in usable: [VoiceModel]) -> VoiceModel? {
        let first = usable.first { !$0.isLive }
            ?? usable.first { $0.provider != "openai" && $0.isDefault == true }
            ?? usable.first
        guard first?.provider == "openai" else { return first }

        let live = usable.filter { $0.isLive && $0.provider == "openai" }
        return live.first { $0.isDefault == true }
            ?? live.first { $0.providerModel == "gpt-live-1.2" && $0.isDefault == nil }
            ?? first
    }

    /// A refresh must never move an explicit choice to another provider.
    static func selectedForCall(
        in models: [VoiceModel], retaining id: String, provider: String, legacyModel: String?,
        preferredLive: String? = nil
    ) -> VoiceModel? {
        let usable = models.filter(\.canStartCall)
        if !id.isEmpty { return usable.first { $0.id == id } }
        if let preferredLive, !preferredLive.isEmpty {
            return usable.first { $0.id == preferredLive && $0.isLive }
        }
        if preferredLive == nil && provider.isEmpty && legacyModel == nil {
            return initialCallModel(in: usable)
        }

        let realtime = usable.filter { !$0.isLive }
        let matching = realtime.filter { $0.provider == provider }
        if let preferred = matching.first(where: { $0.providerModel == legacyModel })
            ?? matching.first(where: { $0.isDefault == true }) ?? matching.first {
            return preferred
        }
        if preferredLive == "" { return provider.isEmpty ? realtime.first : nil }
        return realtime.first ?? usable.first { $0.isDefault == true } ?? usable.first
    }

    func callVoice(preferred: String) -> String {
        if voices.contains(where: { $0.id == preferred }) { return preferred }
        if voices.contains(where: { $0.id == defaultVoice }) { return defaultVoice }
        return voices.first?.id ?? ""
    }
}

struct VoiceClipUpdate: Sendable {
    static let notification = Notification.Name("gaia.voice.clip.updated")
    let sessionId: String
    let entryId: String
}

enum VoiceConnectionState: String, Sendable { case idle, connecting, active, recovering, closing, closed, failed }

/// Saved typed messages remain separate from provider transcript evidence.
struct VoiceTypedInput: Sendable, Equatable {
    let messageId: String
    let text: String
    let imageMediaIds: [String]
    let afterCaptionId: String?
}

/// Display-only speech in progress. Never a transcript entry or evidence for an action.
struct VoiceCaptionPreview: Equatable, Sendable {
    let id: String
    let speaker: String
    let text: String
}

struct VoiceCaptionRow: Identifiable, Sendable {
    let id: String
    let speaker: String
    let text: String

    let isPreview: Bool

    init(_ preview: VoiceCaptionPreview) {
        id = "preview:\(preview.speaker):\(preview.id)"
        speaker = preview.speaker
        text = preview.text
        isPreview = true
    }

    init(_ caption: VoiceCaption) {
        isPreview = false
        id = caption.id; speaker = caption.speaker; text = caption.text
    }

    init(_ input: VoiceTypedInput) {
        isPreview = false
        id = "typed:\(input.messageId)"; speaker = "user"
        let images = input.imageMediaIds.count
        let label = images == 1 ? "1 image attached" : "\(images) images attached"
        text = images == 0 ? input.text : [input.text, label].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct LiveVoiceState: Sendable {
    var connection: VoiceConnectionState = .idle {
        didSet {
            if connection != .active { captionPreviews.removeAll() }
        }
    }
    /// Recovery keeps the established call owner. An initial connection has no owner to restore.
    var canMinimize: Bool {
        connection == .active || (connection == .recovering && sessionId != nil)
    }
    var sessionId: String?
    var conversationId: String?
    var epoch = 0
    var generation = 0
    var cameraAvailable = false
    var textContext = true
    var muted = false
    var outputMuted = false
    var offeredInsight = false
    var offeredBriefingCount: Int?
    var recordingAllowed = false
    var recordingActive = false
    var recordingStatus = "off"
    var recordingWarning: String?
    var restoredContext = false
    var duration: TimeInterval = 0
    var captions: [VoiceCaption] = []
    var captionPreviews: [VoiceCaptionPreview] = []
    var typedInputs: [VoiceTypedInput] = []
    var recordings: [VoiceRecording] = []
    var taskRunIds: [String] = []
    var error: String?
    var pendingText = false
    var usageSeconds: Double?
    var usageComplete = false
    var inputLevel: Float = 0
    var outputLevel: Float = 0
    var playbackInterruptions = 0
}

extension LiveVoiceState {
    /// A remount or a recovered connection can contain a transcript from an earlier
    /// epoch. Its entry numbers must neither authorize old text nor hide a new turn.
    var companionCaptionBoundary: Int? {
        captions.last { acceptsCompanionCaption($0, after: nil) }?.index
    }

    func acceptsCompanionCaption(_ caption: VoiceCaption, after boundary: Int?) -> Bool {
        guard let sessionId, caption.sessionId == sessionId, caption.epoch == epoch else { return false }
        return boundary.map { caption.index > $0 } ?? true
    }

    /// A reply can race the final transcription. Only the latest caller line is eligible.
    func companionDelay(for caption: VoiceCaption, after boundary: Int?) -> Int? {
        guard caption.speaker == "user", acceptsCompanionCaption(caption, after: boundary),
              !caption.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let next = captions.last { $0.index > caption.index && acceptsCompanionCaption($0, after: boundary) }
        if next?.speaker == "user" { return nil }
        if caption.partial { return next?.speaker == "assistant" ? 250 : nil }
        return next?.speaker == "assistant" ? 0 : 350
    }

    /// With overlapping speech both speakers can have a partial line at once.
    /// Replace the line as its revision advances, keeping the other speaker visible.
    var rollingCaptions: [VoiceCaptionRow] {
        ["user", "assistant"].compactMap { speaker in
            if let preview = captionPreviews.first(where: { $0.speaker == speaker }) {
                return VoiceCaptionRow(preview)
            }
            return captions.last {
                $0.speaker == speaker && $0.sessionId == sessionId && $0.epoch == epoch &&
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.map(VoiceCaptionRow.init)
        }
    }

    /// Prefer speech in progress on a compact preview. The full two-speaker
    /// projection is grouped by speaker, so its last row can be an older turn.
    var currentCameraCaption: VoiceCaptionRow? {
        if let preview = captionPreviews.last { return VoiceCaptionRow(preview) }
        return captions.last {
            $0.sessionId == sessionId && $0.epoch == epoch &&
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map(VoiceCaptionRow.init)
    }

    var captionRows: [VoiceCaptionRow] {
        let anchored = Dictionary(grouping: typedInputs, by: \.afterCaptionId)
        var rows = (anchored[nil] ?? []).map(VoiceCaptionRow.init)
        for caption in captions {
            rows.append(VoiceCaptionRow(caption))
            rows.append(contentsOf: (anchored[caption.id] ?? []).map(VoiceCaptionRow.init))
        }
        let ids = Set(captions.map(\.id))
        rows.append(contentsOf: typedInputs.filter {
            guard let anchor = $0.afterCaptionId else { return false }
            return !ids.contains(anchor)
        }.map(VoiceCaptionRow.init))
        rows.append(contentsOf: captionPreviews.map(VoiceCaptionRow.init))
        return rows
    }
}
