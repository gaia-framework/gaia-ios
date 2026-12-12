import Foundation
import GaiaSDK

/// Hosting and paid speed preferences belong to one model in one sign-in session.
@MainActor
final class ChatModelPreferences {
    private var authority: UUID?
    private var fastModels: Set<String> = []
    private var choices: [String: VideoExecutionMode] = [:]

    func choice(for model: String, authority: UUID) -> VideoExecutionMode? {
        self.authority == authority ? choices[model] : nil
    }

    func isFast(_ model: String, authority: UUID) -> Bool {
        self.authority == authority && fastModels.contains(model)
    }

    func setFast(_ enabled: Bool, for model: String, authority: UUID) {
        updateAuthority(authority)
        if enabled { fastModels.insert(model) } else { fastModels.remove(model) }
    }

    private func updateAuthority(_ authority: UUID) {
        if self.authority != authority {
            fastModels.removeAll()
            choices.removeAll()
            self.authority = authority
        }
    }

    func remember(_ choice: VideoExecutionMode, for model: String, authority: UUID) {
        updateAuthority(authority)
        choices[model] = choice
    }
}

struct MediaReviewDraft {
    var mode: VideoReviewMode = .auto
    var start = ""
    var end = ""

    private func seconds(_ text: String) -> Double? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard value.allSatisfy({ $0.isNumber || $0 == "." }), let number = Double(value),
              number.isFinite, number >= 0 else { return nil }
        return number
    }

    var startSeconds: Double? { seconds(start) }
    var endSeconds: Double? { seconds(end) }

    var rangeIssue: String? {
        guard mode == .range else { return nil }
        guard let startSeconds, let endSeconds, endSeconds > startSeconds else {
            return "Enter a start time of zero or later and an end time after it, in seconds."
        }
        guard endSeconds <= 86_400 else { return "The end time cannot exceed 86,400 seconds." }
        return nil
    }
}

/// An execution preference can also apply to clips in history. Review scope is per new video.
struct ChatVideoReview {
    let capabilities: ModelVideoUnderstanding
    let preferredExecution: VideoExecutionMode?
    let newVideoCount: Int
    let draft: MediaReviewDraft
    var largestNewVideoBytes = 0
    var largestHistoryVideoBytes = 0
    var duration: Double?

    var execution: VideoExecutionMode {
        guard let preferredExecution, capabilities.allowedExecutionModes.contains(preferredExecution) else {
            return capabilities.defaultExecutionMode
        }
        return preferredExecution
    }

    var canChooseExecution: Bool {
        Set(capabilities.allowedExecutionModes).count > 1
    }

    var canChooseReview: Bool {
        newVideoCount == 1 && capabilities.reviewModes.contains(where: { $0 != .auto })
    }

    var review: VideoReviewMode {
        canChooseReview && capabilities.reviewModes.contains(draft.mode) ? draft.mode : .auto
    }

    var rangeIssue: String? {
        guard review == .range else { return nil }
        if let issue = draft.rangeIssue { return issue }
        if let duration, let end = draft.endSeconds, end > duration {
            return "The range must end within this video."
        }
        return nil
    }

    var historyNotice: String? {
        guard execution == .server, let maximum = capabilities.maxHostedVideoBytes,
              largestHistoryVideoBytes > maximum else { return nil }
        let size = Int64(maximum).formatted(.byteCount(style: .decimal))
        return "Provider processing skips earlier videos larger than \(size)."
    }

    var issue: String? {
        if execution == .server, let maximum = capabilities.maxHostedVideoBytes, largestNewVideoBytes > maximum {
            let size = Int64(maximum).formatted(.byteCount(style: .decimal))
            let action = canChooseExecution ? "Choose GAIA processing or a smaller video." : "Choose a smaller video or a different model."
            return "Provider processing accepts up to \(size) per attached video. \(action)"
        }
        return rangeIssue
    }

    var options: VideoUnderstandingOptions? {
        guard issue == nil else { return nil }
        // Pin the mode shown in the composer even if the deployment default changes before send.
        return VideoUnderstandingOptions(
            execution: execution,
            review: review == .auto ? nil : review,
            startSeconds: review == .range ? draft.startSeconds : nil,
            endSeconds: review == .range ? draft.endSeconds : nil
        )
    }
}

struct ChatAudioReview {
    let segmentSeconds: Int
    let duration: Double?
    let draft: MediaReviewDraft

    var issue: String? {
        guard draft.mode == .range else { return nil }
        if let end = draft.endSeconds, end > 28_800 {
            return "The audio range cannot end after 28,800 seconds."
        }
        if let issue = draft.rangeIssue { return issue }
        if let duration, let end = draft.endSeconds, end > duration {
            return "The range must end within this audio file."
        }
        return nil
    }

    var options: AudioUnderstandingOptions? {
        guard draft.mode == .range, issue == nil, let start = draft.startSeconds, let end = draft.endSeconds else {
            return nil
        }
        return AudioUnderstandingOptions(startSeconds: start, endSeconds: end)
    }
}

struct ChatMediaUploadStatus {
    let fileID: UUID
    let fileNumber: Int
    let fileCount: Int
    var progress: PreparedMediaUpload.Progress?

    var label: String {
        let step: String
        switch progress {
        case .preparing: step = "Preparing"
        case .finishing: step = "Saving"
        default: step = "Uploading"
        }
        return "\(step) file \(fileNumber) of \(fileCount)"
    }

    var fraction: Double? {
        switch progress {
        case .preparing(let completed, let total), .uploading(let completed, let total):
            return Double(completed) / Double(total)
        default: return nil
        }
    }
}
