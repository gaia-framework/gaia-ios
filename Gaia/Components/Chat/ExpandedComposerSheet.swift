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

    @State private var choosingVideo = false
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
                VideoDraftRow(chat: chat)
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

                TextEditor(text: $text)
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
                        onVideo: allowsPainting && chat.supportsVideo ? { choosingVideo = true } : nil,
                        onDraftText: onDraftText,
                        computerName: computerName,
                        onChooseComputer: onChooseComputer
                    ) {
                        expandedComposerAttachmentVisual
                    }
                    .videoImporter(isPresented: $choosingVideo, chat: chat)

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
    func videoImporter(isPresented: Binding<Bool>, chat: ChatViewModel) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.mpeg4Movie]) { result in
            switch result {
            case .success(let url): Task { await chat.importVideo(url) }
            case .failure(let error): chat.errorMessage = error.localizedDescription
            }
        }
    }
}

struct VideoDraftRow: View {
    @ObservedObject var chat: ChatViewModel
    var body: some View {
        ForEach(chat.videos) { clip in
            HStack {
                Label(clip.name, systemImage: "film").lineLimit(1)
                Button("Remove") { chat.videos.removeAll { $0.id == clip.id } }
                    .accessibilityLabel("Remove " + clip.name)
            }
        }
        if let issue = chat.videoIssue { Label(issue, systemImage: "exclamationmark.circle").font(.caption) }
    }
}

struct ComposerAttachmentMenuButton<Visual: View>: View {
    let onPhotoLibrary: () -> Void
    let onCamera: () -> Void
    var onVideo: (() -> Void)? = nil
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
                if let onDraftText {
                    Button("Draft text message", systemImage: "message", action: onDraftText)
                }
                if let onVideo { Button("Attach MP4", systemImage: "film", action: onVideo) }
                Button("Take Photo", systemImage: "camera") {
                    onCamera()
                }
                Button("Add Photos", systemImage: "photo") {
                    onPhotoLibrary()
                }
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
