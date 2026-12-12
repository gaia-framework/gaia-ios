import GaiaSDK
import SwiftUI

private extension VideoExecutionMode {
    var title: String { self == .client ? "GAIA" : "Provider" }
}

private extension VideoReviewMode {
    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .full: return "Full video"
        case .range: return "Time range"
        }
    }
}

struct ChatMediaOptions: View {
    @ObservedObject var chat: ChatViewModel
    @State private var isPresented = false

    var body: some View {
        let video = chat.videoReview
        let audio = chat.audioReview
        let canReviewVideo = video?.canChooseExecution == true || video?.canChooseReview == true
        let videoTitle = video?.canChooseReview == true ? "Video review" : "Video processing"
        let title = canReviewVideo ? (audio == nil ? videoTitle : "Media review") : "Audio review"

        if canReviewVideo || audio != nil {
            Button {
                isPresented = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: canReviewVideo ? "film.stack" : "waveform")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Text(title).fontWeight(.medium)
                            Spacer(minLength: 0)
                            Text(summary(video, audio)).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).fontWeight(.medium)
                            Text(summary(video, audio)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                .font(.subheadline)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(summary(video, audio))
            .accessibilityIdentifier("chat.media.review")
            .disabled(chat.isStartingRun || chat.isChangingChatModel)
            .sheet(isPresented: $isPresented) { MediaReviewSheet(chat: chat, title: title) }
        }
        if video?.execution == .server {
            Label("The provider gets a temporary copy of every video sent with this turn, including earlier clips.",
                  systemImage: "icloud.and.arrow.up")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let segment = chat.attachmentLimits.catalog?.audioSegmentSeconds, chat.supportsAudio,
           chat.mediaAttachments.contains(where: { $0.kind == .audio && ($0.durationSeconds ?? 0) > Double(segment) }),
           audio?.draft.mode != .range {
            Label("GAIA splits long audio into segments. Reviewing all segments can cost more.", systemImage: "waveform")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func summary(_ video: ChatVideoReview?, _ audio: ChatAudioReview?) -> String {
        var parts: [String] = []
        if let video {
            if video.canChooseReview && (audio == nil || video.review != .auto) {
                parts.append(video.review == .range ? rangeSummary(video.draft, prefix: "Video") : video.review.title)
            }
            parts.append(video.execution.title)
        }
        if let audio {
            parts.append(audio.draft.mode == .range ? rangeSummary(audio.draft, prefix: "Audio") : "Full audio")
        }
        return parts.joined(separator: " · ")
    }

    private func rangeSummary(_ draft: MediaReviewDraft, prefix: String) -> String {
        guard let start = draft.startSeconds, let end = draft.endSeconds, draft.rangeIssue == nil else {
            return prefix + " range"
        }
        return "\(prefix) \(start.formatted())–\(end.formatted()) s"
    }
}

private struct MediaReviewSheet: View {
    @ObservedObject var chat: ChatViewModel
    let title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let audio = chat.audioReview { audioSection(audio) }
                if let video = chat.videoReview {
                    if video.canChooseReview { reviewSection(video) }
                    ChatVideoProcessingSection(chat: chat, video: video)
                }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // Settings apply immediately. An invalid range blocks sending, never dismissal.
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func audioSection(_ audio: ChatAudioReview) -> some View {
        Section {
            Picker("Review", selection: $chat.audioReviewDraft.mode) {
                Text("Full audio").tag(VideoReviewMode.auto)
                Text("Time range").tag(VideoReviewMode.range)
            }
            if audio.draft.mode == .range {
                secondsField("Start (seconds)", value: $chat.audioReviewDraft.start)
                secondsField("End (seconds)", value: $chat.audioReviewDraft.end)
                if let duration = audio.duration {
                    LabeledContent("Length (seconds)", value: duration.formatted(.number.precision(.fractionLength(0...2))))
                }
                if let issue = audio.issue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                }
            }
        } header: {
            Text("New audio")
        } footer: {
            let interval = Duration.seconds(audio.segmentSeconds).formatted(.units(allowed: [.hours, .minutes, .seconds]))
            Text("GAIA splits audio longer than \(interval) into segments. Reviewing more segments can cost more. Choosing a range still uploads the entire file to GAIA.")
        }
    }

    private func reviewSection(_ video: ChatVideoReview) -> some View {
        Section {
            Picker("Review", selection: Binding(
                get: { video.review },
                set: { chat.videoReviewDraft.mode = $0 }
            )) {
                if !video.capabilities.reviewModes.contains(.auto) {
                    Text("Model default").tag(VideoReviewMode.auto)
                }
                ForEach(video.capabilities.reviewModes, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            if video.review == .range {
                secondsField("Start (seconds)", value: $chat.videoReviewDraft.start)
                secondsField("End (seconds)", value: $chat.videoReviewDraft.end)
                if let issue = video.draft.rangeIssue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("New video")
        } footer: {
            switch video.review {
            case .auto: Text("The model chooses which parts of the video to inspect.")
            case .full: Text("Sampling the full timeline can use more tokens and may miss brief events between samples.")
            case .range: Text("Focus on this interval. The complete video still uploads, even for a short range.")
            }
        }
    }

    private func secondsField(_ title: String, value: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField("0.0", text: value)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }
}

struct ChatVideoProcessingSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var chat: ChatViewModel
    let video: ChatVideoReview

    var body: some View {
        Section {
            if video.canChooseExecution {
                let picker = Picker("Process with", selection: Binding(
                    get: { video.execution },
                    set: { chat.chooseVideoExecution($0) }
                )) {
                    ForEach(video.capabilities.allowedExecutionModes, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .accessibilityIdentifier("chat.video.processing")
                if typeSize.isAccessibilitySize {
                    picker.pickerStyle(.menu)
                } else {
                    picker.pickerStyle(.segmented)
                }
            }
            if video.execution == .server {
                Text("The provider receives a temporary copy of each included video, including videos from earlier messages.")
                if let maxBytes = video.capabilities.maxHostedVideoBytes {
                    let size = Int64(maxBytes).formatted(.byteCount(style: .decimal))
                    LabeledContent("Maximum per video", value: size)
                    if video.largestNewVideoBytes > maxBytes, let issue = video.issue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                if let seconds = video.capabilities.hostedFileExpirySeconds {
                    let interval = Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes, .seconds]))
                    Text("Provider copies expire after \(interval).")
                }
            } else {
                Text("GAIA sends selected frames and audio to the model. The original video stays in GAIA.")
            }
        } header: {
            Text("Video processing")
        } footer: {
            if video.canChooseExecution {
                Text("Default for this model is \(video.capabilities.defaultExecutionMode.title). Your choice is remembered for this model until you sign out.")
            }
        }
    }
}
