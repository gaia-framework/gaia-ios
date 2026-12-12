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
    let onSend: () -> Void
    let onCancelRun: () -> Void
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

                    Spacer()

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
                    .accessibilityLabel(activeRunId != nil ? "Stop response" : isStartingRun ? "Sending message" : "Send message")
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
                    Button(action: {
                        dismiss()
                    }) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Collapse composer")
                }
            }
        }
        .sheet(isPresented: $choosingModel) { ChatModelPicker(chat: chat) }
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
    }
}

struct MediaDraftRow: View {
    @ObservedObject var chat: ChatViewModel
    let isVoiceInput: Bool
    let chooseModel: () -> Void

    private func fileStatus(_ clip: ChatMediaAttachment) -> String {
        let size = Int64(clip.byteCount).formatted(.byteCount(style: .file))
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

                if !chat.mediaAttachments.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(chat.mediaAttachments) { clip in
                                HStack(spacing: 8) {
                                    Image(systemName: clip.kind.icon).foregroundStyle(.secondary).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(clip.name).font(.subheadline.weight(.medium))
                                            .lineLimit(1).truncationMode(.middle)
                                        Text(fileStatus(clip)).font(.caption).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: 200, alignment: .leading)
                                    .accessibilityElement(children: .combine)
                                    .accessibilityLabel("\(clip.kind == .audio ? "Audio" : "Video"), \(clip.name)")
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
                                .padding(.leading, 12)
                                .background(Color(uiColor: .secondarySystemBackground),
                                            in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    .defaultScrollAnchor(.trailing, for: .sizeChanges)
                }

                if let issue = isVoiceInput ? chat.voiceAttachmentIssue : chat.mediaIssue {
                    Label {
                        Text(issue).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.footnote)
                    if !isVoiceInput && chat.canChangeChatModel && chat.paintedDraft == nil &&
                        (chat.videoReview?.issue == nil || chat.videoReview?.canChooseExecution == false) &&
                        chat.videoReview?.draft.rangeIssue == nil && chat.audioReview?.issue == nil {
                        Button("Choose model", action: chooseModel)
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
                                    Text(item.model.name).foregroundStyle(.primary)
                                    if item.model.name != item.id {
                                        Text(item.id).font(.caption).foregroundStyle(.secondary)
                                    }
                                    let features = capabilities(item)
                                    if !features.isEmpty {
                                        Text(features).font(.caption.weight(.medium))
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
    var onChooseModel: (() -> Void)? = nil
    var onVideo: (() -> Void)? = nil
    var onAudio: (() -> Void)? = nil
    var onRecord: (() -> Void)? = nil
    @ObservedObject var chat: ChatViewModel
    var onDraftText: (() -> Void)? = nil
    var computerName: String? = nil
    var onChooseComputer: (() -> Void)? = nil
    @ViewBuilder let visual: () -> Visual

    var body: some View {
        ZStack {
            Menu {
                if let onChooseComputer {
                    Button(computerName.map { "Computer · " + $0 } ?? "Choose a Computer", systemImage: "desktopcomputer", action: onChooseComputer)
                }
                if let onChooseModel { Button("Choose model", systemImage: "cpu", action: onChooseModel) }
                if let onDraftText {
                    Button("Draft text message", systemImage: "message", action: onDraftText)
                }
                if let onAudio {
                    Button(action: onAudio) {
                        Label("Attach audio file", systemImage: "waveform")
                        if let maximum = chat.attachmentLimits.uploadLimit(for: .audio) {
                            let size = Int64(maximum).formatted(.byteCount(style: .binary))
                            Text("Up to \(size) per file")
                        }
                    }
                    .disabled(!chat.canAttach(.audio))
                }
                if let onRecord {
                    Button("Record audio", systemImage: "mic", action: onRecord)
                        .disabled(!chat.canAttach(.audio))
                }
                if let onVideo {
                    Button(action: onVideo) {
                        Label("Attach MP4", systemImage: "film")
                        if let maximum = chat.attachmentLimits.catalog?.maxVideoUploadBytes {
                            let size = Int64(maximum).formatted(.byteCount(style: .binary))
                            Text("Up to \(size) per video")
                        }
                    }
                    .disabled(!chat.canAttach(.video))
                }
                Button("Take Photo", systemImage: "camera", action: onCamera)
                    .disabled(!chat.canAttach())
                Button("Add Photos", systemImage: "photo", action: onPhotoLibrary)
                    .disabled(!chat.canAttach())
            } label: {
                visual()
                    .opacity(0.001)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(onDraftText == nil && onChooseComputer == nil ? "Add attachment" : "Chat actions and attachments")
            .accessibilityIdentifier("chat.composer.actions")
            .menuOrder(.fixed)
            .contentShape(Circle())

            visual()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: 44, height: 44)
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
