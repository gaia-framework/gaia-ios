import GaiaSDK
import SwiftUI
import MarkdownUI
import ImageIO
import AVKit

/// A separate ephemeral session prevents GAIA credentials, cookies and disk cache reuse.
enum SourceIconLoader {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task _: URLSessionTask,
                        willPerformHTTPRedirection _: HTTPURLResponse, newRequest _: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func load(_ url: URL, configuration: URLSessionConfiguration = .ephemeral) async -> UIImage? {
        guard let url = SourceIconPolicy.safeURL(url.absoluteString) else { return nil }

        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--web-sources-acceptance") {
            configuration.protocolClasses = [SourceIconFixtureProtocol.self]
        }
        #endif

        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = [:]
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        do {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            request.setValue("image/png,image/jpeg,image/gif,image/webp,image/x-icon", forHTTPHeaderField: "Accept")
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            guard SourceIconPolicy.accepts(response) else { return nil }

            var data = Data()

            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < SourceIconPolicy.maximumBytes else { return nil }

                data.append(byte)
            }

            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= 1024, height <= 1024 else { return nil }

            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                          kCGImageSourceThumbnailMaxPixelSize: 40,
                                          kCGImageSourceCreateThumbnailWithTransform: true]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }

            return UIImage(cgImage: image)
        } catch {
            return nil
        }
    }
}

private struct MessageSourceIcon: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .padding(2)
                    .frame(width: 20, height: 20)
                    .background(Color(white: 118.0 / 255.0), in: RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "globe")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
        .task(id: url) {
            image = nil
            guard let url else { return }

            let loaded = await SourceIconLoader.load(url)
            guard !Task.isCancelled else { return }

            image = loaded
        }
    }
}

