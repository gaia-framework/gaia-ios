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

extension VoiceModel {
    var callLabel: String {
        let name: String = switch provider.lowercased() {
        case "azure": "Azure"
        case "google": "Google"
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

    /// A refresh must never move an explicit choice to another provider.
    /// Keep the existing Realtime preference for mixed catalogs.
    static func selectedForCall(
        in models: [VoiceModel], retaining id: String, provider: String, legacyModel: String?,
        preferredLive: String = ""
    ) -> VoiceModel? {
        let usable = models.filter(\.canStartCall)
        if !id.isEmpty { return usable.first { $0.id == id } }
        if !preferredLive.isEmpty {
            return usable.first { $0.id == preferredLive && $0.isLive }
        }
        let realtime = usable.filter { !$0.isLive }
        if let preferred = realtime.first(where: { $0.provider == provider && $0.providerModel == legacyModel }) {
            return preferred
        }
        if let fallback = realtime.first(where: { $0.provider == provider && $0.isDefault == true })
            ?? realtime.first(where: { $0.provider == provider }) ?? realtime.first {
            return fallback
        }
        return usable.first { $0.isDefault == true } ?? usable.first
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

struct VoiceCaptionRow: Identifiable, Sendable {
    let id: String
    let speaker: String
    let text: String

    init(_ caption: VoiceCaption) {
        id = caption.id; speaker = caption.speaker; text = caption.text
    }

    init(_ input: VoiceTypedInput) {
        id = "typed:\(input.messageId)"; speaker = "user"
        let images = input.imageMediaIds.count
        let label = images == 1 ? "1 image attached" : "\(images) images attached"
        text = images == 0 ? input.text : [input.text, label].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

struct LiveVoiceState: Sendable {
    var connection: VoiceConnectionState = .idle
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
    var rollingCaptions: [VoiceCaption] {
        ["user", "assistant"].compactMap { speaker in
            captions.last {
                $0.speaker == speaker && $0.sessionId == sessionId && $0.epoch == epoch &&
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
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
        return rows
    }
}
