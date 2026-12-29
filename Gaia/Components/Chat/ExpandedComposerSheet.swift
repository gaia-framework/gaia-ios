import AVKit
import GaiaSDK
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ExpandedComposerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var text: String
    @Binding var selectedImages: [UIImage]
    @Binding var isShowingPhotoPicker: Bool
    @Binding var isShowingCamera: Bool

    @State private var choosingMedia = false
    @State private var mediaKind: ChatMediaAttachment.Kind = .audio
    @State private var recordingAudio = false
    @State private var choosingModel = false
    let activeRunId: String?
    let isStartingRun: Bool
    let canSendMessage: Bool
    let needsLatestForReply: Bool
    let onSend: () -> Void
    let onCancelRun: () -> Void
    var interactiveRequest: Binding<Bool>? = nil
    var onDraftText: (() -> Void)? = nil
    var computerName: String? = nil
    var computerIssue: ComputerSelectionIssue? = nil
    var onChooseComputer: (() -> Void)? = nil
    @ObservedObject var chat: ChatViewModel
    let allowsPainting: Bool
    var imageService: MediaLibraryService? = nil
    var imageGuidance: String = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if needsLatestForReply {
                    Text("To send this draft, close the editor and jump to the latest messages.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let computerName, let computerIssue, let onChooseComputer {
                    ComputerSelectionWarning(name: computerName, issue: computerIssue, choose: onChooseComputer)
                }
                if chat.isImportingMedia || chat.attachmentCount > 0 ||
                    (allowsPainting && (chat.fastMode || chat.videoReview != nil)) {
                    ComposerAttachmentTray {
                        MediaDraftRow(chat: chat, isVoiceInput: !allowsPainting) { choosingModel = true }
                        if !chat.savedImageReferences.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(alignment: .top, spacing: 12) {
                                    ForEach(chat.savedImageReferences) { reference in
                                        VStack {
                                            SavedImageView(reference: chat.composerPreview(reference), service: imageService,
                                                           showActions: false, maximumHeight: 72, showsSentSelection: true)
                                                .frame(width: 72)
                                            Button("Remove") { chat.removeSavedImage(reference) }.frame(minHeight: 44)
                                                .accessibilityLabel("Remove selected image")
                                        }
                                    }
                                }
                            }
                            Text(imageGuidance).font(.caption).foregroundStyle(.secondary)
                            if allowsPainting, let imageService {
                                PaintedSelectionControls(chat: chat, service: imageService)
                            } else if chat.paintedDraft != nil {
                                VoicePaintedSelectionNotice(chat: chat)
                            }
                        }
                        if !selectedImages.isEmpty {
                            ImageRow(images: $selectedImages)
                        }
                    }
                }
                TextEditor(text: $text)
                    .frame(minHeight: 56)
                    .accessibilityLabel("Message")
                    .accessibilityIdentifier("chat.expanded.message")
                    .scrollDismissesKeyboard(.interactively)
                    .scrollContentBackground(.hidden)
                    .padding(.top, 12)
                    .padding(.horizontal, 6)
                    .gaiaComposerGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                HStack(spacing: 12) {
                    ComposerAttachmentMenuButton(
                        onPhotoLibrary: {
                            isShowingPhotoPicker = true
                        },
                        onCamera: {
                            isShowingCamera = true
                        },
                        onChooseModel: allowsPainting && chat.canChangeChatModel ? { choosingModel = true } : nil,
                        onVideo: allowsPainting && chat.supportsVideo ? { mediaKind = .video; choosingMedia = true } : nil,
                        onAudio: allowsPainting && chat.supportsAudio ? { mediaKind = .audio; choosingMedia = true } : nil,
                        onRecord: allowsPainting && chat.supportsAudio ? { recordingAudio = true } : nil,
                        chat: chat,
                        onDraftText: onDraftText,
                        computerName: computerName,
                        onChooseComputer: onChooseComputer
                    ) {
                        expandedComposerAttachmentVisual
                    }
                    .mediaImporter(isPresented: $choosingMedia, kind: mediaKind, chat: chat)
                    .sheet(isPresented: $recordingAudio) { ChatRecordingSheet(chat: chat) }

                    if let interactiveRequest {
                        InteractiveReplyToggle(isOn: interactiveRequest, chat: chat)
                    }
                    Spacer(minLength: 0)

                    let primaryActionLabel: LocalizedStringKey = if activeRunId != nil {
                        "Stop response"
                    } else if isStartingRun { "Sending message" } else { "Send message" }
                    Button(action: handlePrimaryAction) {
                        ZStack {
                            Circle()
                                .fill(primaryButtonBackground)

                            if isStartingRun && activeRunId == nil {
                                ProgressView()
                                    .progressViewStyle(.circular)
                                    .tint(.white)
                                    .scaleEffect(0.8)
                            } else {
                                Image(systemName: activeRunId != nil ? "stop.fill" : "arrow.up")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(primaryButtonForeground)
                            }
                        }
                        .frame(width: 40, height: 40)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(primaryActionLabel)
                    .accessibilityIdentifier(activeRunId == nil ? "chat.composer.send" : "chat.composer.stop")
                    .disabled((activeRunId == nil && !canSendMessage) || isStartingRun)
                }
            }
            .padding(16)
            .gaiaReadableContent()
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("Compose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    if allowsPainting && chat.canChangeChatModel {
                        let name = chat.imageChatModels.first { $0.id == chat.selectedModel }?.model.name ?? chat.selectedModel
                        Button {
                            choosingModel = true
                        } label: {
                            Label("Choose model, \(name)", systemImage: "cpu").labelStyle(.iconOnly)
                        }
                        .accessibilityLabel("Choose model, \(name)")
                        .accessibilityIdentifier("chat.expanded.model")
                    }
                }
            }
        }
        .sheet(isPresented: $choosingModel) { ChatModelPicker(chat: chat) }
        .alert("Chat Error", isPresented: Binding(
            get: { chat.errorMessage != nil && !recordingAudio && !choosingModel },
            set: { if !$0 { chat.errorMessage = nil } }
        )) {
            Button(dismissing: "OK", role: .cancel)
        } message: {
            Text(chat.errorMessage ?? "")
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func handlePrimaryAction() {
        if activeRunId != nil {
            onCancelRun()
            return
        }

        guard canSendMessage else {
            return
        }

        onSend()
        dismiss()
    }

    private var primaryButtonForeground: Color {
        if activeRunId != nil || isStartingRun {
            return .white
        }

        return canSendMessage ? Color(uiColor: .systemBackground) : Color.gaiaMutedText
    }

    private var primaryButtonBackground: Color {
        if activeRunId != nil {
            return .red
        }

        if isStartingRun {
            return .red
        }

        return canSendMessage ? Color.primary : Color(uiColor: .tertiarySystemFill)
    }

    private var expandedComposerAttachmentVisual: some View {
        Image(systemName: "plus")
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 44, height: 44)
            .gaiaComposerGlass(in: Circle())
    }
}