private struct MessageSourcesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let sources: [MessageWebSource]

    var body: some View {
        NavigationStack {
            List {
                sourceSection(cited: true, title: "Cited in answer")
                sourceSection(cited: false, title: sources.contains(where: \.citedInAnswer) ? "Other retrieved pages" : "Retrieved pages")
            }
            .overlay {
                if sources.isEmpty {
                    ContentUnavailableView("No sources available", systemImage: "link",
                                           description: Text("This message has no saved web pages."))
                }
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .tint(.primary)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityAction(.escape) { dismiss() }
    }

    @ViewBuilder
    private func sourceSection(cited: Bool, title: String) -> some View {
        let entries = sources.filter { $0.citedInAnswer == cited }

        if !entries.isEmpty {
            Section(title) {
                ForEach(entries, id: \.url) { source in
                    if let url = source.safeURL {
                        MessageSourceLink(source: source, url: url)
                    }
                }
            }
        }
    }
}

private struct MessageSourceLink: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let source: MessageWebSource
    let url: URL

    var body: some View {
        let host = url.host ?? ""
        let kind = source.observedKind == .searchResult ? "Search result" : "Opened"
        let title = source.displayTitle
        // A grouped page without a headline already uses the domain as its title.
        let path = url.path(percentEncoded: true)
        let location = if source.title == nil {
            if path == "/" { "" } else { path }
        } else {
            host
        }
        let metadata = location.isEmpty ? kind : "\(location) · \(kind)"
        Link(destination: url) {
            HStack(alignment: .top, spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    MessageSourceIcon(url: source.safeFaviconURL)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: metadata)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !dynamicTypeSize.isAccessibilitySize {
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 3)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .contextMenu {
            Button("Copy link", systemImage: "link") {
                UIPasteboard.general.url = url
            }
        }
        .accessibilityLabel(Text(verbatim: [title, location, kind].filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityHint("Opens this page in your browser.")
        .accessibilityIdentifier("saved-source-link")
    }
}

/// The transcript lays out text first. Offscreen legacy attachments do not start downloads.
private struct LegacyMessageImage: View {
    let url: URL
    let size: CGFloat
    @State private var image: UIImage?
    @State private var visible = false
    @State private var failed = false
    @State private var expanded = false

    var body: some View {
        Group {
            if let image {
                Button { expanded = true } label: {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: size, height: size).clipShape(.rect(cornerRadius: 10))
                }
                .accessibilityLabel("View image")
                .fullScreenCover(isPresented: $expanded) {
                    FullScreenImageView(isPresented: $expanded, images: [image], initialIndex: 0)
                }
            } else if failed {
                Label("Image unavailable", systemImage: "photo")
            } else {
                ProgressView()
            }
        }
        .frame(width: size, height: size)
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: visible) {
            guard visible, image == nil else { return }
            do {
                let original = try await OriginalNativeImage.download(url: url, mimeType: nil, fileName: nil)
                try Task.checkCancellation()
                image = UIImage(cgImage: try original.preview())
            } catch { if !Task.isCancelled { failed = true } }
        }
        .coversInlineVoiceCall(expanded)
    }
}

struct ChatRow: View {
    @Environment(\.companionShowsProgress) private var companionShowsProgress
    @Environment(\.libraryRouter) private var libraryRouter
    @EnvironmentObject private var settingsManager: SettingsManager
    @Environment(\.openURL) private var openURL

    let message: ChatMessage
    let voiceName: String
    let platform: String
    let readAloudAction: (String, String, String) -> Void
    let approvalDecisionInFlight: RunApprovalDecisionInFlight?
    let approveAction: (() -> Void)?
    let rejectAction: (() -> Void)?
    let realtimeToolApprovalDecisionAction: ((String, RunApprovalDecisionInFlight, @escaping (Error?) -> Void) -> Void)?
    var imageService: MediaLibraryService? = nil
    var onUseForEdit: ((SavedImageReference) -> Void)? = nil
    var audioPlaybackAllowed = true
    var readAloudIsPlaying = false
    var readAloudIsPreparing = false
    var stopReadAloud: (() -> Void)? = nil
    var chooseReadAloudVoice: (() -> Void)? = nil
    var onVoiceHistory: ((String) -> Void)? = nil
    var inspectRun: (() -> Void)? = nil
    var runExperience: RunExperience? = nil
    var voiceService: VoiceService? = nil
    var collapseVoiceTaskResult = true
    var parentActivity: AnyView? = nil
    var highlightInstruction = false
    var answers: MessageAnswers? = nil
    var answerContext: AnswerContext? = nil
    
    let gridSpacing: CGFloat = 2
    let imagePadding: CGFloat = 1 // Padding between images
    let imageSize: CGFloat = 125
    
    @State private var isShowingFullScreen = false
    @State private var selectedImageIndex = 0
    @State private var expandedReasoningKeys: Set<String> = []
    @State private var isShowingSources = false
    @State private var isTaskResultExpanded = false

    private struct RenderableContentEntry: Identifiable {
        let id: String
        let item: MessageContentItem
        let index: Int
        let answerOverflow: Bool
    }

    private var userBubbleColor: Color {
        Color(uiColor: .secondarySystemBackground)
    }

    private var hasVisibleAssistantText: Bool {
        renderableContentItems.contains { $0.type == "text" && !($0.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }

    private var transientReasoningText: String? {
        guard settingsManager.showReasoningText else {
            return nil
        }

        let trimmed = message.streamingReasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var renderableContentItems: [MessageContentItem] {
        ChatContentVisibility.items(in: message, intermediate: settingsManager.showIntermediateMessages,
                                    reasoning: settingsManager.showReasoningText, tools: settingsManager.showToolInvocations,
                                    audio: imageService != nil)
    }

    private var renderableContentEntries: [RenderableContentEntry] {
        let overflow = (answers ?? MessageAnswers(message)).firstOverflow
        var ordinal = 0
        return renderableContentItems.enumerated().compactMap { index, item in
            if item.isCompletedAnswer { ordinal += 1 }
            if let overflow, item.isCompletedAnswer && ordinal > overflow { return nil }
            return RenderableContentEntry(
                id: stableContentKey(for: item, fallbackIndex: index),
                item: item,
                index: index,
                answerOverflow: item.isCompletedAnswer && ordinal == overflow
            )
        }
    }

    private var downloadReferences: [GoogleDownloadLink.Reference] {
        let text = renderableContentItems.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
        return GoogleDownloadLink.unlinkedReferences(in: text)
    }

    private var hasVisibleMessageContent: Bool {
        !renderableContentItems.isEmpty || transientReasoningText != nil || hasSources
    }

    private var hasSources: Bool {
        !message.isUser && !(message.webSources?.viewableEntries.isEmpty ?? true)
    }

    private var showsPendingActivityFooter: Bool {
        message.isPending
            && !message.isRunCancelled
            && message.pendingApproval == nil
            && !message.isRealtime
            && hasVisibleMessageContent
            && !hasVisibleAssistantText
    }

    private var reasoningBlockCount: Int {
        renderableContentItems.filter { $0.type == "reasoning_text" }.count + (transientReasoningText == nil ? 0 : 1)
    }

    var body: some View {
        if message.isRealtime && !hasVisibleMessageContent {
            EmptyView()
        } else {
            HStack {
            if message.isUser {
                Spacer()
                VStack(alignment: .trailing) {
                    ForEach(renderableContentEntries.filter { ["audio", "video"].contains($0.item.type) }) { entry in
                        if entry.item.type == "audio" {
                            VStack(alignment: .trailing) {
                                Label(ChatMediaAttachment.displayName(for: entry.item), systemImage: "waveform")
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                                savedAudio(entry.item)
                            }
                        } else {
                            videoAttachment(entry.item)
                        }
                    }
                    ForEach(message.content.compactMap(SavedImageReference.init), id: \.mediaId) { reference in
                        SavedImageView(reference: reference, service: imageService, showActions: false, maximumHeight: 125, showsSentSelection: true, loadWhenVisible: true)
                    }
                    ForEach(message.legacyImageURLs, id: \.self) { url in
                        LegacyMessageImage(url: url, size: imageSize)
                    }
                    if !message.images.isEmpty {
                        GeometryReader { geometry in
                            let totalWidth = geometry.size.width
                            let numberOfColumns = min(2, message.images.count)
                            let totalPadding = CGFloat(numberOfColumns - 1) * gridSpacing
                            let totalImageWidth = CGFloat(numberOfColumns) * imageSize + totalPadding
                            let leadingPadding = totalWidth - totalImageWidth

                            LazyVGrid(columns: Array(repeating: .init(.flexible(), spacing: gridSpacing), count: numberOfColumns), spacing: gridSpacing) {
                                ForEach(message.images.indices, id: \.self) { index in
                                    Image(uiImage: message.images[index])
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: imageSize, height: imageSize)
                                        .clipped()
                                        .cornerRadius(10)
                                        .padding(imagePadding) // Add padding to each image
                                        .onTapGesture {
                                            selectedImageIndex = index
                                            isShowingFullScreen = true
                                        }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing) // Align grid to the right
                            .padding(.leading, leadingPadding > 0 ? leadingPadding : 0) // Add leading padding if needed
                        }
                        .frame(height: imageSize * CGFloat((message.images.count + 1) / 2)) // Adjust height based on number of images
                        .padding(.bottom, gridSpacing)
                    }
                    if !message.message.isEmpty {
                        Markdown(message.message)
                            .markdownImageProvider(CustomImageProvider())
                            .padding(10)
                            .foregroundColor(.primary)
                            .background(userBubbleColor)
                            .cornerRadius(15)
                            .overlay {
                                RoundedRectangle(cornerRadius: 15).stroke(Color.accentColor.opacity(highlightInstruction ? 0.7 : 0), lineWidth: 1)
                            }
                            .frame(maxWidth: 560, alignment: .trailing)
                            .textSelection(.enabled)
                    }
                }
            } else {
                if shouldCollapseTaskResult {
                    VStack(alignment: .leading, spacing: 12) {
                        DisclosureGroup(isExpanded: $isTaskResultExpanded) {
                            assistantContent.padding(.top, 8)
                        } label: {
                            Label("Task result", systemImage: "checklist")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(minHeight: 44, alignment: .leading)
                                .accessibilityIdentifier("chat.voice.taskResult")
                        }
                        .tint(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .frame(maxWidth: 680, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        if let parentActivity {
                            parentActivity
                        }
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                } else {
                    assistantContent
                }
                Spacer()
            }
        }
            .padding([.leading, .trailing], 10)
            .coversInlineVoiceCall(isShowingSources || isShowingFullScreen)
            .fullScreenCover(isPresented: $isShowingFullScreen) {
                FullScreenImageView(isPresented: $isShowingFullScreen, images: message.images, initialIndex: selectedImageIndex)
            }
            .sheet(isPresented: $isShowingSources) {
                MessageSourcesSheet(sources: message.webSources?.viewableEntries ?? [])
            }
        }
    }

    private var shouldCollapseTaskResult: Bool {
        ChatContentVisibility.collapsesVoiceTaskResult(message, enabled: collapseVoiceTaskResult)
    }

    private var assistantContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 12) {
                if message.voice?.kind == "task_result" && !shouldCollapseTaskResult {
                    Label("Task result", systemImage: "checklist").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                ForEach(renderableContentEntries) { entry in
                    contentView(for: entry.item, index: entry.index, answerOverflow: entry.answerOverflow)
                        .modifier(VisibleRunObservation(experience: runExperience, run: message.runId,
                            stage: entry.item.type == "text" && !(entry.item.text?.isEmpty ?? true)
                                ? .firstText : .firstActivity))
                        .frame(maxWidth: 680, alignment: .leading)
                }

                if !message.isUser {
                    DeskReviewLinks(content: message.content)
                }

                ForEach(downloadReferences) { reference in
                    if let url = URL(string: reference.path) {
                        Button { openURL(url) } label: {
                            Label(reference.label, systemImage: "arrow.down.doc")
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityHint("Downloads this file using your signed-in account, then opens the export options.")
                    }
                }

                if let transientReasoningText {
                    reasoningView(
                        text: transientReasoningText,
                        key: "streaming-reasoning",
                        labelSuffix: reasoningBlockCount > 1 ? " \(reasoningBlockCount)" : nil
                    )
                    .frame(maxWidth: 680, alignment: .leading)
                }

                if showsPendingActivityFooter && !companionShowsProgress {
                    pendingActivityFooter
                        .frame(maxWidth: 680, alignment: .leading)
                }

                if message.isRunCancelled {
                    Label("Run cancelled", systemImage: "stop.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 680, alignment: .leading)
                } else if message.isIncomplete {
                    incompleteResponseFooter
                        .frame(maxWidth: 680, alignment: .leading)
                }

                if !message.isRunCancelled,
                   let pendingApproval = message.pendingApproval,
                   let approveAction,
                   let rejectAction {
                    ToolApprovalCard(
                        approval: pendingApproval,
                        decisionInFlight: approvalDecisionInFlight,
                        onApprove: approveAction,
                        onReject: rejectAction
                    )
                    .modifier(VisibleRunObservation(experience: runExperience, run: message.runId,
                                                    stage: .approvalVisible, approval: pendingApproval.approvalRequestId))
                    .frame(maxWidth: 680, alignment: .leading)
                } else if message.isPending && !companionShowsProgress && !message.isRunCancelled && !message.isRealtime && !hasVisibleMessageContent {
                    HStack(spacing: 8) {
                        ProgressView()
                            .scaleEffect(0.8)
                        Text("Working...")
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 680, alignment: .leading)
                }
            }
            if !shouldCollapseTaskResult, let parentActivity {
                parentActivity
                    .padding(.leading, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }
            let sourceCount = message.webSources?.viewableEntries.count ?? 0
            if hasVisibleAssistantText || message.voiceSessionId != nil || sourceCount > 0 || (inspectRun != nil && !message.isPending) {
                ChatMessageActions(message: message, voice: voiceService, media: imageService,
                    playbackAllowed: audioPlaybackAllowed && !message.isPending && !message.isIncomplete,
                    readAloudIsPlaying: readAloudIsPlaying, readAloudIsPreparing: readAloudIsPreparing,
                    onReadAloud: { readAloudAction(message.message, voiceName, platform) },
                    onStopReadAloud: stopReadAloud,
                    onChooseReadAloudVoice: chooseReadAloudVoice,
                    onVoiceHistory: onVoiceHistory, inspectRun: inspectRun,
                    sourceCount: sourceCount, onViewSources: sourceCount > 0 && !message.isPending ? { isShowingSources = true } : nil)
                    .padding(.leading, 10)
            }
        }
    }

    @ViewBuilder
    private func contentView(for item: MessageContentItem, index: Int, answerOverflow: Bool) -> some View {
        switch item.type {
        case "intermediate_text":
            intermediateMessageView(text: item.text ?? "")
        case "reasoning_text":
            reasoningView(
                text: item.text ?? "",
                key: item.contentItemId ?? "reasoning-\(index)",
                labelSuffix: reasoningBlockCount > 1 ? " \(reasoningOrdinal(for: index))" : nil
            )
        case "tool_invocation" where item.isCompletedAnswer && message.isAssistantRole && !message.isUser && !message.isVoiceMessage:
            answerView(for: item, overflow: answerOverflow)
        case "tool_invocation":
            VStack(alignment: .leading, spacing: 8) {
                if settingsManager.showToolInvocations || item.hasPendingToolApproval {
                    ToolInvocationContentView(item: item, onApprovalDecision: realtimeToolApprovalDecisionAction)
                }
                if message.isPending, let progress = ChatContentVisibility.generationProgress(item) {
                    ProgressView(progress).font(.subheadline)
                }
                if let heading = ImageResultProjection.heading(item) {
                    Text(heading).font(.subheadline.weight(.semibold))
                    ForEach(ImageResultProjection.images(item)) { reference in
                        SavedImageView(reference: reference, service: imageService, onUseForEdit: onUseForEdit, loadWhenVisible: true)
                        if !reference.isGIF, let imageService {
                            ChatLayerAction(reference: reference, documentId: ImageResultProjection.layerDocumentId(item),
                                            service: imageService)
                                .id(imageService.authorizationGeneration)
                        }
                    }
                }
                if let imageService {
                    ForEach(MusicResultProjection.tracks(item), id: \.self) { id in
                        generatedMusic(id: id, service: imageService)
                    }
                }
                ForEach(VideoResultProjection.videos(item), id: \.mediaId) { video in
                    if let id = video.mediaId, let imageService {
                        GeneratedVideoView(id: id, service: imageService)
                    }
                }
            }
        case "image":
            if let reference = SavedImageReference(item) {
                SavedImageView(reference: reference, service: imageService, onUseForEdit: onUseForEdit, loadWhenVisible: true)
            }
        case "video":
            videoAttachment(item)
        case "audio":
            if message.voiceSessionId == nil || message.voice?.kind == "task_result" { savedAudio(item) }
        default:
            let text = Markdown(item.text ?? "")
                .markdownImageProvider(CustomImageProvider())
                .padding(.horizontal, 10)
                .padding(.top, followsParentProgress(at: index) ? 0 : 10)
                .foregroundColor(.primary)
                .textSelection(.enabled)
            if hasSources && !message.isPending {
                text.contextMenu {
                    Button("View sources", systemImage: "link") { isShowingSources = true }
                    Button("Copy message", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.message }
                }
            } else {
                text
            }
        }
    }

    private func followsParentProgress(at index: Int) -> Bool {
        guard index > 0 else { return false }
        let previous = renderableContentItems[index - 1]
        return previous.type == "intermediate_text" && previous.contentItemId?.hasPrefix("subagent_update_") == true
    }

    private func reasoningOrdinal(for index: Int) -> Int {
        renderableContentItems[0...index].filter { $0.type == "reasoning_text" }.count
    }

    @ViewBuilder
    private func savedAudio(_ item: MessageContentItem) -> some View {
        if let id = item.mediaId, !id.isEmpty, let imageService {
            SavedVoiceAudio(mediaId: id, service: imageService, enabled: audioPlaybackAllowed,
                            name: ChatMediaAttachment.displayName(for: item), stopReadAloud: stopReadAloud)
        }
    }

    private func videoAttachment(_ item: MessageContentItem) -> some View {
        ChatVideoAttachment(item: item, service: imageService, enabled: audioPlaybackAllowed, stopReadAloud: stopReadAloud)
    }

    private struct ChatVideoAttachment: View {
        let item: MessageContentItem
        let service: MediaLibraryService?
        let enabled: Bool
        let stopReadAloud: (() -> Void)?
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize
        @State private var playing = false
        private var name: String { ChatMediaAttachment.displayName(for: item) }

        var body: some View {
            if let id = item.mediaId, !id.isEmpty, let service {
                Button {
                    guard !VoiceSessionManager.hasActiveCall else { return }
                    stopReadAloud?()
                    VoiceRecordingPlayer.stopCurrent()
                    playing = true
                } label: {
                    Label(name, systemImage: "play.rectangle.fill")
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(!enabled)
                .onChange(of: enabled) { _, allowed in if !allowed { playing = false } }
                .onChange(of: id) { _, _ in playing = false }
                .accessibilityLabel("Play " + name)
                .accessibilityIdentifier("chat.video.play")
                .sheet(isPresented: $playing) {
                    MediaPlaybackSheet(title: name) {
                        try await MediaLibraryViewModel.prepareVideoPlayback(id: id, service: service)
                    }
                }
            } else {
                Label(name, systemImage: "film")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private struct ChatLayerAction: View {
        let reference: SavedImageReference
        let documentId: String?
        let service: MediaLibraryService
        @State private var models: [GenerationModel] = []
        @State private var hasDraft = false
        @State private var loading = false
        @State private var source: MediaItem?
        @State private var error: String?

        private var canPrepare: Bool {
            !LayerChoice.available(for: reference, models: models).isEmpty
        }

        var body: some View {
            VStack(alignment: .leading) {
                if documentId != nil || canPrepare || hasDraft {
                    Button {
                        Task { await open() }
                    } label: {
                        if loading {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Opening layers…")
                            }
                        } else {
                            Label(documentId == nil ? "Edit layers" : "Open layers", systemImage: "square.3.layers.3d")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(loading)
                    .accessibilityHint(documentId == nil
                                       ? "Check for saved edits or choose how to prepare layers."
                                       : "Opens the prepared layers without a new generation.")
                    .accessibilityIdentifier("chat.layers.open")
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .task(id: reference.mediaId) {
                guard documentId == nil else { return }
                let catalog = await service.layerModels()
                guard !Task.isCancelled else { return }
                models = catalog
                if !canPrepare {
                    let saved = await service.hasLayerDraft(for: reference.mediaId)
                    guard !Task.isCancelled else { return }
                    hasDraft = saved
                }
            }
            .coversInlineVoiceCall(source != nil)
            .fullScreenCover(item: $source) { media in
                NativeLayerEditor(item: media, service: service, choices: LayerChoice.available(for: media, models: models),
                                  documentId: documentId)
            }
        }

        private func open() async {
            guard !loading else { return }
            loading = true
            defer { loading = false }
            error = nil
            let authority = service.authorizationGeneration
            do {
                let media = try await service.getMedia(id: reference.mediaId)
                guard authority == service.authorizationGeneration else { return }
                guard media.id == reference.mediaId, media.type == .image, !media.isGIF else {
                    throw NativeImageError.invalid
                }
                source = media
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func generatedMusic(id: String, service: MediaLibraryService) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MusicPlaybackControls(id: id, name: "Generated music", service: service,
                                  enabled: audioPlaybackAllowed, stopReadAloud: stopReadAloud)
            if let libraryRouter {
                Button {
                    libraryRouter.libraryRequest = .init(mediaId: id)
                } label: {
                    Label("View in Media Library", systemImage: "square.stack")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 44)
                }
                .accessibilityHint("Opens song details, editing and download options.")
            }
        }
        .padding(12)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private struct GeneratedVideoView: View {
        let id: String
        let service: MediaLibraryService
        @StateObject private var playback = MediaPlaybackModel()
        @State private var playing = false
        @State private var attempt = 0
        @State private var download: IdentifiableURL?
        @State private var downloadedFile: URL?
        @State private var downloadTask: Task<Void, Never>?
        @State private var error: String?
        @Environment(\.scenePhase) private var scenePhase

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text("Generated video").font(.subheadline.weight(.semibold))
                if playing {
                    VideoPlayer(player: playback.player).aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { if playback.isLoading { ProgressView().tint(.white) } }
                        .task(id: attempt) {
                            playback.setActive(scenePhase == .active)
                            await playback.load { try await MediaLibraryViewModel.prepareVideoPlayback(id: id, service: service) }
                        }
                    if let failure = playback.errorMessage {
                        Text(failure).font(.caption)
                        Button("Retry") { attempt += 1 }
                    }
                } else {
                    Button("Play video", systemImage: "play.rectangle") { playing = true }.buttonStyle(.bordered)
                }
                Button("Download", systemImage: "square.and.arrow.down") {
                    guard downloadTask == nil else { return }
                    error = nil
                    downloadTask = Task { await prepareShare() }
                }.disabled(downloadTask != nil)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .coversInlineVoiceCall(download != nil)
            .sheet(item: $download, onDismiss: cleanDownload) { LibraryShareSheet(items: [$0.url]) }
            .onChange(of: scenePhase) { _, state in playback.setActive(state == .active) }
            .onDisappear {
                downloadTask?.cancel()
                downloadTask = nil
                playback.close()
                playing = false
                cleanDownload()
            }
        }

        private func prepareShare() async {
            defer { if !Task.isCancelled { downloadTask = nil } }
            do {
                try Task.checkCancellation()
                let file = try await MediaLibraryViewModel.prepareVideoPlayback(id: id, service: service)
                guard !Task.isCancelled else { MediaPlaybackFiles.remove(file); return }
                downloadedFile = file
                download = IdentifiableURL(url: file)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }

        private func cleanDownload() {
            if let downloadedFile { MediaPlaybackFiles.remove(downloadedFile) }
            downloadedFile = nil
        }
    }

    @ViewBuilder
    private func answerView(for item: MessageContentItem, overflow: Bool) -> some View {
        let projection = answers ?? MessageAnswers(message)
        let id = item.toolInvocationId ?? ""
        if overflow {
            Label("More interactive content was omitted. Ask for the remaining sections in another reply.",
                  systemImage: "square.stack.3d.up").font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("answer.overflow")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let entry = projection.entries[id] {
                    AnswerSurface(entry: entry, context: answerContext)
                        .id(answerContext?.authority)
                        .id(entry.anchor)
                } else if !projection.appended.contains(id) {
                    Label("This interactive answer is unavailable.", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if settingsManager.showToolInvocations {
                    DisclosureGroup("Tool details") {
                        ToolInvocationContentView(item: item, onApprovalDecision: realtimeToolApprovalDecisionAction)
                    }.font(.footnote)
                }
            }
        }
    }

    private func stableContentKey(for item: MessageContentItem, fallbackIndex: Int) -> String {
        if let toolInvocationId = item.toolInvocationId, !toolInvocationId.isEmpty { return "tool-\(toolInvocationId)" }
        if item.type == "image", let mediaId = item.mediaId { return "image-\(mediaId)" }
        if let contentItemId = item.contentItemId, !contentItemId.isEmpty {
            return "content-\(contentItemId)"
        }

        if let toolInvocationId = item.toolInvocationId, !toolInvocationId.isEmpty {
            return "tool-\(toolInvocationId)"
        }

        let previewText = String((item.text ?? "").prefix(32))
        return "\(item.type)-\(fallbackIndex)-\(previewText)"
    }

    private func reasoningView(text: String, key: String, labelSuffix: String?) -> some View {
        let isExpanded = expandedReasoningKeys.contains(key)
        let reasoningLabel = labelSuffix.map { "Reasoning summary\($0)" }
            ?? (message.isPending ? "Live reasoning summary" : "Reasoning summary")
        let hintLabel = isExpanded ? "Hide summary" : "Tap to expand"

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isExpanded {
                        expandedReasoningKeys.remove(key)
                    } else {
                        expandedReasoningKeys.insert(key)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color(uiColor: .tertiarySystemFill))
                            .frame(width: 32, height: 32)

                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.primary.opacity(isExpanded ? 0.95 : 0.82))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(reasoningLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)

                        Text(hintLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.9))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(isExpanded ? 0.08 : 0.04), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

            if isExpanded {
                Markdown(text)
                    .markdownImageProvider(CustomImageProvider())
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 16)
                    .padding(.trailing, 14)
                    .padding(.bottom, 14)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground).opacity(isExpanded ? 0.72 : 0.001))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(isExpanded ? 0.3 : 0), lineWidth: 1)
        )
        .padding(.vertical, 1)
    }

    @ViewBuilder
    private func intermediateMessageView(text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Markdown(text)
                .markdownImageProvider(CustomImageProvider())
                .font(.callout)
                .foregroundStyle(.primary.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.05), lineWidth: 1)

                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.secondary.opacity(0.38))
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .padding(.leading, 7)
            }
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 2)
    }

    private var pendingActivityFooter: some View {
        HStack(spacing: 8) {
            ProgressView()
                .scaleEffect(0.72)

            Text("Continuing…")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
    }

    private var incompleteResponseFooter: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Response not completed")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("GAIA kept the partial response above.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.orange.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.orange.opacity(0.22), lineWidth: 1)
        )
    }
}

private struct ToolInvocationContentView: View {
    let item: MessageContentItem
    let onApprovalDecision: ((String, RunApprovalDecisionInFlight, @escaping (Error?) -> Void) -> Void)?

    @State private var isExpanded = false
    @State private var isShowingArgumentPreview = false
    @State private var isShowingResultPreview = false
    @State private var approvalDecisionInFlight: RunApprovalDecisionInFlight?
    @State private var approvalErrorMessage: String?
    @State private var submittedApprovalId: String?

    private var displayArguments: RunApprovalDisplayArguments? {
        displayArguments(from: item.displayArguments)
    }

    private var displayResult: RunApprovalDisplayArguments? {
        displayArguments(from: item.displayResult)
    }

    private var argumentPreviewValue: JSONValue? {
        if displayArguments != nil {
            return nil
        }

        return item.displayArguments
    }

    private var resultPreviewValue: JSONValue? {
        if displayResult != nil {
            return nil
        }

        return item.displayResult
    }

    private var friendlyToolTitle: String? {
        switch item.functionName {
        case "prepare_code_task": "Draft coding task"
        case "list_code_targets": "Find repositories"
        case "list_code_tasks": "Find coding tasks"
        case "start_code_task", "start_code_task_automatic": "Start coding task"
        case "continue_code_task", "continue_code_task_automatic": "Continue coding task"
        case "stop_code_task", "stop_code_task_automatic": "Stop coding task"
        case "get_code_task_status": "Check coding progress"
        case "get_code_task_results": "Read coding results"
        case "microsoft_calendar_respond": "Outlook invitation response"
        case "google_calendar_respond": "Google Calendar invitation response"
        case "prepare_desk_mail": "Prepare email"
        case "prepare_desk_action", "prepare_desk_item": "Prepare Desk review"
        case "find_desk_items": "Find Desk items"
        case "list_mail_tracking": "Check mail schedules"
        case "schedule_mail_briefing": "Schedule an inbox briefing"
        case "track_mail_reply": "Track a reply"
        case "cancel_mail_tracking": "Stop mail tracking"
        default: nil
        }
    }

    private var outlookResponseNotice: String? {
        guard item.functionName == "microsoft_calendar_respond", item.status == "completed",
              let result = (displayResult?.value ?? resultPreviewValue)?.objectValue,
              result["provider"] == .string("microsoft"),
              result["status"] == .string("accepted") || result["status"] == .string("succeeded") else { return nil }
        switch result["notifications"]?.stringValue {
        case "response_requested": return "Outlook accepted the RSVP request. Delivery to the organizer is unconfirmed."
        case "response_suppressed": return "Outlook accepted the RSVP request without notifying the organizer."
        default: return nil
        }
    }

    private var hasDetails: Bool {
        displayArguments != nil || displayResult != nil || argumentPreviewValue != nil || resultPreviewValue != nil
    }

    private var canSubmitApprovalDecision: Bool {
        item.hasPendingToolApproval && onApprovalDecision != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(statusColor)

                ToolInvocationHeading(title: friendlyToolTitle ?? item.functionName ?? item.toolId ?? "Tool", isExpanded: isExpanded) {
                    Text(statusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(statusColor.opacity(0.12))
                        )
                }
                .layoutPriority(1)

                if hasDetails {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let outlookResponseNotice {
                Text(outlookResponseNotice)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if hasDetails && isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    if friendlyToolTitle != nil, let name = item.functionName {
                        LabeledContent("Tool") { Text(verbatim: name) }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let displayArguments {
                        ApprovalArgumentsView(
                            displayArguments: displayArguments,
                            title: "Arguments",
                            copyAccessibilityLabel: "Copy sanitized tool arguments as JSON",
                            maxVisibleRows: 5
                        )
                    }

                    if let argumentPreviewValue {
                        detailPreviewSection(
                            title: "Arguments",
                            value: argumentPreviewValue,
                            isExpanded: $isShowingArgumentPreview,
                            copyAccessibilityLabel: "Copy tool arguments as JSON"
                        )
                    }

                    if let displayResult {
                        ApprovalArgumentsView(
                            displayArguments: displayResult,
                            title: "Result",
                            copyAccessibilityLabel: "Copy sanitized tool result as JSON",
                            maxVisibleRows: 5
                        )
                    }

                    if let resultPreviewValue {
                        detailPreviewSection(
                            title: "Result",
                            value: resultPreviewValue,
                            isExpanded: $isShowingResultPreview,
                            copyAccessibilityLabel: "Copy tool result as JSON"
                        )
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if canSubmitApprovalDecision, let pendingApproval = item.pendingApproval {
                ToolApprovalCard(
                    approval: pendingApproval,
                    decisionInFlight: approvalDecisionInFlight,
                    onApprove: {
                        submitApprovalDecision(.approving, approvalRequestId: pendingApproval.approvalRequestId)
                    },
                    onReject: {
                        submitApprovalDecision(.rejecting, approvalRequestId: pendingApproval.approvalRequestId)
                    }
                )

                if let approvalErrorMessage {
                    Text(approvalErrorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.05), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 2)
        .onChange(of: item.pendingApproval?.approvalRequestId) { _, _ in
            submittedApprovalId = nil
            approvalDecisionInFlight = nil
            approvalErrorMessage = nil
        }
    }

    private func submitApprovalDecision(_ decision: RunApprovalDecisionInFlight, approvalRequestId: String) {
        guard approvalDecisionInFlight == nil, let onApprovalDecision,
              item.hasPendingToolApproval, let approval = item.pendingApproval,
              approval.approvalRequestId == approvalRequestId,
              decision != .approving || approval.approvalPreviewError == nil else {
            return
        }

        approvalErrorMessage = nil
        submittedApprovalId = approvalRequestId
        approvalDecisionInFlight = decision
        onApprovalDecision(approvalRequestId, decision) { error in
            guard submittedApprovalId == approvalRequestId, let error else {
                return
            }

            approvalDecisionInFlight = nil
            approvalErrorMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private func detailPreviewSection(
        title: String,
        value: JSONValue,
        isExpanded: Binding<Bool>,
        copyAccessibilityLabel: String
    ) -> some View {
        ToolInvocationPreviewSection(
            title: title,
            value: value,
            isExpanded: isExpanded,
            copyAccessibilityLabel: copyAccessibilityLabel
        )
    }

    private func displayArguments(from value: JSONValue?) -> RunApprovalDisplayArguments? {
        guard let objectValue = value?.objectValue,
              let payloadValue = objectValue["value"] else {
            return nil
        }

        let redactions = objectValue["redactions"]?.arrayValue?.compactMap { entry -> RunApprovalArgumentRedaction? in
            guard let object = entry.objectValue,
                  let path = object["path"]?.stringValue,
                  let reason = object["reason"]?.stringValue else {
                return nil
            }

            return RunApprovalArgumentRedaction(path: path, reason: reason)
        } ?? []

        let collapsed = objectValue["collapsed"]?.arrayValue?.compactMap { entry -> RunApprovalCollapsedArgumentField? in
            guard let object = entry.objectValue,
                  let path = object["path"]?.stringValue,
                  let reason = object["reason"]?.stringValue else {
                return nil
            }

            return RunApprovalCollapsedArgumentField(
                path: path,
                label: object["label"]?.stringValue,
                reason: reason
            )
        } ?? []

        return RunApprovalDisplayArguments(
            value: payloadValue,
            redactions: redactions,
            collapsed: collapsed
        )
    }

    private var statusLabel: String {
        item.toolStatusLabel
    }

    private var statusColor: Color {
        switch item.status {
        case "completed", "approved":
            return .green
        case "failed", "rejected", "denied":
            return .red
        case "requires_approval":
            return .orange
        default:
            return .blue
        }
    }

    private var iconName: String {
        switch item.status {
        case "completed", "approved":
            return "checkmark.circle.fill"
        case "failed", "rejected", "denied":
            return "xmark.octagon.fill"
        case "requires_approval":
            return "hand.raised.fill"
        default:
            return "wrench.and.screwdriver.fill"
        }
    }
}

private struct ToolInvocationPreviewSection: View {
    let title: String
    let value: JSONValue
    @Binding var isExpanded: Bool
    let copyAccessibilityLabel: String

    @State private var copyState: CopyState = .idle

    private enum CopyState {
        case idle
        case copied
    }

    private var formattedValue: String {
        value.prettyPrintedDescription ?? value.inlineDescription
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)

                Spacer(minLength: 12)

                Button {
                    UIPasteboard.general.string = formattedValue
                    withAnimation(.easeInOut(duration: 0.2)) {
                        copyState = .copied
                    }

                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        await MainActor.run {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                copyState = .idle
                            }
                        }
                    }
                } label: {
                    Label(copyState == .copied ? "Copied" : "Copy", systemImage: copyState == .copied ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .accessibilityLabel(copyState == .copied ? "Copied" : copyAccessibilityLabel)
                .buttonStyle(.plain)
                .foregroundStyle(copyState == .copied ? Color.green : Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            copyState == .copied
                                ? Color.green.opacity(0.14)
                                : Color.accentColor.opacity(0.14)
                        )
                )
            }

            DisclosureGroup(isExpanded: $isExpanded) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(formattedValue)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(uiColor: .tertiarySystemBackground).opacity(0.92))
                )
                .padding(.top, 10)
            } label: {
                Text("JSON details")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#if DEBUG
/// Only the explicitly launched offline acceptance surface installs this protocol.
private final class SourceIconFixtureProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }

        let failed = url.lastPathComponent == "failed.png"
        let data = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 20)).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 7, y: 3, width: 6, height: 7))
            UIColor.black.setFill()
            context.fill(CGRect(x: 7, y: 10, width: 6, height: 7))
        }
        let response = HTTPURLResponse(url: url, statusCode: failed ? 404 : 200,
                                       httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { /* The fixture owns no transport to cancel. */ }
}

/// Offline acceptance of the production ChatRow and Sources sheet. No auth or services.
struct WebSourcesAcceptanceView: View {
    @State private var scenario = "Saved answer"
    @State private var choosingScenario = false
    @State private var readAloudCount = 0
    @State private var showsEmptySources = false
    private let scenarios = ["Saved answer", "Source only", "Icons", "Untitled pages", "Voice task result", "Empty sheet", "Legacy", "Unsafe only", "Explicit clear"]

    private var message: ChatMessage {
        let iconEntries = [
            source("icon-search", "https://example.com/icon", "Recorded site icon", false, icon: "https://icons.example.com/fixture.png"),
            source("icon-open", "https://example.com/icon#open", "Recorded site icon", true, icon: "https://icons.example.com/fixture.png"),
            source("missing-icon", "https://example.com/missing", "Missing icon uses globe", false),
            source("invalid-icon", "https://example.com/invalid", "Invalid icon uses globe", false, icon: "http://localhost/icon"),
            source("failed-icon", "https://example.com/failed", "Failed icon uses globe", false, icon: "https://icons.example.com/failed.png")
        ]
        let entries: [MessageWebSource]
        switch scenario {
        case "Icons":
            entries = iconEntries
        case "Untitled pages":
            entries = [
                source("root", "https://example.com/", "", false),
                source("guide", "https://example.com/guide/start?ref=fixture", "example.com", false)
            ]
        default:
            entries = [
                source("consulted", "https://example.org/consulted", "Other retrieved source", false),
                source("cited", "https://example.com/", "[Literal title](javascript:bad) <b>saved evidence</b>", true),
                source("duplicate", "https://EXAMPLE.com:443/#search-result", "Distinct capture of same URL", false),
                source("unsafe-js", "javascript:alert(1)", "UNSAFE JAVASCRIPT", false),
                source("unsafe-data", "data:text/html,bad", "UNSAFE DATA", false),
                source("unsafe-file", "file:///tmp/bad", "UNSAFE FILE", false),
                source("unsafe-user", "https://user:password@example.com/", "UNSAFE CREDENTIALS", false),
                source("unsafe-control", "https://example.com/\nunsafe", "UNSAFE CONTROL", false)
            ]
        }
        let visibleEntries: [MessageWebSource] = if scenario == "Explicit clear" {
            []
        } else if scenario == "Unsafe only" {
            entries.filter { $0.safeURL == nil }
        } else {
            entries
        }
        let sources: MessageWebSources? = scenario == "Legacy" ? nil : MessageWebSources(
            version: 1,
            entries: visibleEntries
        )
        return ChatMessage(
            id: "native-sources-\(scenario)",
            message: scenario == "Source only" ? "" : "Saved **Markdown answer** remains unchanged.",
            isUser: false,
            voice: scenario == "Voice task result" ? MessageVoiceMetadata(sessionId: "fixture", kind: "task_result", taskId: nil, runId: nil) : nil,
            webSources: sources
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Button("Fixture: \(scenario)") { choosingScenario.toggle() }
                        .accessibilityIdentifier("sources-fixture-selector")
                    if choosingScenario {
                        ForEach(scenarios, id: \.self) { value in
                            Button(value) {
                                scenario = value
                                choosingScenario = false
                            }
                            .accessibilityIdentifier("sources-fixture-option-\(value)")
                        }
                    }
                    Text("Offline Sources acceptance").font(.headline)
                    if scenario == "Empty sheet" {
                        Button("View empty Sources") { showsEmptySources = true }
                            .sheet(isPresented: $showsEmptySources) {
                                MessageSourcesSheet(sources: [])
                            }
                    }
                    ChatRow(
                        message: message, voiceName: "", platform: "",
                        readAloudAction: { _, _, _ in readAloudCount += 1 },
                        approvalDecisionInFlight: nil, approveAction: nil, rejectAction: nil,
                        realtimeToolApprovalDecisionAction: nil, stopReadAloud: { /* Audio playback is disabled in this row. */ }
                    )
                    .id(scenario)
                    Text("Read Aloud requests: \(readAloudCount)")
                }
                .padding()
            }
            .navigationTitle("Sources fixture")
        }
        .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--sources-dark") ? .dark : nil)
        .tint(.primary)
    }

    private func source(_ id: String, _ url: String, _ title: String, _ cited: Bool, icon: String? = nil) -> MessageWebSource {
        MessageWebSource(sourceRef: id, toolInvocationId: "fixture-\(id)", url: url,
                         title: title, faviconUrl: icon, observedKind: cited ? .extractedPage : .searchResult,
                         observedAt: "2026-10-20T12:00:00Z", citedInAnswer: cited)
    }
}
#endif


/// Internal references never become URLs, Markdown, copied text or share payloads.
struct ConversationReferences: View {
    let references: [ConversationSource]
    let conversationID: String
    let answerID: String
    let services: ServiceBundle
    @EnvironmentObject private var session: AppSessionStore
    @State private var selected: Selection?
    @State private var previousActiveChat: String?
    @State private var expanded = false

    private struct Selection: Identifiable {
        let id = UUID()
        let source: ConversationSource
    }

    var body: some View {
        // Keep the dismissal observer mounted when the last source disappears.
        let visible = session.allowsSourceLink(to: conversationID)
            ? references.filter { session.allowsSourceLink(to: $0.conversationId) } : []
        content(visible)
    }

    private func content(_ references: [ConversationSource]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(references.prefix(expanded ? references.count : 1).enumerated()), id: \.offset) { index, source in
                Button {
                    previousActiveChat = session.activeConversationId
                    selected = Selection(source: source)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "text.bubble")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(verbatim: label(source, index: index, in: references))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Preview the original message")
                .accessibilityIdentifier("conversation.source.\(index)")
            }
            if references.count > 1 {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        if expanded { Text("Show fewer sources") }
                        else if references.count == 2 { Text("Show 1 more source") }
                        else { Text("Show \(references.count - 1) more sources") }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("conversation.source.toggle")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: references) { _, updated in
            if let source = selected?.source, !updated.contains(where: {
                $0.conversationId == source.conversationId && $0.messageId == source.messageId
            }) {
                selected = nil
            }
        }
        .coversInlineVoiceCall(selected != nil)
        .sheet(item: $selected, onDismiss: {
            if session.services?.conversationService === services.conversationService, session.activeConversationId == nil {
                session.restoreActiveConversationIfVacant(previousActiveChat)
            }
        }) { selection in
            ConversationSourcePreview(source: selection.source, origin: conversationID, answerID: answerID, services: services)
                .presentationDragIndicator(.visible)
        }
    }

    private func label(_ source: ConversationSource, index: Int, in references: [ConversationSource]) -> String {
        let ordinal = references.count > 1 ? String(localized: "Source \(index + 1)") : nil
        guard let chat = session.conversations.first(where: { $0.id == source.conversationId }), chat.fresh != true
        else { return ordinal ?? String(localized: "Earlier discussion") }
        let name = session.displayTitle(for: chat)
        let sameThread = references.contains {
            $0.conversationId == source.conversationId && $0.messageId != source.messageId
        }
        let title = sameThread
            ? String(localized: "\(name) · Source \(index + 1)")
            : String(localized: "From \(name)")
        guard let date = ConversationSource.displayDate(for: source.timestamp) else { return title }
        return title + " · " + date.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct ConversationSourcePreview: View {
    let source: ConversationSource
    let origin: String
    let answerID: String
    let services: ServiceBundle
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var session: AppSessionStore
    @State private var selected: Message?
    @State private var unavailable = false
    @State private var open = false
    @State private var refresh = UUID()

    private var anchor: MessagePageAnchor {
        .source(messageId: source.messageId, sourceConversationId: origin, answerMessageId: answerID)
    }
    private var chat: Chat? { session.conversations.first { $0.id == source.conversationId } }
    private var originChat: Chat? { session.conversations.first { $0.id == origin } }
    private var eligible: Bool {
        session.allowsSourceLink(to: origin) && session.allowsSourceLink(to: source.conversationId)
    }

    var body: some View {
        NavigationStack {
            Group {
                if unavailable {
                    ContentUnavailableView("Source unavailable", systemImage: "text.bubble")
                } else if let selected {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(verbatim: chat.map { session.displayTitle(for: $0) } ?? String(localized: "Earlier discussion"))
                                .font(.title3.weight(.semibold))
                            if let date = ConversationSource.displayDate(for: selected.timestamp) {
                                Text(date, format: .dateTime.month().day().year().hour().minute()).foregroundStyle(.secondary)
                            }
                            // No tool surfaces, remote content, media auto-play, or receipt observers in preview.
                            let excerpt = selected.content.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
                            if excerpt.isEmpty {
                                Label("Open the chat to view this attachment.", systemImage: "paperclip")
                            } else {
                                Text(verbatim: excerpt).textSelection(.enabled)
                            }
                            Button("Open chat") { open = true }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("conversation.source.open")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                } else {
                    ProgressView("Loading source")
                }
            }
            .navigationTitle("Earlier discussion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Back to answer") { dismiss() } }
            }
            .navigationDestination(isPresented: $open) {
                AnyView(ChatView(viewModel: ChatViewModel(services: services, id: source.conversationId),
                                  services: services, initialConversation: chat,
                                  sourceMessageID: source.messageId, sourceAnchor: anchor))
            }
        }
        .presentationDetents(open ? [.large] : [.medium, .large])
        // The preview disappears while its destination is pushed. Keep the recheck
        // on the stack so a revoked source cannot stay open after a foreground change.
        .task(id: refresh) { await reloadSource() }
        .onChange(of: eligible) { _, allowed in
            if !allowed { hideSource() }
            refresh = UUID()
        }
        .onChange(of: chat?.summaryVersion) { _, _ in refresh = UUID() }
        .onChange(of: originChat?.summaryVersion) { _, _ in refresh = UUID() }
        .onChange(of: scenePhase) { _, _ in refresh = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaInsightPolicyChanged)) { _ in refresh = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in dismiss() }
    }

    private func reloadSource() async {
        selected = nil
        unavailable = false
        guard scenePhase == .active else { return }
        guard eligible else { return hideSource() }
        do {
            let page = try await services.messageService.fetchMessagePage(
                chatId: source.conversationId, anchor: anchor, limit: 1
            )
            try Task.checkCancellation()
            guard eligible, let message = page.messages.first(where: { $0.id == source.messageId }) else {
                return hideSource()
            }
            selected = message
        } catch {
            if !Task.isCancelled { hideSource() }
        }
    }

    private func hideSource() {
        selected = nil
        unavailable = true
        open = false
    }
}