extension View {
    func mediaImporter(isPresented: Binding<Bool>, kind: ChatMediaAttachment.Kind, chat: ChatViewModel) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: kind.fileTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await chat.importMedia(urls, kind: kind) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    chat.errorMessage = error.localizedDescription
                }
            }
        }
    }
}

/// Keep review, progress, and draft controls reachable without pushing the editor offscreen.
struct ComposerAttachmentTray<Content: View>: View {
    @Environment(\.verticalSizeClass) private var sizeClass
    @State private var contentHeight: CGFloat = 180
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
                    contentHeight = $0
                }
        }
        .frame(maxHeight: min(contentHeight, sizeClass == .compact ? 112 : 220))
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollIndicatorsFlash(trigger: contentHeight)
    }
}

struct MediaDraftRow: View {
    @ObservedObject var chat: ChatViewModel
    let isVoiceInput: Bool
    let chooseModel: () -> Void

    @State private var preview: ChatMediaAttachment?
    @Environment(\.dynamicTypeSize) private var typeSize

    private func fileStatus(_ clip: ChatMediaAttachment) -> String {
        let time = clip.durationSeconds.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) + " · " }
        let size = (time ?? "") + Int64(clip.byteCount).formatted(.byteCount(style: .file))
        if clip.uploadedMediaID != nil { return size + " · Uploaded" }
        if chat.pausedUploadID == clip.id { return "Paused · Send again to resume" }
        if chat.attachmentLimits.needsUpload(clip) {
            return size + " · Uploads on send"
        }
        return size
    }

    var body: some View {
        if chat.isImportingMedia {
            ProgressView("Adding attachment…").font(.footnote)
        }
        if let upload = chat.mediaUpload {
            HStack(spacing: 12) {
                ProgressView(value: upload.fraction) {
                    Text(upload.label).font(.footnote)
                }
                .progressViewStyle(.linear)
                .accessibilityLabel(upload.label)
                .accessibilityValue(upload.fraction?.formatted(.percent.precision(.fractionLength(0))) ?? "")
                Button("Cancel", role: .cancel) { chat.cancelMediaUpload() }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .accessibilityLabel("Cancel upload and keep draft")
            }
        } else if !isVoiceInput {
            if chat.fastMode {
                Label("Fast mode is on. Higher rates may apply.", systemImage: "bolt.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ChatMediaOptions(chat: chat)
        }
        if chat.attachmentCount > 0 || (!isVoiceInput && chat.mediaIssue != nil) {
            VStack(alignment: .leading, spacing: 4) {
                if chat.attachmentCount > 0, let maximum = chat.attachmentLimits.totalLimit(includesClips: !chat.mediaAttachments.isEmpty) {
                    Text("\(chat.attachmentCount) of \(maximum) \(maximum == 1 ? "attachment" : "attachments")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let issue = isVoiceInput ? chat.voiceAttachmentIssue : chat.mediaIssue {
                    Label {
                        Text(issue).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.footnote)
                    .accessibilityIdentifier("chat.media.warning")
                    if !isVoiceInput && chat.canChangeChatModel && chat.paintedDraft == nil &&
                        (chat.videoReview?.issue == nil || chat.videoReview?.canChooseExecution == false) &&
                        chat.videoReview?.rangeIssue == nil && chat.audioReview?.issue == nil {
                        Button("Choose model", action: chooseModel)
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                }
                if !chat.mediaAttachments.isEmpty {
                    Group {
                        if typeSize.isAccessibilitySize {
                            VStack(spacing: 8) {
                                ForEach(chat.mediaAttachments) { clip in attachment(clip) }
                            }
                        } else {
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(chat.mediaAttachments) { clip in attachment(clip) }
                                }
                            }
                            .defaultScrollAnchor(.trailing, for: .sizeChanges)
                        }
                    }
                    .sheet(item: $preview) { clip in
                        if clip.kind == .video {
                            MediaPlaybackSheet(title: clip.name) { try await clip.preparePreview() }
                        } else {
                            DraftAudioPlayer(clip: clip)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func attachment(_ clip: ChatMediaAttachment) -> some View {
        HStack(spacing: 0) {
            Button {
                guard !VoiceSessionManager.hasActiveCall else { return }
                chat.stopReadAloud()
                VoiceRecordingPlayer.stopCurrent()
                preview = clip
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.name).font(.subheadline.weight(.medium))
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1).truncationMode(.middle)
                        Text(fileStatus(clip)).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 200, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 8)
                .padding(.leading, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isVoiceInput || chat.isStartingRun || VoiceSessionManager.hasActiveCall)
            .accessibilityLabel("Play \(clip.kind.rawValue), \(clip.name)")
            .accessibilityValue(fileStatus(clip))
            Button {
                chat.mediaAttachments.removeAll { $0.id == clip.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(chat.isStartingRun)
            .accessibilityLabel("Remove " + clip.name)
        }
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct DraftAudioPlayer: View {
    let clip: ChatMediaAttachment
    @StateObject private var playback = MediaPlaybackModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var seekTime: Double?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Label(clip.name, systemImage: "waveform").font(.headline)
                    if playback.errorMessage != nil {
                        Text("This audio can’t be played on this device.").foregroundStyle(.secondary)
                        Button("Retry") { attempt += 1 }.buttonStyle(.bordered)
                    } else if playback.isLoading {
                        ProgressView("Preparing audio…")
                    } else {
                        TimelineView(.periodic(from: .now, by: 0.25)) { _ in controls }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Audio preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: attempt) {
                playback.setActive(scenePhase == .active)
                await playback.load { try await clip.preparePreview() }
            }
            .onChange(of: scenePhase) { _, phase in playback.setActive(phase == .active) }
            .onDisappear { playback.close() }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private var controls: some View {
        let player = playback.player
        let duration = player.currentItem?.duration.seconds ?? 0
        let elapsed = player.currentTime().seconds
        let paused = player.timeControlStatus == .paused
        if duration.isFinite, duration > 0, elapsed.isFinite {
            let time = seekTime ?? max(0, min(elapsed, duration))
            Slider(value: Binding(get: { time }, set: { target in
                seekTime = target
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
            }), in: 0...duration, onEditingChanged: { if !$0 { seekTime = nil } })
            .accessibilityLabel("Playback position")
            .accessibilityValue(Duration.seconds(time).formatted(.units(allowed: [.minutes, .seconds])))
            HStack {
                Text(Duration.seconds(time).formatted(.time(pattern: .minuteSecond)))
                Spacer()
                Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
            }
            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
        Button {
            if paused {
                if elapsed >= duration { player.seek(to: .zero) }
                player.play()
            } else {
                player.pause()
            }
        } label: {
            Image(systemName: paused ? "play.circle.fill" : "pause.circle.fill").font(.system(size: 52))
        }
        .accessibilityLabel(paused ? "Play audio" : "Pause audio")
    }
}

struct ChatModelPicker: View {
    @ObservedObject var chat: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var matches: [IdentifiableModel] {
        chat.imageChatModels.filter { item in
            search.isEmpty || item.id.localizedCaseInsensitiveContains(search)
                || item.model.name.localizedCaseInsensitiveContains(search)
                || item.model.provider.localizedCaseInsensitiveContains(search)
        }
    }

    private func capabilities(_ item: IdentifiableModel) -> String {
        let modalities = item.model.inputModalities ?? []
        var labels: [String] = []
        if modalities.contains("audio") { labels.append("Audio") }
        if modalities.contains("video") { labels.append("Video") }
        if item.model.supportsFastMode == true { labels.append("Fast mode") }
        return labels.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            List {
                if let error = chat.chatModelChangeError {
                    Text(error).foregroundStyle(.secondary)
                }
                if chat.imageChatModels.isEmpty {
                    Button("Reload models") { Task { await chat.loadImageCapabilities() } }
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ForEach(matches) { item in
                        Button {
                            Task {
                                if await chat.chooseChatModel(item.id) { dismiss() }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.model.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                                    if item.model.name != item.id {
                                        Text(item.id).font(.caption).foregroundStyle(.secondary)
                                    }
                                    let features = capabilities(item)
                                    if !features.isEmpty {
                                        Text(features).font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                                    }
                                }
                                Spacer(minLength: 8)
                                if chat.selectedModel == item.id {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                            .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("chat.model.\(item.id)")
                        .accessibilityAddTraits(chat.selectedModel == item.id ? .isSelected : [])
                        .disabled(!chat.canChangeChatModel)
                    }
                }
            }
            .gaiaReadableListContent()
            .searchable(text: $search, prompt: "Search models")
            .navigationTitle("Choose model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

struct ComposerAttachmentMenuButton<Visual: View>: View {
    let onPhotoLibrary: () -> Void
    let onCamera: () -> Void
    var onExpand: (() -> Void)? = nil
    var onChooseAssistant: (() -> Void)? = nil
    var onChooseModel: (() -> Void)? = nil
    var onVideo: (() -> Void)? = nil
    var onAudio: (() -> Void)? = nil
    var onRecord: (() -> Void)? = nil
    @ObservedObject var chat: ChatViewModel
    var onDraftText: (() -> Void)? = nil
    var computerName: String? = nil
    var onChooseComputer: (() -> Void)? = nil
    @ViewBuilder let visual: () -> Visual

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingActions = false
    @State private var afterDismiss: (() -> Void)?

    private var usesActionSheet: Bool {
        // iPad can position even a standard-sized menu underneath the software keyboard.
        typeSize.isAccessibilitySize || (UIDevice.current.userInterfaceIdiom == .pad && !ProcessInfo.processInfo.isiOSAppOnMac)
    }

    var body: some View {
        Group {
            if usesActionSheet {
                Button { showingActions = true } label: { visual() }
            } else {
                Menu { actions } label: { visual() }
                    .menuOrder(.fixed)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(onDraftText == nil && onChooseComputer == nil ? "Add attachment" : "Chat actions and attachments")
        .accessibilityIdentifier("chat.composer.actions")
        .contentShape(Circle())
        .frame(width: 44, height: 44)
        .coversInlineVoiceCall(showingActions)
        .sheet(isPresented: $showingActions, onDismiss: performSelection) {
            NavigationStack {
                List { actions }
                    .navigationTitle("Chat actions")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showingActions = false }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    // Wait for the actions sheet to close before presenting a picker, recorder or editor.
    private func select(_ action: @escaping () -> Void) {
        guard afterDismiss == nil else { return }
        if showingActions {
            afterDismiss = action
            showingActions = false
        } else {
            action()
        }
    }

    private func performSelection() {
        let action = afterDismiss
        afterDismiss = nil
        action?()
    }

    @ViewBuilder
    private var actions: some View {
        Section {
            if let onAudio {
                attachment("Attach audio file", icon: "waveform", limit: chat.attachmentLimits.uploadLimit(for: .audio), action: onAudio)
                    .disabled(!chat.canAttach(.audio))
            }
            if let onRecord {
                Button("Record audio", systemImage: "mic") { select(onRecord) }
                    .disabled(!chat.canAttach(.audio))
            }
            if let onVideo {
                attachment("Attach MP4", icon: "film", limit: chat.attachmentLimits.catalog?.maxVideoUploadBytes, action: onVideo)
                    .disabled(!chat.canAttach(.video))
            }
            Button("Take Photo", systemImage: "camera") { select(onCamera) }
                .disabled(!chat.canAttach())
            Button("Add Photos", systemImage: "photo") { select(onPhotoLibrary) }
                .disabled(!chat.canAttach())
        }
        Section {
            if let onChooseAssistant {
                Button("Choose Assistant", systemImage: "person.crop.circle.badge.plus") { select(onChooseAssistant) }
            }
            if let onChooseComputer {
                Button(computerName.map { "Computer · " + $0 } ?? "Choose a Computer", systemImage: "desktopcomputer") { select(onChooseComputer) }
            }
            if let onChooseModel { Button("Choose model", systemImage: "cpu") { select(onChooseModel) } }
            if let onDraftText { Button("Draft text message", systemImage: "message") { select(onDraftText) } }
            if let onExpand { Button("Expand composer", systemImage: "arrow.down.left.and.arrow.up.right") { select(onExpand) } }
        }
    }

    private func attachment(_ title: LocalizedStringKey, icon: String, limit: Int?, action: @escaping () -> Void) -> some View {
        Button { select(action) } label: {
            let subtitle = limit.map { "Up to " + Int64($0).formatted(.byteCount(style: .binary)) + " per file" }
            if usesActionSheet {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                        if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(Color.secondary) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: icon)
                }
            } else {
                Label(title, systemImage: icon)
                if let subtitle { Text(subtitle) }
            }
        }
    }
}

extension View {
    @ViewBuilder
    func gaiaComposerGlass<S: Shape>(in shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }
}
