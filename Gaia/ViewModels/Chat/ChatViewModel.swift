import GaiaSDK
import Foundation
import PhotosUI
import Combine
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

enum RunApprovalDecisionInFlight: String {
    case approving
    case rejecting
}

@MainActor
class ChatViewModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var composerText = ""
    @Published var codeTools = ChatCodeTools()

    var allowsChatCode: Bool {
        isPersonalChat && (chatId == nil || observedModel?.projectId == nil)
    }

    /// Keep the same short preview in the sidebar, without ending in half a word.
    nonisolated static func initialTitle(_ message: String) -> String {
        let preview = message.prefix(21)
        guard preview.count > 20 else { return message }
        let prefix = preview.prefix(19)
        if !preview[prefix.endIndex].isWhitespace, let space = prefix.lastIndex(where: \.isWhitespace) {
            return prefix[..<space].trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private var isPersonalChat: Bool {
        guard currentAssistantContextId == nil else { return false }
        // A chat opened by ID can be missing from the local conversation summaries.
        guard let chatId else { return true }
        return observedModel?.id == chatId && observedModel?.assistantId == nil
    }

    var supportsInteractiveAnswers: Bool {
        isPersonalChat && selectedCatalogModel?.supportsTools == true
            && selectedCatalogModel?.supportsConversationalImageEditing != true
    }

    func insertAnswerDraft(_ draft: String, in conversation: String) -> Bool {
        guard currentChatId == conversation, isPersonalChat, isObservingChat, delegationPolicyReady,
              composerText.isEmpty, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              attachmentCount == 0, !isImportingMedia, !isStartingRun, !isRecoveringRun, !isChangingChatModel,
              activeRunId == nil, pendingApproval == nil else { return false }
        composerText = draft
        return true
    }
    @Published var draftFresh: Bool? = nil
    @Published var draftWorkUpdates: WorkUpdates = .inherit
    private var requestedWorkUpdates: WorkUpdates? {
        draftFresh != true && draftWorkUpdates == .onRequest ? .onRequest : nil
    }
    @Published var draftDelegation = DelegationSettings(enabled: false)
    @Published private(set) var delegationPolicyReady = true
    @Published private(set) var resolvedDelegation: DelegationSettings?
    var resolvedDelegationEnabled: Bool { resolvedDelegation?.enabled == true }
    @Published private(set) var delegationPolicyError: String?
    @Published var isLoading: Bool = false
    @Published var chatResponse: String?
    @Published var errorMessage: String?
    @Published var mediaAttachments: [ChatMediaAttachment] = [] {
        didSet {
            if let pausedUploadID, !mediaAttachments.contains(where: { $0.id == pausedUploadID }) {
                self.pausedUploadID = nil
            }
            let previousAudio = oldValue.filter { $0.kind == .audio }.map(\.id)
            if previousAudio != mediaAttachments.filter({ $0.kind == .audio }).map(\.id) {
                audioReviewDraft = MediaReviewDraft()
            }
            let previous = oldValue.filter { $0.kind == .video }.map(\.id)
            if previous != mediaAttachments.filter({ $0.kind == .video }).map(\.id) {
                videoReviewDraft = MediaReviewDraft()
            }
        }
    }
    @Published var videoReviewDraft = MediaReviewDraft()
    @Published var audioReviewDraft = MediaReviewDraft()
    @Published private(set) var pausedUploadID: UUID?
    @Published private(set) var mediaUpload: ChatMediaUploadStatus?
    private var uploadTask: Task<String, Error>?
    typealias UploadMedia = @Sendable (
        PreparedMediaUpload, Int, @escaping @Sendable (PreparedMediaUpload.Progress) async -> Void
    ) async throws -> String
    private var uploadMedia: UploadMedia?
    private var modelPreferences = ChatModelPreferences()
    private var uploadVideo: (@Sendable (PreparedVideoUpload) async throws -> String)?

    @Published private(set) var isImportingMedia = false
    private var selectedCatalogModel: Model? {
        imageChatModels.first { $0.id == selectedModel }?.model
    }

    private var modalities: [String] { selectedCatalogModel?.inputModalities ?? [] }
    var supportsVideo: Bool { modalities.contains("video") }
    var supportsAudio: Bool { modalities.contains("audio") }
    var attachmentLimits: ChatAttachmentLimits { ChatAttachmentLimits(catalog: selectedCatalogModel?.inputLimits) }
    private var imageCount: Int { selectedImages.count + savedImageReferences.count }
    var attachmentCount: Int { mediaAttachments.count + imageCount }

    var supportsFastMode: Bool { selectedCatalogModel?.supportsFastMode == true }
    var fastMode: Bool {
        get { supportsFastMode && modelPreferences.isFast(selectedModel, authority: OAuthCredentialState.shared.currentAuthority) }
        set {
            guard supportsFastMode else { return }
            objectWillChange.send()
            modelPreferences.setFast(newValue, for: selectedModel, authority: OAuthCredentialState.shared.currentAuthority)
        }
    }

    var audioReview: ChatAudioReview? {
        guard supportsAudio, let segment = attachmentLimits.catalog?.audioSegmentSeconds else { return nil }
        let files = mediaAttachments.filter { $0.kind == .audio }
        guard files.count == 1 else { return nil }
        return ChatAudioReview(segmentSeconds: segment, duration: files[0].durationSeconds, draft: audioReviewDraft)
    }

    var videoReview: ChatVideoReview? {
        guard supportsVideo, mediaAttachments.contains(where: { $0.kind == .video }) || messages.contains(where: {
            $0.isUser && $0.content.contains { $0.type == "video" }
        }) else { return nil }
        return videoProcessing
    }

    var videoProcessing: ChatVideoReview? {
        guard supportsVideo, let capabilities = selectedCatalogModel?.videoUnderstanding else { return nil }
        let videos = mediaAttachments.filter { $0.kind == .video }
        // GAIA fills remaining video slots from the newest end of user history.
        var remaining = (attachmentLimits.catalog?.maxVideos ?? Int.max) - videos.count
        var previous = 0
        history: for message in messages.reversed() where message.isUser {
            for item in message.content.reversed() where item.type == "video" {
                guard remaining > 0 else { break history }
                previous = max(previous, item.fileSize ?? 0)
                remaining -= 1
            }
        }
        let authority = OAuthCredentialState.shared.currentAuthority
        return ChatVideoReview(
            capabilities: capabilities,
            preferredExecution: modelPreferences.choice(for: selectedModel, authority: authority),
            newVideoCount: videos.count,
            draft: videoReviewDraft,
            largestNewVideoBytes: videos.map(\.byteCount).max() ?? 0,
            largestHistoryVideoBytes: previous,
            duration: videos.count == 1 ? videos.first?.durationSeconds : nil
        )
    }

    private var videoOptionsForRun: VideoUnderstandingOptions? {
        if let videoReview { return videoReview.options }

        // The server can include earlier videos outside the pages this device has loaded.
        guard chatId != nil, let processing = videoProcessing,
              let choice = processing.preferredExecution,
              processing.capabilities.allowedExecutionModes.contains(choice) else { return nil }
        return VideoUnderstandingOptions(execution: choice)
    }

    func chooseVideoExecution(_ choice: VideoExecutionMode) {
        guard let videoReview = videoProcessing, videoReview.canChooseExecution,
              videoReview.capabilities.allowedExecutionModes.contains(choice) else { return }
        objectWillChange.send()
        modelPreferences.remember(choice, for: selectedModel, authority: OAuthCredentialState.shared.currentAuthority)
    }

    var photoPickerLimit: Int {
        let limits = attachmentLimits
        let total = limits.totalLimit(includesClips: !mediaAttachments.isEmpty)
        let remainingTotal = total.map { $0 - attachmentCount } ?? 6
        let remainingPhotos = limits.catalog?.maxImages.map { $0 - imageCount } ?? remainingTotal
        // A picker maximum of zero means unlimited. Revalidate additions against the current draft.
        return max(1, min(remainingTotal, remainingPhotos))
    }

    var incompatibleMediaIssue: String? {
        ChatMediaAttachment.capabilityIssue(mediaAttachments, modalities: modalities)
    }

    var voiceAttachmentIssue: String? {
        guard mediaAttachments.isEmpty else {
            return "Remove audio and video attachments to send a voice message."
        }
        return attachmentCountIssue()
    }

    var mediaIssue: String? {
        if let incompatibleMediaIssue { return incompatibleMediaIssue }
        if !mediaAttachments.isEmpty && paintedDraft != nil {
            return "Clear the painted selection or remove the audio and video attachments."
        }
        return attachmentCountIssue() ?? attachmentLimits.clipIssue(mediaAttachments) ?? videoReview?.issue ?? audioReview?.issue
    }

    private func attachmentCountIssue(adding kind: ChatMediaAttachment.Kind? = nil, count: Int = 0) -> String? {
        let videos = mediaAttachments.filter { $0.kind == .video }.count
        return attachmentLimits.countIssue(
            images: imageCount + (kind == nil ? count : 0),
            audio: mediaAttachments.count - videos + (kind == .audio ? count : 0),
            videos: videos + (kind == .video ? count : 0)
        )
    }

    func canAttach(_ kind: ChatMediaAttachment.Kind? = nil) -> Bool {
        if let kind, !modalities.contains(kind.rawValue) { return false }
        return !isImportingMedia && !isStartingRun && attachmentCountIssue(adding: kind, count: 1) == nil
    }

    func addPhotos(_ images: [UIImage]) {
        if let issue = attachmentCountIssue(count: images.count) {
            errorMessage = issue
            return
        }
        selectedImages.append(contentsOf: images)
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty, !isImportingMedia else { return }
        if let issue = attachmentCountIssue(count: items.count) {
            errorMessage = issue
            return
        }

        let generation = viewGeneration
        let conversation = chatId
        isImportingMedia = true
        defer { isImportingMedia = false }
        var images: [UIImage] = []
        for item in items {
            let data = try? await item.loadTransferable(type: Data.self)
            guard isObservingChat, generation == viewGeneration, conversation == chatId, !Task.isCancelled else { return }
            guard let data, let image = UIImage(data: data) else {
                errorMessage = "Couldn’t load all selected photos. Select them again."
                return
            }
            images.append(image)
        }
        addPhotos(images)
    }

    @discardableResult
    func importMedia(_ urls: [URL], kind: ChatMediaAttachment.Kind) async -> Bool {
        guard !urls.isEmpty, !isImportingMedia else { return false }
        if let issue = attachmentCountIssue(adding: kind, count: urls.count) {
            errorMessage = issue
            return false
        }

        let generation = viewGeneration
        let conversation = chatId
        isImportingMedia = true
        defer { isImportingMedia = false }
        do {
            var additions: [ChatMediaAttachment] = []
            for url in urls {
                let attachment = try await ChatMediaAttachment.read(
                    url, kind: kind, uploadLimit: attachmentLimits.uploadLimit(for: kind)
                )
                try Task.checkCancellation()
                guard isObservingChat, generation == viewGeneration, conversation == chatId else { return false }
                additions.append(attachment)
                if let issue = attachmentCountIssue(adding: kind, count: urls.count)
                    ?? attachmentLimits.clipIssue(mediaAttachments + additions) {
                    errorMessage = issue
                    return false
                }
            }
            mediaAttachments.append(contentsOf: additions)
            return true
        } catch is CancellationError {
            // Cancellation needs no error message.
        } catch {
            if isObservingChat, generation == viewGeneration, conversation == chatId { errorMessage = error.localizedDescription }
        }
        return false
    }

    @Published var selectedImages: [UIImage] = []
    @Published private(set) var savedImageReferences: [SavedImageReference] = []
    @Published var paintedDraft: PaintedImageDraft?
    @Published private(set) var imageSelectionVersion = 0
    @Published private(set) var imageCapabilities: NativeImageEditingCapabilities?
    @Published private(set) var imageDiscoveryFailed = false
    @Published private(set) var imageChatModels: [IdentifiableModel] = []
    @Published private var imageToolRegistered = false
    @Published private(set) var paintedToolDiscoveryFailed = false
    private var imageToolService: ToolService?
    private var imageModelService: ModelService?
    private var imageMediaService: MediaLibraryService?
    var savedImageLimit: Int { imageCapabilities?.selectionLimit ?? 4 }

    func loadImageCapabilities(revalidatePaintedTools: Bool = false) async {
        do {
            if let imageModelService {
                do { imageChatModels = try await imageModelService.fetchModels() }
                catch is CancellationError { throw CancellationError() }
                catch { imageChatModels = []; throw error }
            }
            if let imageMediaService { imageCapabilities = try await imageMediaService.editingCapabilities() }
            imageDiscoveryFailed = false
        } catch is CancellationError { /* Cancellation needs no error message. */ }
        catch { imageDiscoveryFailed = true }

        if revalidatePaintedTools { await refreshPaintedToolRegistry() }
    }

    func refreshPaintedToolRegistry() async {
        guard let imageToolService else { return }
        do { updateImageToolRegistry(try await imageToolService.listTools()) }
        catch is CancellationError { /* Cancellation needs no error message. */ }
        catch {
            imageToolRegistered = false
            paintedToolDiscoveryFailed = true
        }
    }

    func updateImageToolRegistry(_ tools: [ToolInfo]) {
        imageToolRegistered = tools.contains { $0.functions.contains { $0.name == "edit_image" } }
        paintedToolDiscoveryFailed = false
    }

    func useImageForEdit(_ reference: SavedImageReference) {
        guard !savedImageReferences.contains(where: { $0.mediaId == reference.mediaId }) else { imageSelectionVersion += 1; return }
        guard savedImageReferences.count < savedImageLimit else { errorMessage = "Select up to \(savedImageLimit) saved images."; return }
        var original = reference
        original.editSelection = nil
        savedImageReferences.append(original)
        imageSelectionVersion += 1
    }

    func removeSavedImage(_ reference: SavedImageReference) {
        if paintedDraft?.selection.maskSourceMediaId == reference.mediaId { paintedDraft = nil }
        savedImageReferences.removeAll { $0.mediaId == reference.mediaId }
    }

    func composerPreview(_ reference: SavedImageReference) -> SavedImageReference {
        var copy = reference
        if let selection = paintedDraft?.selection, selection.maskSourceMediaId == reference.mediaId {
            copy.editSelection = SentImageSelection(maskMediaId: selection.maskMediaId)
        }
        return copy
    }

    func paintedEditors(settings: SettingsManager) -> [NativeImageEditingCapabilities.Editor] {
        paintedEditors(settings: settings, inputCount: savedImageReferences.count + selectedImages.count)
    }

    private func paintedEditors(settings: SettingsManager, inputCount: Int) -> [NativeImageEditingCapabilities.Editor] {
        guard mediaAttachments.isEmpty, !imageDiscoveryFailed, imageToolRegistered else { return [] }
        return Self.compatiblePaintedEditors(capabilities: imageCapabilities, inputCount: inputCount,
                                             chatModel: imageChatModels.first { $0.id == selectedModel }?.model,
                                             toolEnabled: imageEditToolSelected(settings.selectedToolNames))
    }

    func imageEditToolSelected(_ selectedTools: [String]) -> Bool {
        guard let assistantId = currentAssistantContextId else { return selectedTools.contains("edit_image") }
        guard resolvingAssistantId == nil else { return false }
        return activeAssistant?.id == assistantId && activeAssistant?.tools?.contains { $0.name == "edit_image" } == true
    }

    static func compatiblePaintedEditors(capabilities: NativeImageEditingCapabilities?, inputCount: Int,
                                         chatModel: Model?, toolEnabled: Bool) -> [NativeImageEditingCapabilities.Editor] {
        guard let capabilities, capabilities.enabled, toolEnabled, inputCount > 0, inputCount <= capabilities.selectionLimit,
              chatModel?.supportsTools == true, chatModel?.supportsConversationalImageEditing != true else { return [] }
        return capabilities.models?.filter { $0.supportsMask == true && inputCount <= ($0.maxInputImages ?? 1) } ?? []
    }

    func imageEditingGuidance(settings: SettingsManager) -> String {
        let model = imageChatModels.first { $0.id == selectedModel }?.model
        if model?.supportsConversationalImageEditing == true { return "Describe your changes. This model edits images directly in the conversation." }
        if imageDiscoveryFailed { return "Could not check image editing. Retry discovery before editing." }
        if paintedToolDiscoveryFailed { return "Could not check painted selections. Retry to check again." }
        guard imageCapabilities?.enabled == true else { return "Image editing is unavailable on this server." }
        guard model?.supportsTools == true else { return "Choose a chat model that supports image-editing tools." }
        if let assistantId = currentAssistantContextId {
            guard let assistant = activeAssistant, assistant.id == assistantId else { return "Image editing could not be verified for this assistant." }
            return NativeImageToolPolicy.guidance(for: assistant.tools?.map(\.name) ?? [], assistantBound: true)
        }
        return NativeImageToolPolicy.guidance(for: settings.selectedToolNames, assistantBound: false)
    }

    private func imageSafeTools(_ tools: [String]) -> [String] {
        let model = imageChatModels.first { $0.id == selectedModel }?.model
        return NativeImageToolPolicy.functions(tools, model: model, editingEnabled: imageCapabilities?.enabled == true,
                                               discoveryFailed: imageDiscoveryFailed, assistantBound: currentAssistantContextId != nil)
    }
    @Published var selectedModel: String = SettingsManager.preferredDefaultModel
    @Published private(set) var isChangingChatModel = false
    @Published private(set) var chatModelChangeError: String?
    @Published private var observedModel: ConversationModelSnapshot?
    private var awaitingModelEchoAfter: ConversationModelSnapshot?
    private var choseDraftModel = false

    var canChangeChatModel: Bool {
        isObservingChat && !isChangingChatModel && !isStartingRun && !isRecoveringRun
            && activeRunId == nil && pendingApproval == nil && isPersonalChat
    }
    @Published var isPlayingAudio: Bool = false
    @Published private(set) var readAloudMessageId: String?
    @Published private(set) var isPreparingReadAloud = false
    private var readAloudTask: Task<Void, Never>?
    private var readAloudGeneration = UUID()
    @Published var activeRunId: String?
    @Published private(set) var latestSubmittedRunId: String?
    private(set) var submittedCompanionConsent: UUID?
    @Published private(set) var cancellingRunId: String?
    @Published private(set) var settledRunStatuses: [String: RunStatus] = [:]
    @Published var isStartingRun: Bool = false
    @Published private(set) var executionPause: RunExecutionPause?
    @Published var reasoningText: String = ""
    @Published private(set) var pendingApproval: PendingRunApproval?
    @Published private(set) var approvalDecisionInFlight: RunApprovalDecisionInFlight?
    @Published private(set) var recoveryRunId: String?
    @Published private(set) var isRecoveringRun = false
    // Initial presentation waits for the snapshot, not the lifetime of its stream.
    @Published private(set) var isRestoringInitialRun = false
    @Published private(set) var latestLoadedPersistedSequence: Int?
    @Published private(set) var transcript = MessagePageWindow()
    @Published private var loadingAnchor: MessagePageAnchor?
    var loadingPage: Bool { loadingAnchor != nil }
    // A historical page can be far from the live end. Never append a new turn
    // beside it, even while a request for an older page is still in flight.
    var canReplyInTranscript: Bool {
        !browsingHistory && (loadingAnchor == nil || loadingAnchor == .latest)
    }

    @Published private(set) var browsingHistory = false
    private var messagePaging: Bool?
    private var requestedMessageID: String?
    private var scopedAnchor: MessagePageAnchor?
    private var pageRequest = UUID()
    private var transcriptTask: Task<Void, Never>?
    private var refreshAfterLatest = false
    private var localTriggerID: String?
    var atLatest: Bool { transcript.isEmpty || transcript.atLatest }
    @Published private(set) var draftAssistant: Assistant?
    @Published private(set) var activeAssistant: Assistant?
    @Published private(set) var assistantCatalog: [Assistant] = []

    private var showIntermediateMessages = true
    private var showReasoningText = true
    private var showToolInvocations = true
    private var realtimeAssistantPlaceholderId: String?
    private var realtimeTurnStartIndex: Int?
    private var realtimeUserTranscriptItemIds = Set<String>()
    
    private var chatId: String?
    private var hasLoadedInitialState = false
    let runExperience = RunExperience()
    private var runsService: (any RunServing)?
    private var runTask: Task<Void, Never>?
    private var pendingApprovalObservationTask: Task<Void, Never>?
    private var approvalRefreshDelay: (@Sendable () async throws -> Void)? = {
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }
    private var runGeneration = UUID()
    private var viewGeneration = UUID()
    private var isObservingChat = true
    private var approvalState = RunApprovalDecisionState()
    private var approvalRecoveryNotice: (runId: String, approvalRequestId: String)?
    private var submittedApprovalId: String?
    private let runStatePrefix = AppConfig.accountStoragePrefix
    private let runStateDefaults: UserDefaults?
    private var authService: AuthService?
    private var speechService: SpeechService?
    private var conversationService: ConversationsClient?
    private var messageService: MessageService?
    private var assistantService: AssistantService?
    var audioService = AudioService.shared
    private var lastResolvedAssistantId: String?
    @Published private var resolvingAssistantId: String?
    private var pendingConversationAssistantId: String?
    private var initialPendingRunId: String?
        
    private var computers: ComputersService?
    @Published var selectedComputer: ExecutionComputer?
    private var lastComputerName: String?
    private var effectiveComputerId: String? { computerId ?? accountDefaultComputerId }
    var computerName: String? {
        guard effectiveComputerId != nil else { return nil }
        return selectedComputer?.name ?? lastComputerName ?? "Selected Computer"
    }
    var computerSelectionIssue: ComputerSelectionIssue? {
        guard effectiveComputerId != nil, selectedComputer?.selectable != true else { return nil }
        return ComputerSelectionIssue(computer: selectedComputer)
    }
    @Published var computerId: String?
    private var accountDefaultComputerId: String?
    private(set) var selectionRevision = UUID()

    func updateComputerSelection(_ choice: String?, inventory: ComputerInventory) {
        selectionRevision = UUID()
        let nextId = choice ?? inventory.defaultComputerId
        lastComputerName = nextId == effectiveComputerId ? computerName : nil
        computerId = choice
        accountDefaultComputerId = inventory.defaultComputerId
        selectedComputer = inventory.computers.first { $0.id == nextId }
    }

    func applyComputerInventory(_ inventory: ComputerInventory) {
        let keepSelection = needsComputerPreferenceSave || retainedWorkspaceId != nil
        updateComputerSelection(keepSelection ? computerId : inventory.conversationComputerId, inventory: inventory)
    }

    func refreshComputerSelection() async {
        guard let computers else { return }
        let revision = UUID()
        selectionRevision = revision
        let conversation = currentChatId
        do {
            let result = try await computers.inventory(conversation: conversation)
            try computers.checkAuthority()
            guard currentChatId == conversation, selectionRevision == revision else { return }
            applyComputerInventory(result)
        } catch {
            // Servers without Computers continue to handle ordinary chat requests.
        }
    }

    var retainedWorkspaceId: String?
    var needsComputerPreferenceSave = false

    var currentChatId: String? {
        return chatId
    }

    var hasLivePendingAssistantMessage: Bool {
        messages.contains { !$0.isUser && $0.isPending && !$0.isRealtime }
    }

    var runRecoveryLabel: String {
        guard let recoveryRunId,
              let receipt = approvalState.receipts(for: recoveryRunId).last else { return "Run state unavailable" }
        return receipt.toolStatus == "approved" ? "Approved" : "Rejected"
    }

    func decisionInFlight(for approvalRequestId: String?) -> RunApprovalDecisionInFlight? {
        guard let approvalRequestId, approvalRequestId == submittedApprovalId else { return nil }
        return approvalDecisionInFlight
    }
    
    init(services: ServiceBundle, id: String?, pendingRunId: String? = nil) {
        runStateDefaults = runStatePrefix == nil ? nil : .standard
        self.chatId = id
        self.initialPendingRunId = pendingRunId
        
        self.computers = services.computers
        self.runsService = services.runsService
        self.authService = services.authService
        self.speechService = services.speechService
        self.conversationService = services.conversationService
        self.messageService = services.messageService
        self.assistantService = services.assistantService
        self.imageModelService = services.modelService
        self.imageMediaService = services.mediaLibraryService
        self.modelPreferences = services.mediaLibraryService.modelPreferences
        self.uploadMedia = { [media = services.mediaLibraryService] upload, partBytes, progress in
            try await media.uploadMedia(upload, partBytes: partBytes, progress: progress).id
        }
        self.uploadVideo = { [media = services.mediaLibraryService] upload in
            try await media.uploadVideo(upload).id
        }
        self.imageToolService = services.toolService
        
        // Observe changes in the audioService's isPlaying property
        self.audioService.$isPlaying
            .receive(on: RunLoop.main)
            .assign(to: &$isPlayingAudio)
    }

    init(runsService: any RunServing, id: String?, pendingRunId: String? = nil, runStateDefaults: UserDefaults? = nil,
         conversations: ConversationsClient? = nil, chatModels: [Model] = [],
         uploadMedia: UploadMedia? = nil,
         uploadVideo: (@Sendable (PreparedVideoUpload) async throws -> String)? = nil,
         approvalRefreshDelay: (@Sendable () async throws -> Void)? = nil) {
        self.runsService = runsService
        self.conversationService = conversations
        self.uploadMedia = uploadMedia
        self.uploadVideo = uploadVideo
        self.messageService = conversations
        self.imageChatModels = chatModels.map(IdentifiableModel.init(model:))
        self.chatId = id
        self.initialPendingRunId = pendingRunId
        self.runStateDefaults = runStatePrefix == nil ? nil : runStateDefaults
        self.approvalRefreshDelay = approvalRefreshDelay
    }

    /// Fresh launches and uncertain policy writes are resolved from canonical resources.
    func refreshDelegationPolicy() async {
        delegationPolicyReady = false
        delegationPolicyError = nil
        let expected = viewGeneration
        let expectedChat = chatId
        let assistantId = draftAssistant?.id
        do {
            if let id = expectedChat {
                guard let conversationService else { throw NetworkError.invalidResponse }
                let chat = try await conversationService.fetchChat(chatId: id)
                var policy = chat.delegation
                if policy == nil, let assistantId = chat.assistantId {
                    guard let assistantService else { throw NetworkError.invalidResponse }
                    let assistant = try await assistantService.getAssistant(id: assistantId)
                    guard assistant.id == assistantId else { throw NetworkError.invalidResponse }
                    policy = assistant.delegation
                }
                guard expected == viewGeneration, chatId == expectedChat else { return }
                observeConversationModel(.init(chat))
                resolvedDelegation = policy
                DelegationWriteState.clear(chatId: id)
            } else if expectedChat == nil, let assistantId {
                guard let assistantService else { throw NetworkError.invalidResponse }
                let fresh = try await assistantService.getAssistant(id: assistantId)
                guard expected == viewGeneration, chatId == nil, draftAssistant?.id == assistantId, fresh.id == assistantId else { return }
                draftAssistant = fresh
                activeAssistant = fresh
            }
            guard expected == viewGeneration, chatId == expectedChat else { return }
            delegationPolicyReady = true
        } catch {
            if expected == viewGeneration {
                delegationPolicyError = "The assistant or chat setting could not be verified. Refresh it before sending."
            }
        }
    }

    func resumeChatObservation() {
        isObservingChat = true
    }

    func suspendChatObservation() {
        isObservingChat = false
        pageRequest = UUID()
        transcriptTask?.cancel()
        refreshAfterLatest = false
        loadingAnchor = nil
        isLoading = false
        submittedCompanionConsent = nil
        isChangingChatModel = false
        cancellingRunId = nil
        viewGeneration = UUID()
        runGeneration = UUID()
        runTask?.cancel()
        runTask = nil
        pendingApprovalObservationTask?.cancel()
        pendingApprovalObservationTask = nil
        approvalDecisionInFlight = nil
        submittedApprovalId = nil
        recoveryRunId = nil
        executionPause = nil
        isRecoveringRun = false
        isRestoringInitialRun = false
        pendingApproval = nil
        isStartingRun = false
        uploadTask?.cancel()
        uploadTask = nil
        mediaUpload = nil
        hasLoadedInitialState = false
        for index in messages.indices where !messages[index].isRealtime {
            messages[index].isPending = false
            messages[index].pendingApproval = nil
        }
    }

    private func beginRunObservation() -> UUID {
        runTask?.cancel()
        pendingApprovalObservationTask?.cancel()
        pendingApprovalObservationTask = nil
        runGeneration = UUID()
        isRestoringInitialRun = false
        return runGeneration
    }

    private func acceptsRunUpdate(_ generation: UUID, conversationId: String) -> Bool {
        isObservingChat && generation == runGeneration && chatId == conversationId && !Task.isCancelled
    }

    func setDraftAssistant(_ assistant: Assistant?) {
        guard chatId == nil else {
            draftAssistant = nil
            return
        }

        draftAssistant = assistant
        delegationPolicyReady = assistant == nil
        activeAssistant = assistant
        lastResolvedAssistantId = assistant?.id

        if let assistant {
            choseDraftModel = false
            selectedModel = assistant.model
        }
    }

    func clearDraftAssistant(defaultModel: String) {
        guard chatId == nil else {
            return
        }

        draftAssistant = nil
        activeAssistant = nil
        lastResolvedAssistantId = nil
        choseDraftModel = false
        selectedModel = defaultModel
        delegationPolicyReady = true
    }

    func loadAssistantCatalogIfNeeded(force: Bool = false) async {
        guard force || assistantCatalog.isEmpty else {
            return
        }

        guard let assistantService else {
            return
        }

        do {
            assistantCatalog = try await assistantService.getAssistants()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func syncAssistantContext(conversationAssistantId: String?) async {
        if let draftAssistant, chatId == nil {
            resolvingAssistantId = nil
            activeAssistant = draftAssistant
            lastResolvedAssistantId = draftAssistant.id
            return
        }

        guard let conversationAssistantId, !conversationAssistantId.isEmpty else {
            resolvingAssistantId = nil
            if let pendingConversationAssistantId,
               activeAssistant?.id == pendingConversationAssistantId || lastResolvedAssistantId == pendingConversationAssistantId {
                return
            }

            activeAssistant = nil
            lastResolvedAssistantId = nil
            return
        }

        pendingConversationAssistantId = nil

        if activeAssistant?.id == conversationAssistantId, lastResolvedAssistantId == conversationAssistantId {
            resolvingAssistantId = nil
            return
        }

        if let cachedAssistant = assistantCatalog.first(where: { $0.id == conversationAssistantId }) {
            activeAssistant = cachedAssistant
            lastResolvedAssistantId = cachedAssistant.id
            resolvingAssistantId = nil
            return
        }

        resolvingAssistantId = conversationAssistantId
        if activeAssistant?.id != conversationAssistantId {
            activeAssistant = nil
            lastResolvedAssistantId = nil
        }
        guard let assistantService else {
            return
        }

        do {
            let assistant = try await assistantService.getAssistant(id: conversationAssistantId)
            guard resolvingAssistantId == conversationAssistantId, assistant.id == conversationAssistantId else { return }
            activeAssistant = assistant
            lastResolvedAssistantId = assistant.id
            resolvingAssistantId = nil

            if let index = assistantCatalog.firstIndex(where: { $0.id == assistant.id }) {
                assistantCatalog[index] = assistant
            } else {
                assistantCatalog.insert(assistant, at: 0)
            }
        } catch {
            guard resolvingAssistantId == conversationAssistantId else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadIfNeeded(summary: Chat? = nil, around messageID: String? = nil, sourceAnchor: MessagePageAnchor? = nil) {
        guard !hasLoadedInitialState else {
            return
        }

        hasLoadedInitialState = true
        messagePaging = summary.map { $0.messagePagingSupported == true }
        scopedAnchor = sourceAnchor
        requestedMessageID = messageID
        browsingHistory = messageID != nil
        fetchMessages(showLoadingOverlay: true)
        recoverPendingRunIfNeeded(restoringInitialState: true)
    }

    func setShowIntermediateMessages(_ isEnabled: Bool) {
        showIntermediateMessages = isEnabled
    }

    func setShowReasoningText(_ isEnabled: Bool) {
        showReasoningText = isEnabled
    }

    func setShowToolInvocations(_ isEnabled: Bool) {
        showToolInvocations = isEnabled
    }

    func ensureConversationForRealtimeVoiceCall(
        instructions: String?,
        onLocalUserActivity: ((LocalConversationActivity) -> Void)? = nil
    ) async throws -> String {
        await refreshDelegationPolicy()
        guard delegationPolicyReady else { throw NetworkError.invalidResponse }
        if let chatId { return chatId }
        let newChat = try await conversationService?.createConversation(
            title: "Voice Call",
            model: selectedModel,
            instructions: instructions,
            assistantId: currentAssistantContextId,
            fresh: draftFresh, workUpdates: requestedWorkUpdates,
            delegation: currentAssistantContextId == nil ? draftDelegation : nil
        )

        guard let newChat else {
            throw NSError(domain: "ChatViewModel", code: 0, userInfo: [NSLocalizedDescriptionKey: "Unable to create a conversation for the voice call."])
        }

        chatId = newChat.id
        messagePaging = newChat.messagePagingSupported == true
        observeConversationModel(.init(newChat))
        resolvedDelegation = newChat.delegation ?? (currentAssistantContextId == nil ? draftDelegation : draftAssistant?.delegation)
        pendingConversationAssistantId = newChat.assistantId ?? currentAssistantContextId
        draftAssistant = nil
        emitLocalUserActivity(
            conversationId: newChat.id,
            title: newChat.title,
            createdAt: newChat.createdAt,
            onLocalUserActivity: onLocalUserActivity
        )
        return newChat.id
    }

    func handleRealtimeSpeechStarted() {
        guard isObservingChat else { return }
        realtimeTurnStartIndex = messages.count
        realtimeAssistantPlaceholderId = nil
    }

    func handleRealtimeUserTranscriptCompleted(_ transcript: String, itemId: String?) {
        guard isObservingChat else { return }
        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranscript.isEmpty else {
            return
        }

        if let itemId {
            guard !realtimeUserTranscriptItemIds.contains(itemId) else {
                return
            }

            realtimeUserTranscriptItemIds.insert(itemId)
        }

        let insertionIndex = min(realtimeTurnStartIndex ?? messages.count, messages.count)
        messages.insert(ChatMessage(message: trimmedTranscript, isUser: true, isRealtime: true), at: insertionIndex)
        realtimeTurnStartIndex = nil
    }

    func handleRealtimeAssistantTextDelta(_ delta: String, contentItemId: String?) {
        guard isObservingChat else { return }
        let placeholderId = ensureRealtimeAssistantPlaceholder()
        updateMessage(id: placeholderId) { message in
            message.upsertTextDelta(delta, contentItemId: contentItemId ?? "gaia_realtime_text_1")
            message.isPending = true
        }
    }

    func handleRealtimeIntermediateTextDelta(_ delta: String, contentItemId: String?) {
        guard isObservingChat else { return }
        guard showIntermediateMessages || contentItemId?.hasPrefix("subagent_update_") == true else {
            return
        }

        let placeholderId = ensureRealtimeAssistantPlaceholder()
        let resolvedContentItemId = contentItemId ?? "gaia_realtime_intermediate_1"
        updateMessage(id: placeholderId) { message in
            if let index = message.content.firstIndex(where: { $0.type == "intermediate_text" && $0.contentItemId == resolvedContentItemId }) {
                message.content[index].text = (message.content[index].text ?? "") + delta
            } else {
                message.upsertContentItem(MessageContentItem(type: "intermediate_text", text: delta, url: nil, contentItemId: resolvedContentItemId))
            }
            message.isPending = true
        }
    }

    func handleRealtimeIntermediateCompleted(_ contentItems: [MessageContentItem]) {
        guard isObservingChat else { return }
        let displayItems = contentItems.filter {
            ($0.type == "intermediate_text" || $0.type == "text") &&
                (showIntermediateMessages || $0.contentItemId?.hasPrefix("subagent_update_") == true)
        }
        guard !displayItems.isEmpty else { return }
        let placeholderId = ensureRealtimeAssistantPlaceholder()
        updateMessage(id: placeholderId) { message in
            for item in displayItems where item.text?.isEmpty == false {
                var nextItem = item
                if nextItem.type == "text" {
                    nextItem.type = "intermediate_text"
                }
                message.upsertContentItem(nextItem)
            }
            message.isPending = true
        }
    }

    func handleRealtimeToolInvocationUpdated(_ item: MessageContentItem) {
        guard isObservingChat else { return }
        guard item.type == "tool_invocation" else {
            return
        }

        if ChatMessage.reconcileToolInvocation(item, in: &messages, isRealtime: true) { return }

        let placeholderId = ensureRealtimeAssistantPlaceholder()
        updateMessage(id: placeholderId) { message in
            message.upsertContentItem(item)
            message.isPending = true
        }
    }

    func handleRealtimeMessageCompleted(messageId: String?, contentItems: [MessageContentItem]) {
        guard isObservingChat else { return }
        defer { reconcileToolInvocations() }
        let placeholderId = ensureRealtimeAssistantPlaceholder()
        let displayContent = filteredDisplayContent(contentItems)

        updateMessage(id: placeholderId) { message in
            Self.bindRealtimeSavedMessage(messageId, to: &message)
            if !displayContent.isEmpty {
                message.content = Self.mergeCompletedContent(
                    existingContent: message.content,
                    nextContent: displayContent
                )
            }
            message.streamingReasoningText = ""
            message.isPending = false
            message.pendingApproval = nil
        }

        realtimeAssistantPlaceholderId = nil
    }

    func handleSavedMessageSources(messageId: String?, webSources: MessageWebSources?) {
        guard isObservingChat, let messageId, let webSources,
              let index = messages.firstIndex(where: { !$0.isUser && ($0.backendMessageId ?? $0.id) == messageId }) else { return }

        messages[index].webSources = webSources
    }

    private static func bindRealtimeSavedMessage(_ messageId: String?, to message: inout ChatMessage) {
        message.webSources = MessageWebSources.matchingSnapshot(
            incoming: nil, incomingMessageId: messageId,
            retained: message.webSources, retainedMessageId: message.backendMessageId ?? message.id
        )
        message.conversationSources = ConversationSource.matchingSnapshot(
            incoming: nil, incomingMessageId: messageId ?? message.backendMessageId,
            retained: message.conversationSources, retainedMessageId: message.backendMessageId)
        message.backendMessageId = messageId ?? message.backendMessageId
    }

    func handleSavedConversationSources(messageId: String?, sources: [ConversationSource]?) {
        guard isObservingChat, let messageId, let sources, let index = messages.firstIndex(where: {
            !$0.isUser && $0.backendMessageId == messageId
        }) else { return }
        messages[index].conversationSources = sources
    }

    func resetRealtimeSessionState() {
        realtimeAssistantPlaceholderId = nil
        realtimeTurnStartIndex = nil
        realtimeUserTranscriptItemIds.removeAll()
    }

    func registerRealtimeMessageItem(role: String, metadata: RealtimeTimelineMetadata) {
        guard isObservingChat else { return }
        guard metadata.hasTimelineIdentity else {
            return
        }

        guard let resolvedRole = resolvedRealtimeRole(role: role, metadata: metadata) else {
            return
        }

        let isUserMessage = resolvedRole == "user"
        if let existingIndex = realtimeMessageIndex(for: metadata, isUser: isUserMessage) {
            applyRealtimeMetadata(metadata, to: &messages[existingIndex])
            return
        }

        var message = ChatMessage(
            id: realtimeMessageId(for: metadata, isUser: isUserMessage),
            message: "",
            isUser: isUserMessage,
            content: [MessageContentItem(type: "text", text: "", url: nil, contentItemId: metadata.contentItemId)],
            isPending: !isUserMessage,
            isRealtime: true,
            realtime: metadata.messageRealtime,
            realtimePreviousEntryId: metadata.previousEntryId,
            realtimeEntryIndex: metadata.entryIndex,
            realtimePreviousItemId: metadata.previousItemId,
            realtimeReceivedSequence: metadata.receivedSequence,
            realtimeDisplayMessageId: metadata.displayMessageId,
            realtimeInteractionUserItemId: metadata.interactionUserItemId
        )
        applyRealtimeMetadata(metadata, to: &message)
        insertRealtimeMessage(message, metadata: metadata)
    }

    func handleCanonicalRealtimeMessageDelta(
        text: String,
        role: String,
        contentType: String,
        metadata: RealtimeTimelineMetadata
    ) {
        guard isObservingChat else { return }
        guard metadata.hasTimelineIdentity else {
            return
        }

        guard let resolvedRole = resolvedRealtimeRole(role: role, metadata: metadata) else {
            return
        }

        if resolvedRole == "user" {
            upsertRealtimeUserMessage(text: text, metadata: metadata)
            return
        }

        guard resolvedRole == "assistant" else {
            return
        }

        let resolvedContentType = contentType == "intermediate_text" ? "intermediate_text" : "text"
        if resolvedContentType == "intermediate_text", !showIntermediateMessages, metadata.contentItemId?.hasPrefix("subagent_update_") != true {
            return
        }

        upsertRealtimeAssistantText(text: text, contentType: resolvedContentType, metadata: metadata)
    }

    func handleCanonicalRealtimeContentItemUpdated(
        role: String,
        text: String?,
        contentItem: MessageContentItem?,
        metadata: RealtimeTimelineMetadata
    ) {
        guard isObservingChat else { return }
        guard metadata.hasTimelineIdentity else {
            return
        }

        guard let resolvedRole = resolvedRealtimeRole(role: role, metadata: metadata) else {
            return
        }

        if resolvedRole == "user", let text {
            upsertRealtimeUserMessage(text: text, metadata: metadata)
            return
        }

        guard resolvedRole == "assistant" || resolvedRole == "tool" else {
            return
        }

        guard var contentItem else {
            return
        }

        if contentItem.contentItemId == nil {
            contentItem.contentItemId = metadata.contentItemId
        }

        guard shouldDisplayRealtimeContentItem(contentItem) else {
            return
        }

        if settleSupersededApprovalContentItem(contentItem, sessionId: metadata.sessionId) {
            return
        }

        let index = realtimeMessageIndex(for: metadata, isUser: false)
            ?? assistantContentItemOwnerIndex(for: contentItem, sessionId: metadata.sessionId)
            ?? mergeableAssistantContinuationIndex(for: metadata)
            ?? insertRealtimeAssistantMessageIndex(metadata: metadata)
        applyRealtimeMetadata(metadata, to: &messages[index])
        messages[index].upsertContentItem(contentItem)
        messages[index].isPending = true
        messages[index].pendingApproval = nil
    }

    func handleCanonicalRealtimeMessageCompleted(
        role: String,
        messageId: String?,
        sequence: Int? = nil,
        contentItems: [MessageContentItem],
        metadata: RealtimeTimelineMetadata
    ) {
        guard isObservingChat else { return }
        guard metadata.hasTimelineIdentity else {
            return
        }

        guard let resolvedRole = resolvedRealtimeRole(role: role, metadata: metadata) else {
            return
        }

        if resolvedRole == "user" {
            let text = contentItems.filter { $0.type == "text" }.compactMap(\.text).joined(separator: "\n")
            upsertRealtimeUserMessage(text: text, metadata: metadata, messageId: messageId, sequence: sequence)
            return
        }

        guard resolvedRole == "assistant" else {
            return
        }

        let displayContent = settleSupersededApprovalContent(filteredDisplayContent(contentItems), sessionId: metadata.sessionId)
        let index = durableAssistantMessageIndex(messageId: messageId)
            ?? realtimeMessageIndex(for: metadata, isUser: false)
            ?? insertRealtimeAssistantMessageIndex(metadata: metadata, messageId: messageId)
        applyRealtimeMetadata(metadata, to: &messages[index])
        Self.bindRealtimeSavedMessage(messageId, to: &messages[index])
        messages[index].sequence = sequence ?? messages[index].sequence
        if !displayContent.isEmpty {
            messages[index].content = Self.mergeCompletedContent(
                existingContent: messages[index].content,
                nextContent: displayContent
            )
        }
        messages[index].streamingReasoningText = ""
        messages[index].isPending = false
        messages[index].pendingApproval = nil
        removeDuplicateRealtimeStreamingAssistants(representedBy: messages[index], preserving: index)
    }

    func handleRealtimeItemInterrupted(metadata: RealtimeTimelineMetadata) {
        guard isObservingChat else { return }
        guard let index = realtimeMessageIndex(for: metadata, isUser: nil) else {
            return
        }

        if !messages[index].isUser && !hasVisibleContent(messages[index]) {
            messages.remove(at: index)
            return
        }

        messages[index].isPending = false
        messages[index].pendingApproval = nil
    }

    func removeRealtimeMessageItem(metadata: RealtimeTimelineMetadata) {
        guard isObservingChat else { return }
        guard metadata.entryId != nil || metadata.timelineItemId != nil else {
            return
        }

        messages.removeAll { message in
            if let entryId = metadata.entryId,
               message.realtime?.source?.entryId == entryId {
                return true
            }

            if let timelineItemId = metadata.timelineItemId,
               message.realtime?.source?.timelineItemId == timelineItemId {
                return true
            }

            return false
        }
    }

    func refreshPendingRunStateIfNeeded() {
        guard isObservingChat, approvalDecisionInFlight == nil, runTask == nil else { return }
        recoverPendingRunIfNeeded()
    }
    
    func fetchMessages(showLoadingOverlay: Bool = false) {
        guard let chatId, isObservingChat, showLoadingOverlay || beginLatestRefresh() else { return }
        let anchor = scopedAnchor ?? requestedMessageID.map(MessagePageAnchor.around) ?? .latest
        transcriptTask?.cancel()
        if showLoadingOverlay { isLoading = true }
        transcriptTask = Task {
            _ = await loadPage(anchor, chatId: chatId)
        }
    }

    private func beginLatestRefresh() -> Bool {
        // Another device or a call may have completed after the server took the
        // current snapshot. Coalesce these events without disturbing history.
        if loadingAnchor == .latest { refreshAfterLatest = true }
        return !loadingPage && !browsingHistory
    }

    func loadAdjacentPage(older: Bool) async -> Bool {
        guard let chatId, !loadingPage, let cursor = older ? transcript.olderCursor : transcript.newerCursor else {
            return false
        }
        return await loadPage(older ? .before(cursor) : .after(cursor), chatId: chatId)
    }

    func jumpToLatest() async -> Bool {
        guard let chatId, !loadingPage else { return false }
        return await loadPage(.latest, chatId: chatId)
    }

    private func loadPage(_ anchor: MessagePageAnchor, chatId id: String) async -> Bool {
        guard isObservingChat, let messageService, id == chatId else { return false }
        let request = UUID()
        pageRequest = request
        loadingAnchor = anchor
        let generation = viewGeneration
        func current() -> Bool {
            isObservingChat && generation == viewGeneration && pageRequest == request && id == chatId && !Task.isCancelled
        }
        defer {
            if pageRequest == request {
                isLoading = false
                loadingAnchor = nil
                let refresh = refreshAfterLatest
                refreshAfterLatest = false
                if refresh && current() && !browsingHistory {
                    fetchMessages()
                }
            }
        }

        do {
            if messagePaging == nil {
                // Notification and deep-link entry may precede the first summary snapshot.
                let detail = try await messageService.fetchChat(chatId: id)
                guard current(), detail.id == id else { return false }
                messagePaging = detail.messagePagingSupported == true
            }

            var records: [Message]?
            var next = transcript
            if messagePaging == true {
                do {
                    let page = try await messageService.fetchMessagePage(chatId: id, anchor: anchor, includeIntermediate: true)
                    guard current() else { return false }
                    try next.apply(page, for: anchor)
                    records = next.messages
                } catch let failure as NetworkError {
                    guard current() else { return false }
                    switch failure {
                    case .apiError(409, _, _), .httpError(409, _):
                        // A late voice insert or edit invalidated this snapshot. Recenter once
                        // on a stable persisted boundary, never on a Run or event sequence.
                        let stableID: String?
                        switch anchor {
                        case .before: stableID = transcript.messages.first?.id
                        case .after: stableID = transcript.messages.last?.id
                        default: throw failure
                        }
                        guard let stableID else { throw failure }
                        let replacement = MessagePageAnchor.around(stableID)
                        let page = try await messageService.fetchMessagePage(chatId: id, anchor: replacement,
                                                                             includeIntermediate: true)
                        guard current() else { return false }
                        try next.apply(page, for: replacement)
                        records = next.messages
                    case .httpError(405, _), .apiError(405, _, _), .httpError(404, _), .apiError(404, _, _):
                        if case .source = anchor { throw failure }
                        // A missing anchor, lost access, or generic 404 is not evidence of an old deployment.
                        let detail = try await messageService.fetchChat(chatId: id)
                        guard current(), detail.id == id, detail.messagePagingSupported != true else { throw failure }
                        messagePaging = false
                        next = MessagePageWindow()
                    default: throw failure
                    }
                }
            }
            if records == nil {
                if case .source = anchor { throw NetworkError.invalidResponse }
                records = try await messageService.fetchMessages(chatId: id, includeIntermediate: true)
            }
            guard current(), let records else { return false }

            transcript = next
            browsingHistory = anchor != .latest
            if anchor == .latest { requestedMessageID = nil; scopedAnchor = nil }
            messages = mergedMessagesPreservingLiveState(records.map { ChatMessage(apiMessage: $0) })
            latestLoadedPersistedSequence = records.compactMap(\.sequence).max()
            return true
        } catch {
            guard current() else { return false }
            let missingReference = requestedMessageID != nil
            if let failure = error as? NetworkError {
                switch failure {
                case .httpError(401, _), .httpError(403, _), .httpError(404, _), .apiError(401, _, _),
                     .apiError(403, _, _), .apiError(404, _, _):
                    clearTranscript()
                default: break
                }
            }
            errorMessage = missingReference ? String(localized: "Source unavailable") : error.localizedDescription
            return false
        }
    }

    func clearTranscript() {
        suspendChatObservation()
        transcript = MessagePageWindow()
        messages = []
        latestLoadedPersistedSequence = nil
        scopedAnchor = nil
        requestedMessageID = nil
        messagePaging = nil
    }

    func sendMessage(
        draftText: String,
        instructions: String?,
        settings: SettingsManager,
        companionConsent: UUID? = nil,
        answerScope: @escaping () -> String? = { nil },
        requestedAccount: String? = nil,
        onConsumeDraft: (() -> Void)? = nil,
        onLocalUserActivity: ((LocalConversationActivity) -> Void)? = nil
    ) {
        guard isObservingChat, canReplyInTranscript, !isStartingRun, !isRecoveringRun, !isChangingChatModel,
              activeRunId == nil, pendingApproval == nil else { return }
        guard !isImportingMedia else { return }
        let normalizedDraftText = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draftText

        guard !normalizedDraftText.isEmpty || !selectedImages.isEmpty || !savedImageReferences.isEmpty || !mediaAttachments.isEmpty else { return }
        if let mediaIssue { errorMessage = mediaIssue; return }
        guard savedImageReferences.count <= savedImageLimit else { errorMessage = "Remove extra saved images before sending."; return }
        let selection = paintedDraft?.selection
        guard let attached = preparePhotos() else { return }
        let clips = mediaAttachments
        let clipIDs = clips.map(\.id)
        let videoOptions = videoOptionsForRun
        let limits = attachmentLimits
        let audioOptions = audioReview?.options
        let useFastMode = fastMode
        let authority = OAuthCredentialState.shared.currentAuthority
        if let selection {
            guard !normalizedDraftText.isEmpty,
                  savedImageReferences.first?.mediaId == selection.maskSourceMediaId,
                  paintedEditors(settings: settings).contains(where: { $0.id == selection.model }) else {
                errorMessage = "Describe the edit and choose a compatible image editor, or clear the painted selection."
                return
            }
        }
        guard delegationPolicyReady, chatId.map({ !DelegationWriteState.isPending(chatId: $0) }) ?? true else {
            delegationPolicyReady = false
            delegationPolicyError = "Recover the current subagent setting before sending."
            return
        }
        
        guard computerSelectionIssue == nil else { return }
        let explicitComputerId = computerId
        let runComputerId = effectiveComputerId
        let runWorkspaceId = retainedWorkspaceId
        let runModel = selectedModel
        var runTools = currentAssistantContextId == nil ? imageSafeTools(settings.selectedToolNames) : []
        if allowsChatCode { runTools += codeTools.enabled(for: authority) }
        let interactiveAccount = answerScope()
        let mode = settings.answerMode(for: interactiveAccount)
        let requested = mode == .onRequest && interactiveAccount != nil && requestedAccount == interactiveAccount
        let interactive = supportsInteractiveAnswers && (mode == .automatic || requested)
        if interactive { runTools.append("present_ui") }
        let userMessage = normalizedDraftText
        let imagesToProcess = selectedImages
        let savedImages = savedImageReferences
        let initialChatID = chatId
        let waitForReceipt = selection != nil || !clipIDs.isEmpty || (interactive && requested)
        let title = userMessage.isEmpty ? (clips.first?.kind.title ?? "Image attachment") : Self.initialTitle(userMessage)
        submittedCompanionConsent = nil
        isStartingRun = true
        reasoningText = ""
        
        var chatMessage = ChatMessage(message: userMessage, isUser: true, images: imagesToProcess)
        var localContent = savedImages.map(\.messageContent)
        if let selection { localContent[0].editSelection = SentImageSelection(maskMediaId: selection.maskMediaId) }
        chatMessage.content.append(contentsOf: localContent)
        localTriggerID = chatMessage.id
        if clipIDs.isEmpty { messages.append(chatMessage) }
        
        if !waitForReceipt {
            selectedImages.removeAll()
            savedImageReferences.removeAll()
            if let chatId {
                emitLocalUserActivity(conversationId: chatId, title: title, createdAt: nil, onLocalUserActivity: onLocalUserActivity)
            }
            onConsumeDraft?()
        }
        
        let generation = beginRunObservation()
        runTask = Task {
            var acceptedRun: CreateRunResponse?
            let placeholderId = UUID().uuidString
            defer {
                if generation == runGeneration { runTask = nil }
                if waitForReceipt && acceptedRun == nil {
                    messages.removeAll { $0.id == chatMessage.id || $0.id == placeholderId }
                }
            }
            do {
                var localConversationTitle = title
                var localConversationCreatedAt: String?
                let selectedAssistant = draftAssistant
                // Keep a cancelled first upload in the composer without creating an empty conversation.
                let media = try await prepareRunMedia(
                    clipIDs, limits: limits,
                    generation: generation, conversationID: initialChatID, authority: authority
                )
                guard isObservingChat, generation == runGeneration, !Task.isCancelled else { return }

                if let selectedAssistant {
                    activeAssistant = selectedAssistant
                    lastResolvedAssistantId = selectedAssistant.id
                    pendingConversationAssistantId = selectedAssistant.id

                    if assistantCatalog.contains(where: { $0.id == selectedAssistant.id }) == false {
                        assistantCatalog.insert(selectedAssistant, at: 0)
                    }
                }

                if chatId == nil {
                    let title = localConversationTitle
                    let newChat = try await conversationService?.createConversation(
                        title: title,
                        model: runModel,
                        instructions: instructions,
                        assistantId: selectedAssistant?.id,
                        fresh: draftFresh, workUpdates: requestedWorkUpdates,
                        delegation: selectedAssistant == nil ? draftDelegation : nil
                    )
                    guard isObservingChat, generation == runGeneration, !Task.isCancelled else { return }
                    localConversationTitle = newChat?.title ?? title
                    localConversationCreatedAt = newChat?.createdAt
                    self.chatId = newChat?.id
                    self.messagePaging = newChat?.messagePagingSupported == true
                    if let newChat { observeConversationModel(.init(newChat)) }
                    self.resolvedDelegation = newChat?.delegation
                        ?? (selectedAssistant == nil ? draftDelegation : selectedAssistant?.delegation)
                    self.pendingConversationAssistantId = newChat?.assistantId ?? selectedAssistant?.id
                    self.draftAssistant = nil
                }
                
                guard let chatId = chatId else {
                    self.errorMessage = "No chat ID available"
                    self.isStartingRun = false
                    return
                }

                if initialChatID == nil && !waitForReceipt {
                    emitLocalUserActivity(
                        conversationId: chatId,
                        title: localConversationTitle,
                        createdAt: localConversationCreatedAt,
                        onLocalUserActivity: onLocalUserActivity
                    )
                }

                if needsComputerPreferenceSave {
                    try await computers?.preference(explicitComputerId, conversation: chatId)
                    guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                    // Ignore inventory requests started before the preference write completed.
                    selectionRevision = UUID()
                    needsComputerPreferenceSave = false
                }
                if let selection {
                    guard let imageMediaService else { throw NetworkError.invalidResponse }
                    let latest = try await imageMediaService.editingCapabilities()
                    guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                    imageCapabilities = latest
                    guard paintedDraft?.selection == selection,
                          savedImageReferences == savedImages, selectedImages.elementsEqual(imagesToProcess, by: { $0 === $1 }),
                          paintedEditors(settings: settings, inputCount: savedImages.count + attached.count)
                            .contains(where: { $0.id == selection.model }) else {
                        throw NSError(domain: "GAIAPaintedEdits", code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "The selected images or available editors changed. Review your draft and try again."])
                    }
                }
                guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                if !clipIDs.isEmpty {
                    guard selectedModel == runModel, mediaAttachments.map(\.id) == clipIDs,
                          OAuthCredentialState.shared.currentAuthority == authority else {
                        isStartingRun = false
                        errorMessage = "The model or attachments changed. Review your draft and try again."
                        return
                    }
                    chatMessage.content += mediaAttachments.map(\.localContent)
                    messages.append(chatMessage)
                }
                messages.append(ChatMessage(id: placeholderId, message: "", isUser: false, content: [], isPending: true))
                let saved = savedImages.map(\.runContent)
                var stream = makeRunStreamHandlers(placeholderId: placeholderId, conversationId: chatId,
                                                   triggerLocalID: chatMessage.id, companionConsent: companionConsent)
                if waitForReceipt {
                    let handleCreated = stream.handlers.onRunCreated
                    let needsMediaIDs = media.contains { $0.mediaId == nil }
                    stream.handlers.onRunCreated = { [weak self] receipt in
                        guard acceptedRun == nil else { return }
                        await handleCreated?(receipt)
                        guard let self, self.acceptsRunUpdate(generation, conversationId: receipt.conversationId) else { return }
                        acceptedRun = receipt
                        // A changed paint selection must not carry a one-reply opt-in to the next send.
                        defer { onConsumeDraft?() }
                        if !clipIDs.isEmpty {
                            if needsMediaIDs { self.loadSentMediaMessage(localID: chatMessage.id, receipt: receipt) }
                            self.mediaAttachments.removeAll { clipIDs.contains($0.id) }
                        }
                        self.emitLocalUserActivity(conversationId: chatId, title: localConversationTitle,
                                                   createdAt: localConversationCreatedAt, onLocalUserActivity: onLocalUserActivity)
                        if let selection {
                            guard self.paintedDraft?.selection == selection else { return }
                            self.paintedDraft = nil
                        }
                        self.selectedImages.removeAll { item in imagesToProcess.contains { $0 === item } }
                        savedImages.forEach(self.removeSavedImage)
                    }
                }

                if interactive && (authority != OAuthCredentialState.shared.currentAuthority
                    || interactiveAccount != answerScope() || settings.answerMode(for: interactiveAccount) != mode
                    || selectedModel != runModel || !supportsInteractiveAnswers) {
                    runTools.removeAll { $0 == "present_ui" }
                }
                let allowedCode = allowsChatCode ? codeTools.enabled(for: OAuthCredentialState.shared.currentAuthority) : []
                runTools.removeAll { ChatCodeTools.names.contains($0) && !allowedCode.contains($0) }
                runExperience.beginSend()
                let streamResponse = try await runsService?.sendMessageWithRunStream(
                    message: userMessage,
                    conversationId: chatId,
                    options: SendRunChatMessageOptions(
                        model: runModel,
                        images: (selection == nil ? attached + saved : saved + attached) + media,
                        instructions: instructions,
                        tools: ActivityCallPolicy.selected(runTools, fresh: observedModel?.id == chatId ? observedModel?.fresh : nil) ?? [],
                        providerStreamingEnabled: settings.providerStreamingEnabled,
                        computerId: runComputerId,
                        workspaceIds: runWorkspaceId.map { [$0] },
                        imageEditSelection: selection,
                        videoUnderstanding: videoOptions,
                        audioUnderstanding: audioOptions,
                        fastMode: useFastMode
                    ),
                    handlers: stream.handlers
                )

                guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                if let streamResponse {
                    retainedWorkspaceId = nil
                    handleStreamCompletion(streamResponse, placeholderId: stream.currentPlaceholder(), conversationId: chatId)
                    if let acceptedRun, streamResponse.finalStatus == .completed, media.contains(where: { $0.mediaId == nil }),
                       messages.contains(where: { $0.id == chatMessage.id }) {
                        // Retry inline media lookup without letting stale history replace the streamed answer.
                        loadSentMediaMessage(localID: chatMessage.id, receipt: acceptedRun)
                    }
                } else {
                    runExperience.clear()
                }

            } catch {
                guard isObservingChat, generation == runGeneration, !Task.isCancelled else { return }
                runExperience.clear()
                self.isStartingRun = false
                if error is CancellationError && pausedUploadID != nil { return }
                self.errorMessage = error.localizedDescription
                if waitForReceipt && acceptedRun == nil { return }
                print("Error sending message: \(error.localizedDescription)")
                if let lastAssistantIndex = self.messages.lastIndex(where: { !$0.isUser }) {
                    self.messages[lastAssistantIndex].isPending = false
                }
            }
            
        }
    }

    func cancelActiveRun() {
        guard isObservingChat, let chatId, let activeRunId, let runsService else {
            return
        }

        let wasPaused = executionPause?.runId == activeRunId
        if wasPaused && cancellingRunId == activeRunId { return }
        cancellingRunId = activeRunId
        let generation = wasPaused ? beginRunObservation() : runGeneration
        let cancellation = Task {
            defer {
                if cancellingRunId == activeRunId { cancellingRunId = nil }
                if wasPaused && generation == runGeneration { runTask = nil }
            }
            do {
                try await runsService.cancelRun(activeRunId)
                guard acceptsRunUpdate(generation, conversationId: chatId), self.activeRunId == activeRunId else { return }
                if wasPaused {
                    // The acknowledgement can still mean cancelling. Keep ownership and
                    // restoration until recovery or the event stream confirms a terminal Run.
                    _ = try await recoverRun(runId: activeRunId, conversationId: chatId, generation: generation)
                    return
                }
                runTask?.cancel()
                runTask = nil
                runGeneration = UUID()
                isRestoringInitialRun = false
                settleCancelledRun(runId: activeRunId, conversationId: chatId)
            } catch {
                guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                self.errorMessage = error.localizedDescription
            }
        }
        if wasPaused { runTask = cancellation }
    }

    func decidePendingApproval(_ decision: RunApprovalDecisionInFlight, approvalRequestId: String) {
        guard isObservingChat, approvalDecisionInFlight == nil,
              let chatId, let activeRunId, let runsService,
              let approval = approvalState.actionable(pendingApproval, runId: activeRunId),
              approval.approvalRequestId == approvalRequestId else { return }
        if decision == .approving, approval.approvalPreviewError != nil { return }

        let generation = beginRunObservation()
        let approvalId = approval.approvalRequestId
        let toolIdentities = approvalToolIdentities(approvalId: approvalId, runId: activeRunId)
        approvalState.begin(approvalId, runId: activeRunId, tools: toolIdentities, expectedToolCount: approval.gatedToolCalls.count)
        runExperience.deciding(approvalId, run: activeRunId)
        submittedApprovalId = approvalId
        approvalDecisionInFlight = decision
        clearApproval(matching: approvalId, runId: activeRunId)
        isStartingRun = false

        runTask = Task {
            defer {
                if generation == runGeneration { approvalDecisionInFlight = nil; submittedApprovalId = nil; runTask = nil }
            }
            do {
                switch decision {
                case .approving:
                    try await runsService.approveRunApproval(activeRunId, approvalRequestId: approvalId)
                case .rejecting:
                    try await runsService.rejectRunApproval(activeRunId, approvalRequestId: approvalId)
                }
            } catch {
                guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                // The server may have accepted the decision even when the response was lost.
                await recoverAfterApproval(runId: activeRunId, conversationId: chatId, generation: generation)
                return
            }

            // A successful POST remains authoritative after its observing task is retired.
            recordApprovalAcknowledgment(approvalId, runId: activeRunId, conversationId: chatId,
                                         toolStatus: decision == .approving ? "approved" : "rejected", tools: toolIdentities)
            if isObservingChat, self.chatId == chatId, self.activeRunId == activeRunId {
                clearApproval(matching: approvalId, runId: activeRunId)
                messages = approvalState.applyingAcknowledgments(to: messages)
            }
            guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
            await recoverAfterApproval(runId: activeRunId, conversationId: chatId, generation: generation)
        }
    }

    private func recoverAfterApproval(runId: String, conversationId: String, generation: UUID) async {
        isRecoveringRun = true
        defer { if generation == runGeneration { isRecoveringRun = false } }
        do {
            _ = try await recoverRun(runId: runId, conversationId: conversationId, generation: generation)
        } catch {
            guard acceptsRunUpdate(generation, conversationId: conversationId) else { return }
            showRunRecovery(runId: runId)
        }
    }

    func retryRunRecovery(runId: String) {
        guard recoveryRunId == runId else { return }
        recoverPendingRunIfNeeded()
    }

    private func showRunRecovery(runId: String) {
        if runExperience.observing(runId) { runExperience.clear() }
        let uncertainIds = approvalState.uncertainApprovalIds(for: runId)
        if let submittedApprovalId, uncertainIds.contains(submittedApprovalId) {
            approvalRecoveryNotice = (runId, submittedApprovalId)
        } else if uncertainIds.count == 1 {
            approvalRecoveryNotice = (runId, uncertainIds[0])
        } else { approvalRecoveryNotice = nil }
        recoveryRunId = pendingApproval == nil ? runId : nil
        for index in messages.indices where messages[index].runId == runId { messages[index].isPending = false }
        messages = approvalState.applyingAcknowledgments(to: messages)
        errorMessage = "Unable to confirm the latest run state."
        schedulePendingApprovalObservation()
    }

    private func clearApprovalRecoveryNotice(approvalId: String, runId: String) {
        guard approvalRecoveryNotice?.runId == runId,
              approvalRecoveryNotice?.approvalRequestId == approvalId else { return }
        approvalRecoveryNotice = nil
        if recoveryRunId == runId { recoveryRunId = nil }
        if errorMessage == "Unable to confirm the latest run state." { errorMessage = nil }
    }

    private func reconcileApprovalProgress(_ content: [MessageContentItem], runId: String, conversationId: String) {
        guard isObservingChat, chatId == conversationId else { return }
        let existing = messages.filter {
            !$0.isUser && !$0.isRealtime && ($0.runId == nil || $0.runId == runId)
        }.flatMap(\.toolInvocationItems)
        for approvalId in approvalState.reconcileResolvedTools(existing + content, runId: runId) {
            clearApproval(matching: approvalId, runId: runId)
            clearApprovalRecoveryNotice(approvalId: approvalId, runId: runId)
        }
    }

    private func schedulePendingApprovalObservation() {
        pendingApprovalObservationTask?.cancel()
        guard isObservingChat, let approvalId = pendingApproval?.approvalRequestId,
              let runId = activeRunId, let conversationId = chatId, let approvalRefreshDelay else { return }
        let generation = runGeneration
        pendingApprovalObservationTask = Task { [weak self] in
            do { try await approvalRefreshDelay() } catch { return }
            guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId),
                  self.activeRunId == runId, self.pendingApproval?.approvalRequestId == approvalId else { return }
            self.pendingApprovalObservationTask = nil
            self.refreshPendingRunStateIfNeeded()
        }
    }

    private func approvalToolIdentities(approvalId: String, runId: String) -> [RunApprovalToolIdentity] {
        messages.filter { !$0.isUser && !$0.isRealtime && ($0.runId == nil || $0.runId == runId) }.flatMap { message in
            message.toolInvocationItems.filter { item in
                if let approval = item.pendingApproval { return approval.approvalRequestId == approvalId }
                return item.status == "requires_approval" && message.runId == runId && message.pendingApproval?.approvalRequestId == approvalId
            }.map { RunApprovalToolIdentity(toolInvocationId: $0.toolInvocationId, contentItemId: $0.contentItemId) }
        }
    }

    private func recordApprovalAcknowledgment(_ approvalId: String, runId: String, conversationId: String,
                                             toolStatus: String, tools: [RunApprovalToolIdentity]) {
        restoreApprovalAcknowledgments(runId: runId, conversationId: conversationId)
        approvalState.acknowledge(approvalId, runId: runId, toolStatus: toolStatus, tools: tools)
        if chatId == conversationId { clearApprovalRecoveryNotice(approvalId: approvalId, runId: runId) }
        if let data = try? JSONEncoder().encode(approvalState.receipts(for: runId)) {
            runStateDefaults?.set(data, forKey: approvalReceiptsKey(runId: runId, conversationId: conversationId))
        }
    }

    private func restoreApprovalAcknowledgments(runId: String, conversationId: String) {
        guard let data = runStateDefaults?.data(forKey: approvalReceiptsKey(runId: runId, conversationId: conversationId)),
              let receipts = try? JSONDecoder().decode([RunApprovalAcknowledgment].self, from: data) else { return }
        approvalState.restore(receipts, runId: runId)
    }

    private func approvalReceiptsKey(runId: String, conversationId: String) -> String {
        (runStatePrefix ?? "") + "runApprovalReceipts.\(conversationId).\(runId)"
    }

    private func clearApproval(matching approvalId: String, runId: String) {
        if activeRunId == runId, pendingApproval?.approvalRequestId == approvalId {
            pendingApproval = nil
            pendingApprovalObservationTask?.cancel()
            pendingApprovalObservationTask = nil
        }
        for index in messages.indices where !messages[index].isRealtime && messages[index].runId == runId {
            if messages[index].pendingApproval?.approvalRequestId == approvalId {
                messages[index].pendingApproval = nil
            }
        }
    }

    private func assignPendingApproval(_ approval: PendingRunApproval?, runId: String, messageId: String) {
        if let approval {
            runExperience.receivedApproval(approval.approvalRequestId, run: runId)
        }
        if let approval, let submittedApprovalId, submittedApprovalId != approval.approvalRequestId {
            approvalDecisionInFlight = nil
            self.submittedApprovalId = nil
        }
        pendingApproval = approval
        for index in messages.indices where !messages[index].isRealtime && messages[index].runId == runId {
            messages[index].pendingApproval = messages[index].id == messageId ? approval : nil
        }
    }

    private func settleCancelledRun(runId: String, conversationId: String, placeholderId: String? = nil) {
        if runExperience.observing(runId) { runExperience.clear() }
        settledRunStatuses[runId] = .cancelled
        if executionPause?.runId == runId { executionPause = nil }
        if activeRunId == runId {
            activeRunId = nil
            isStartingRun = false
            pendingApproval = nil
            approvalDecisionInFlight = nil
            submittedApprovalId = nil
            clearPendingRun(conversationId: conversationId)
        }
        for index in messages.indices where !messages[index].isRealtime && messages[index].runId == runId {
            messages[index].isPending = false
            messages[index].pendingApproval = nil
        }
        if let index = messages.lastIndex(where: {
            !$0.isUser && !$0.isRealtime && ($0.id == placeholderId || $0.runId == runId)
        }) {
            messages[index].runId = runId
            messages[index].isPending = false
            messages[index].pendingApproval = nil
            messages[index].isRunCancelled = true
        }
    }
    
    func cancelMediaUpload() {
        guard let mediaUpload else { return }
        pausedUploadID = mediaUpload.fileID
        uploadTask?.cancel()
    }

    private func prepareRunMedia(
        _ clipIDs: [UUID], limits: ChatAttachmentLimits,
        generation: UUID, conversationID: String?, authority: UUID
    ) async throws -> [RunContentItem] {
        guard !clipIDs.isEmpty else { return [] }
        let clips = mediaAttachments
        guard clips.map(\.id) == clipIDs else { throw CancellationError() }
        pausedUploadID = nil
        let count = clips.filter(limits.needsUpload).count
        var number = 0
        defer {
            if generation == runGeneration {
                uploadTask = nil
                mediaUpload = nil
            }
        }

        func verifyDraft() throws {
            try Task.checkCancellation()
            guard isObservingChat, generation == runGeneration, conversationID == chatId,
                  OAuthCredentialState.shared.currentAuthority == authority else { throw CancellationError() }
        }

        var content: [RunContentItem] = []
        for var clip in clips {
            try verifyDraft()
            if limits.needsUpload(clip) {
                number += 1
                mediaUpload = ChatMediaUploadStatus(fileID: clip.id, fileNumber: number, fileCount: count)
                let task = Task { [clip] in
                    try await uploadAttachment(clip, limits: limits, generation: generation, authority: authority)
                }
                uploadTask = task
                let id: String
                do {
                    id = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                } catch {
                    if task.isCancelled { throw CancellationError() }
                    throw error
                }
                try verifyDraft()
                clip.recordUpload(mediaID: id)
                // An earlier successful upload survives later file failures or a rejected run.
                if let index = mediaAttachments.firstIndex(where: { $0.id == clip.id }) {
                    mediaAttachments[index] = clip
                }
                guard !task.isCancelled, pausedUploadID == nil else { throw CancellationError() }
            }
            guard let item = clip.runContent else { throw NetworkError.invalidResponse }
            content.append(item)
        }
        return content
    }

    private func uploadAttachment(
        _ clip: ChatMediaAttachment, limits: ChatAttachmentLimits, generation: UUID, authority: UUID
    ) async throws -> String {
        guard let maximum = limits.uploadLimit(for: clip.kind) else { throw NetworkError.invalidResponse }
        func verify() throws {
            try Task.checkCancellation()
            guard generation == runGeneration,
                  OAuthCredentialState.shared.currentAuthority == authority else { throw CancellationError() }
        }

        if let partBytes = limits.catalog?.uploadPartBytes {
            guard let uploadMedia else { throw NetworkError.invalidResponse }
            let body = try await clip.preparedUpload(maximumBytes: maximum)
            try verify()
            return try await uploadMedia(body, partBytes) { [weak self] step in
                await self?.reportUpload(step, generation: generation)
            }
        }
        guard clip.kind == .video, let uploadVideo else { throw NetworkError.invalidResponse }
        let body = try await clip.legacyVideo(maximumBytes: maximum)
        try verify()
        return try await uploadVideo(body)
    }

    private func reportUpload(_ progress: PreparedMediaUpload.Progress, generation: UUID) {
        if generation == runGeneration { mediaUpload?.progress = progress }
    }

    private func preparePhotos() -> [RunContentItem]? {
        var attached: [RunContentItem] = []
        var imageURLBytes = 0
        let limits = attachmentLimits

        for image in selectedImages {
            guard let item = Self.imageAttachment(image), let url = item.url else {
                errorMessage = "Couldn’t prepare the photo. Remove it and try again."
                return nil
            }
            imageURLBytes += url.utf8.count
            if let issue = limits.clipIssue(mediaAttachments, imageURLBytes: imageURLBytes) {
                errorMessage = issue
                return nil
            }
            attached.append(item)
        }
        return attached
    }

    static func imageAttachment(_ image: UIImage) -> RunContentItem? {
        guard let imageData = image.jpegData(compressionQuality: 0.8) else { return nil }
        return RunContentItem(type: "image", text: nil, url: "data:image/jpeg;base64," + imageData.base64EncodedString())
    }

    private func updateMessage(id: String, mutate: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else {
            return
        }

        var nextMessage = messages[index]
        mutate(&nextMessage)
        messages[index] = nextMessage
    }

    private func recoverPendingRunIfNeeded(restoringInitialState: Bool = false) {
        guard isObservingChat, approvalDecisionInFlight == nil, runTask == nil,
              let chatId, runsService != nil else { return }

        let generation = beginRunObservation()
        let observedRunId = activeRunId ?? initialPendingRunId ?? recoveryRunId
        let knownRunId = observedRunId ?? runStateDefaults?.string(forKey: pendingRunKey(conversationId: chatId))
        let restoringCachedRun = observedRunId == nil && knownRunId != nil
        isRecoveringRun = true
        isRestoringInitialRun = restoringInitialState
        runTask = Task {
            defer {
                if generation == runGeneration {
                    runTask = nil
                    isRecoveringRun = false
                    isRestoringInitialRun = false
                }
            }
            var recoveryId = knownRunId
            do {
                if recoveryId == nil {
                    recoveryId = try await discoverActiveRunId(conversationId: chatId, generation: generation)
                }
                guard let runId = recoveryId, acceptsRunUpdate(generation, conversationId: chatId) else { return }
                runExperience.recovering(runId)
                let status = try await recoverRun(runId: runId, conversationId: chatId, generation: generation)
                // Another client may have started a new run while this cached run was settling.
                if restoringCachedRun, let status, [.completed, .failed, .cancelled].contains(status),
                   acceptsRunUpdate(generation, conversationId: chatId) {
                    recoveryId = nil
                    recoveryId = try await discoverActiveRunId(conversationId: chatId, generation: generation)
                    if let latest = recoveryId, latest != runId, acceptsRunUpdate(generation, conversationId: chatId) {
                        runExperience.recovering(latest)
                        _ = try await recoverRun(runId: latest, conversationId: chatId, generation: generation)
                    }
                }
            } catch {
                guard acceptsRunUpdate(generation, conversationId: chatId) else { return }
                isStartingRun = false
                if let recoveryId { showRunRecovery(runId: recoveryId) }
                else { errorMessage = "Unable to confirm the latest run state." }
            }
        }
    }

    private func discoverActiveRunId(conversationId: String, generation: UUID) async throws -> String? {
        guard let run = try await runsService?.findLatestActiveRun(conversationId: conversationId),
              acceptsRunUpdate(generation, conversationId: conversationId),
              run.conversationId == conversationId,
              run.status == .queued || run.status == .running else { return nil }
        return run.id
    }

    private func recoverRun(runId: String, conversationId: String, generation: UUID) async throws -> RunStatus? {
        guard let runsService else { return nil }
        restoreApprovalAcknowledgments(runId: runId, conversationId: conversationId)
        messages = approvalState.applyingAcknowledgments(to: messages)
        persistPendingRun(runId: runId, conversationId: conversationId)
        let snapshot = try await runsService.getRunRecovery(runId)
        guard acceptsRunUpdate(generation, conversationId: conversationId),
              snapshot.runId == runId, snapshot.conversationId == conversationId else { return nil }

        reconcileApprovalProgress(contentItems(from: snapshot.partialMessage), runId: runId, conversationId: conversationId)
        if approvalRecoveryNotice?.runId != runId { recoveryRunId = nil }

        let placeholderId = ensurePendingAssistantPlaceholder(
            initialContent: contentItems(from: snapshot.partialMessage),
            initialReasoningText: "", runId: runId, backendMessageId: snapshot.partialMessage?.messageId ?? snapshot.resultMessageId
        )
        updateMessage(id: placeholderId) { message in
            message.webSources = snapshot.partialMessage?.webSources ?? message.webSources
            message.conversationSources = snapshot.partialMessage?.conversationSources ?? message.conversationSources
        }
        activeRunId = runId
        isStartingRun = false
        assignPendingApproval(approvalState.recover(snapshot.pendingApproval, runId: runId), runId: runId, messageId: placeholderId)
        runExperience.recovered(runId, status: snapshot.status, statusDetail: snapshot.statusDetail,
                                pending: snapshot.pendingApproval?.approvalRequestId)
        if let pendingApproval { clearApprovalRecoveryNotice(approvalId: pendingApproval.approvalRequestId, runId: runId) }

        if snapshot.status == .completed || snapshot.status == .cancelled || snapshot.status == .failed {
            if executionPause?.runId == runId { executionPause = nil }
            if snapshot.status == .completed {
                runExperience.completed(run: runId, messageID: snapshot.resultMessageId)
            }
            settledRunStatuses[runId] = snapshot.status
            if snapshot.status == .cancelled {
                settleCancelledRun(runId: runId, conversationId: conversationId, placeholderId: placeholderId)
            }
            clearPendingRun(conversationId: conversationId)
            activeRunId = nil
            pendingApproval = nil
            updateMessage(id: placeholderId) { $0.isPending = false; $0.pendingApproval = nil }
            await refreshMessages(chatId: conversationId)
            guard acceptsRunUpdate(generation, conversationId: conversationId) else { return nil }
            if snapshot.status == .failed { errorMessage = failureMessage(from: snapshot) }
            return snapshot.status
        }
        if pendingApproval != nil {
            schedulePendingApprovalObservation()
            return snapshot.status
        }
        // An acknowledged approval must not become actionable even if recovery is briefly stale.
        if snapshot.pendingApproval != nil {
            updateMessage(id: placeholderId) { $0.isPending = false }
            recoveryRunId = runId
            return snapshot.status
        }
        let continuationId = prepareRunContinuation(runId: runId, recoveredMessageId: placeholderId)
        isRestoringInitialRun = false
        let stream = makeRunStreamHandlers(placeholderId: continuationId, conversationId: conversationId, existingRunId: runId)
        let recovered = try await runsService.continueRunFromRecovery(snapshot: snapshot, handlers: stream.handlers)
        guard acceptsRunUpdate(generation, conversationId: conversationId) else { return nil }
        handleStreamCompletion(recovered, placeholderId: stream.currentPlaceholder(), conversationId: conversationId)
        return snapshot.status
    }

    func loadSentMediaMessage(localID: String, receipt: CreateRunResponse) {
        guard let messageService, isObservingChat, receipt.conversationId == chatId else { return }
        let triggerID = receipt.triggerMessageId
        let generation = viewGeneration
        // Fetch the saved media IDs without delaying or replacing the assistant's live stream.
        Task { [weak self] in
            let history: [Message]?
            if self?.messagePaging == true {
                let anchor = triggerID.map(MessagePageAnchor.around) ?? .latest
                history = try? await messageService.fetchMessagePage(chatId: receipt.conversationId, anchor: anchor).messages
            } else {
                history = try? await messageService.fetchMessages(chatId: receipt.conversationId)
            }
            guard let self, self.isObservingChat, self.viewGeneration == generation,
                  self.chatId == receipt.conversationId,
                  let saved = history?.first(where: {
                      $0.role == "user" && (triggerID?.isEmpty == false ? $0.id == triggerID : $0.runId == receipt.runId)
                  }),
                  saved.content.contains(where: { ($0.type == "video" || $0.type == "audio") && $0.mediaId?.isEmpty == false }),
                  let index = self.messages.firstIndex(where: { $0.id == localID && $0.isUser })
            else { return }
            self.messages[index] = ChatMessage(apiMessage: saved)
        }
    }

    private func refreshMessages(chatId: String) async {
        guard beginLatestRefresh() else { return }
        _ = await loadPage(.latest, chatId: chatId)
    }

    func mergedMessagesPreservingLiveState(_ fetchedMessages: [ChatMessage]) -> [ChatMessage] {
        if let activeRunId, let chatId {
            let content = fetchedMessages.filter {
                !$0.isUser && !$0.isRealtime && ($0.runId == nil || $0.runId == activeRunId)
            }.flatMap(\.toolInvocationItems)
            reconcileApprovalProgress(content, runId: activeRunId, conversationId: chatId)
        }
        let existingByID = Dictionary(messages.map { ($0.backendMessageId ?? $0.id, $0) },
                                      uniquingKeysWith: { _, latest in latest })
        let savedIDs = Set(fetchedMessages.map(\.id))
        var mergedMessages = fetchedMessages.map { fetched in
            guard !fetched.isUser, let existing = existingByID[fetched.id] else { return fetched }
            var merged = fetched
            merged.webSources = MessageWebSources.matchingSnapshot(
                incoming: fetched.webSources, incomingMessageId: fetched.backendMessageId ?? fetched.id,
                retained: existing.webSources, retainedMessageId: existing.backendMessageId ?? existing.id
            )
            merged.content = Self.mergeCompletedContent(existingContent: existing.content, nextContent: fetched.content)
            merged.runId = fetched.runId ?? existing.runId
            merged.isPending = existing.isPending
            merged.isRunCancelled = existing.isRunCancelled
            merged.pendingApproval = existing.runId.flatMap { approvalState.actionable(existing.pendingApproval, runId: $0) }
            return merged
        }

        if isStartingRun || activeRunId != nil, let localTriggerID,
           let trigger = messages.first(where: { $0.id == localTriggerID && $0.isUser }),
           !savedIDs.contains(trigger.backendMessageId ?? trigger.id) {
            mergedMessages.append(trigger)
        }
        for realtimeMessage in messages where realtimeMessage.isRealtime {
            if !transcript.isEmpty, realtimeMessage.sequence != nil, !realtimeMessage.isPending,
               realtimeMessage.pendingApproval == nil, realtimeMessage.id == realtimeMessage.backendMessageId {
                continue
            }
            guard !isRealtimeMessage(realtimeMessage, representedIn: mergedMessages) else {
                continue
            }

            insertRealtimeMessage(realtimeMessage, into: &mergedMessages)
        }

        // A cancelled run may have no persisted result message; retain its outcome in timeline order.
        for (index, cancelled) in messages.enumerated() where cancelled.isRunCancelled {
            guard !mergedMessages.contains(where: { $0.id == cancelled.id || $0.id == cancelled.backendMessageId }) else { continue }
            let followingIds = Set(messages.dropFirst(index + 1).flatMap { [$0.id, $0.backendMessageId].compactMap { $0 } })
            let insertionIndex = mergedMessages.firstIndex(where: { followingIds.contains($0.id) }) ?? mergedMessages.endIndex
            mergedMessages.insert(cancelled, at: insertionIndex)
        }

        guard activeRunId != nil || isStartingRun,
              let pendingAssistant = messages.last(where: { !$0.isUser && !$0.isRealtime && ($0.isPending || (activeRunId != nil && $0.runId == activeRunId)) }) else {
            return reconciledToolInvocations(in: mergedMessages)
        }

        if mergedMessages.contains(where: { $0.id == pendingAssistant.id || $0.id == pendingAssistant.backendMessageId }) {
            return reconciledToolInvocations(in: mergedMessages)
        }

        mergedMessages.append(pendingAssistant)
        return reconciledToolInvocations(in: mergedMessages)
    }

    private func isRealtimeMessage(_ realtimeMessage: ChatMessage, representedIn messages: [ChatMessage]) -> Bool {
        if let backendMessageId = realtimeMessage.backendMessageId,
           messages.contains(where: { $0.id == backendMessageId || $0.backendMessageId == backendMessageId }) {
            return true
        }

        let metadata = realtimeMetadata(from: realtimeMessage)
        guard metadata.hasTimelineIdentity else {
            return false
        }

        return realtimeMessageIndex(in: messages, for: metadata, isUser: realtimeMessage.isUser) != nil
    }

    private func persistPendingRun(runId: String, conversationId: String) {
        runStateDefaults?.set(runId, forKey: pendingRunKey(conversationId: conversationId))
    }

    private func clearPendingRun(conversationId: String) {
        initialPendingRunId = nil
        recoveryRunId = nil
        pendingApprovalObservationTask?.cancel()
        pendingApprovalObservationTask = nil
        runStateDefaults?.removeObject(forKey: pendingRunKey(conversationId: conversationId))
    }

    private func pendingRunKey(conversationId: String) -> String {
        (runStatePrefix ?? "") + "pendingRun.\(conversationId)"
    }

    private func ensurePendingAssistantPlaceholder(
        initialContent: [MessageContentItem],
        initialReasoningText: String,
        runId: String?,
        backendMessageId: String?
    ) -> String {
        let boundIndex = backendMessageId.flatMap { backendId in
            messages.firstIndex { !$0.isUser && !$0.isRealtime && ($0.id == backendId || $0.backendMessageId == backendId) }
        }
        let unboundIndex = messages.lastIndex { message in
            !message.isUser && !message.isRealtime && message.backendMessageId == nil
                && (message.runId == runId || (message.runId == nil && message.isPending))
        }
        if let existingIndex = boundIndex ?? unboundIndex {
            let existingId = messages[existingIndex].id
            updateMessage(id: existingId) { message in
                message.content = Self.mergeCompletedContent(existingContent: message.content, nextContent: initialContent)
                message.streamingReasoningText = initialReasoningText
                message.runId = runId
                message.backendMessageId = backendMessageId ?? message.backendMessageId
                message.isPending = true
                message.pendingApproval = nil
            }
            reconcileToolInvocations()
            return existingId
        }

        let placeholderId = UUID().uuidString
        messages.append(
            ChatMessage(
                id: placeholderId,
                message: initialContent.filter { $0.type == "text" }.compactMap { $0.text }.joined(separator: "\n"),
                isUser: false,
                content: initialContent,
                reasoningText: initialReasoningText,
                isPending: true,
                runId: runId,
                backendMessageId: backendMessageId,
                pendingApproval: nil
            )
        )
        reconcileToolInvocations()
        return placeholderId
    }

    private func prepareRunContinuation(runId: String, recoveredMessageId: String) -> String {
        guard messages.first(where: { $0.id == recoveredMessageId })?.backendMessageId != nil else { return recoveredMessageId }
        updateMessage(id: recoveredMessageId) { $0.isPending = false }
        return ensurePendingAssistantPlaceholder(initialContent: [], initialReasoningText: "", runId: runId, backendMessageId: nil)
    }

    // A run can own multiple assistant messages; only an unbound placeholder may acquire an ID.
    private func bindRunMessage(placeholderId: String, backendMessageId: String?, runId: String?) -> String {
        guard let backendMessageId else { return placeholderId }
        if let existing = messages.first(where: {
            !$0.isUser && !$0.isRealtime && ($0.id == backendMessageId || $0.backendMessageId == backendMessageId)
        }) {
            if existing.id != placeholderId,
               let placeholder = messages.first(where: { $0.id == placeholderId && $0.backendMessageId == nil }) {
                messages.removeAll { $0.id == placeholderId }
                mergeRunContent(placeholder.content, into: existing.id, runId: runId)
                updateMessage(id: existing.id) { message in
                    message.isPending = placeholder.isPending
                    message.pendingApproval = placeholder.pendingApproval
                }
            }
            updateMessage(id: existing.id) { $0.backendMessageId = backendMessageId; $0.runId = runId }
            return existing.id
        }
        if let placeholder = messages.first(where: { $0.id == placeholderId }), placeholder.backendMessageId == nil {
            updateMessage(id: placeholderId) { $0.backendMessageId = backendMessageId }
            return placeholderId
        }
        return ensurePendingAssistantPlaceholder(initialContent: [], initialReasoningText: "", runId: runId, backendMessageId: backendMessageId)
    }

    private func mergeRunContent(_ content: [MessageContentItem], into messageId: String, runId: String?,
                                 isRunSummary: Bool = false) {
        for item in content {
            if item.isInteractiveAnswerTool {
                // The final run summary may repeat a previous message's answer after a continuation.
                if isRunSummary, let runId, messages.contains(where: { message in
                    message.id != messageId && message.runId == runId && message.content.contains(item)
                }) { continue }
                updateMessage(id: messageId) { $0.upsertContentItem(item) }
                continue
            }
            if ChatMessage.reconcileToolInvocation(item, in: &messages, isRealtime: false) { continue }
            let owner = item.contentItemId.flatMap { contentId in
                messages.first { message in
                    !message.isUser && !message.isRealtime && message.id != messageId && message.runId == runId
                        && !contentId.isEmpty && message.content.contains { $0.type == item.type && $0.contentItemId == contentId }
                }?.id
            }
            updateMessage(id: owner ?? messageId) { $0.upsertContentItem(item) }
        }
        if let runId, let chatId { reconcileApprovalProgress(content, runId: runId, conversationId: chatId) }
    }

    private func ensureRealtimeAssistantPlaceholder() -> String {
        if let realtimeAssistantPlaceholderId,
           messages.contains(where: { $0.id == realtimeAssistantPlaceholderId }) {
            return realtimeAssistantPlaceholderId
        }

        if let existingIndex = messages.lastIndex(where: { !$0.isUser && $0.isPending && $0.runId == nil && $0.isRealtime }) {
            let existingId = messages[existingIndex].id
            realtimeAssistantPlaceholderId = existingId
            return existingId
        }

        let placeholderId = UUID().uuidString
        messages.append(ChatMessage(id: placeholderId, message: "", isUser: false, content: [], isPending: true, isRealtime: true))
        realtimeAssistantPlaceholderId = placeholderId
        return placeholderId
    }

    private func realtimeMessageId(for metadata: RealtimeTimelineMetadata, isUser _: Bool) -> String {
        metadata.entryId ?? metadata.timelineItemId ?? UUID().uuidString
    }

    private func resolvedRealtimeRole(role: String, metadata: RealtimeTimelineMetadata) -> String? {
        normalizedRealtimeRole(role, allowToolRole: true)
            ?? normalizedRealtimeRole(metadata.displayMessageRole)
    }

    private func normalizedRealtimeRole(_ role: String?, allowToolRole: Bool = false) -> String? {
        guard let role else {
            return nil
        }

        if role == "user" || role == "assistant" {
            return role
        }

        if allowToolRole, role == "tool" {
            return role
        }

        return nil
    }

    private func realtimeMessageIndex(for metadata: RealtimeTimelineMetadata, isUser: Bool?) -> Int? {
        realtimeMessageIndex(in: messages, for: metadata, isUser: isUser)
    }

    private func realtimeMessageIndex(in messageList: [ChatMessage], for metadata: RealtimeTimelineMetadata, isUser: Bool?) -> Int? {
        messageList.firstIndex { message in
            if let isUser, message.isUser != isUser {
                return false
            }

            let source = message.realtime?.source
            if let entryId = metadata.entryId,
               source?.entryId == entryId {
                return metadata.sessionId == nil || source?.sessionId == metadata.sessionId
            }

            if let timelineItemId = metadata.timelineItemId,
               source?.timelineItemId == timelineItemId {
                return metadata.sessionId == nil || source?.sessionId == metadata.sessionId
            }

            return false
        }
    }

    private func durableAssistantMessageIndex(messageId: String?) -> Int? {
        guard let messageId else {
            return nil
        }

        return messages.firstIndex { message in
            !message.isUser && (message.backendMessageId == messageId || message.id == messageId)
        }
    }

    private func hasOpenApprovalToolInvocationContent(_ message: ChatMessage) -> Bool {
        message.content.contains { item in
            item.type == "tool_invocation"
                && (item.status == "requires_approval" || item.pendingApproval?.status == .pending)
        }
    }

    private func isDurableMessage(_ message: ChatMessage) -> Bool {
        message.backendMessageId != nil || message.sequence != nil
    }

    private func canMergeLiveAssistantContinuation(_ message: ChatMessage, metadata: RealtimeTimelineMetadata) -> Bool {
        let source = message.realtime?.source
        let canMergeOpenApprovalContinuation = hasOpenApprovalToolInvocationContent(message)
          let metadataTurnId = metadata.turnId ?? metadata.interactionId
          let sourceTurnId = source?.turnId ?? source?.interactionId

        guard !message.isUser,
              source?.sessionId == metadata.sessionId,
              sourceTurnId == metadataTurnId,
              canMergeOpenApprovalContinuation || (message.isPending && !isDurableMessage(message)) else {
            return false
        }

        let hasTerminalTool = message.content.contains { $0.hasTerminalToolStatus }
        if hasTerminalTool,
           let previousItemId = metadata.previousItemId,
           previousItemId != source?.timelineItemId {
            return false
        }

        return true
    }

    private func mergeableAssistantContinuationIndex(for metadata: RealtimeTimelineMetadata) -> Int? {
        guard metadata.entryId == nil,
              metadata.sessionId != nil,
              metadata.turnId != nil || metadata.interactionId != nil else {
            return nil
        }

        return messages.indices.reversed().first { index in
            canMergeLiveAssistantContinuation(messages[index], metadata: metadata)
        }
    }

    private func assistantContentItemOwnerIndex(for contentItem: MessageContentItem, sessionId: String?) -> Int? {
        guard let identity = Self.contentItemIdentity(contentItem) else {
            return nil
        }

        return messages.firstIndex { message in
            !message.isUser && message.isRealtime
                && (sessionId == nil || message.realtime?.source?.sessionId == sessionId)
                && message.content.contains { Self.contentItemIdentity($0) == identity }
        }
    }

    private func realtimeInsertionIndex(for metadata: RealtimeTimelineMetadata, isUser: Bool) -> Int? {
        realtimeInsertionIndex(in: messages, for: metadata, isUser: isUser)
    }

    private func realtimeInsertionIndex(in messageList: [ChatMessage], for metadata: RealtimeTimelineMetadata, isUser: Bool) -> Int? {
        if let entryId = metadata.entryId,
           let childIndex = messageList.firstIndex(where: { $0.realtimePreviousEntryId == entryId }) {
            return childIndex
        }

        if let previousEntryId = metadata.previousEntryId,
           let previousIndex = messageList.firstIndex(where: { $0.realtime?.source?.entryId == previousEntryId }) {
            return insertionIndexAfterRealtimeInteraction(in: messageList, anchorIndex: previousIndex)
        }

        if let entryIndex = metadata.entryIndex,
           let laterEntryIndex = messageList.firstIndex(where: { message in
               guard message.realtime?.source?.sessionId == metadata.sessionId,
                     let messageEntryIndex = message.realtimeEntryIndex else {
                   return false
               }

               return messageEntryIndex > entryIndex
           }) {
            return laterEntryIndex
        }

        if let timelineItemId = metadata.timelineItemId,
           let childIndex = messageList.firstIndex(where: { $0.realtimePreviousItemId == timelineItemId }) {
            return childIndex
        }

        if let previousItemId = metadata.previousItemId,
           let previousIndex = messageList.firstIndex(where: {
               $0.realtime?.source?.timelineItemId == previousItemId || $0.realtimeDisplayMessageId == previousItemId
           }) {
            return insertionIndexAfterRealtimeInteraction(in: messageList, anchorIndex: previousIndex)
        }

        if !isUser, let turnId = metadata.turnId ?? metadata.interactionId {
            for index in messageList.indices.reversed() {
                let source = messageList[index].realtime?.source
                if (source?.turnId ?? source?.interactionId) == turnId,
                   metadata.sessionId == nil || source?.sessionId == metadata.sessionId {
                    return min(index + 1, messageList.count)
                }
            }
        }

        if let sessionId = metadata.sessionId,
           let receivedSequence = metadata.receivedSequence,
           let sequenceIndex = messageList.firstIndex(where: { message in
               guard message.realtime?.source?.sessionId == sessionId else {
                   return false
               }

               guard let messageSequence = message.realtimeReceivedSequence else {
                   return false
               }

               return messageSequence > receivedSequence
           }) {
            return sequenceIndex
        }

        if metadata.previousItemId != nil,
           let lastVisibleMessageIndex = lastVisibleMessageIndex(in: messageList) {
            return min(lastVisibleMessageIndex + 1, messageList.count)
        }

        return nil
    }

    private func insertionIndexAfterRealtimeInteraction(in messageList: [ChatMessage], anchorIndex: Int) -> Int {
        let anchorMetadata = realtimeMetadata(from: messageList[anchorIndex])
        guard anchorMetadata.sessionId != nil,
              anchorMetadata.turnId != nil || anchorMetadata.interactionId != nil else {
            return min(anchorIndex + 1, messageList.count)
        }

        var insertionIndex = min(anchorIndex + 1, messageList.count)
        guard anchorIndex + 1 < messageList.count else {
            return insertionIndex
        }

        for index in (anchorIndex + 1)..<messageList.count where belongsToRealtimeInteraction(messageList[index], anchorMetadata: anchorMetadata) {
            insertionIndex = min(index + 1, messageList.count)
        }

        return insertionIndex
    }

    private func belongsToRealtimeInteraction(_ message: ChatMessage, anchorMetadata: RealtimeTimelineMetadata) -> Bool {
        guard let sessionId = anchorMetadata.sessionId,
              let turnId = anchorMetadata.turnId ?? anchorMetadata.interactionId else {
            return false
        }

        let source = message.realtime?.source
        return source?.sessionId == sessionId && (source?.turnId ?? source?.interactionId) == turnId
    }

    private func lastVisibleMessageIndex(in messageList: [ChatMessage]) -> Int? {
        messageList.indices.reversed().first { index in
            let message = messageList[index]
            let hasText = message.content.contains { item in
                (item.type == "text" || item.type == "intermediate_text")
                    && item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }
            let hasMediaOrTool = message.content.contains { item in
                item.type != "text" && item.type != "intermediate_text"
            }
            let hasReasoning = !message.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            return hasText || hasMediaOrTool || hasReasoning || message.isRunCancelled
        }
    }

    private func insertRealtimeMessage(_ message: ChatMessage, metadata: RealtimeTimelineMetadata) {
        if let insertionIndex = realtimeInsertionIndex(for: metadata, isUser: message.isUser) {
            messages.insert(message, at: insertionIndex)
        } else {
            messages.append(message)
        }
    }

    private func insertRealtimeMessage(_ message: ChatMessage, into messageList: inout [ChatMessage]) {
        let metadata = realtimeMetadata(from: message)
        if let insertionIndex = realtimeInsertionIndex(in: messageList, for: metadata, isUser: message.isUser) {
            messageList.insert(message, at: insertionIndex)
        } else {
            messageList.append(message)
        }
    }

    private func realtimeMetadata(from message: ChatMessage) -> RealtimeTimelineMetadata {
        let source = message.realtime?.source
        return RealtimeTimelineMetadata(
            sessionId: source?.sessionId,
            turnId: source?.turnId ?? source?.interactionId,
            entryId: source?.entryId,
            entryIndex: message.realtimeEntryIndex,
            previousEntryId: message.realtimePreviousEntryId,
            timelineItemId: source?.timelineItemId,
            previousItemId: message.realtimePreviousItemId,
            contentItemId: source?.contentItemId,
            interactionId: source?.interactionId,
            interactionUserItemId: message.realtimeInteractionUserItemId,
            receivedSequence: message.realtimeReceivedSequence,
            displayMessageId: message.realtimeDisplayMessageId,
            displayMessageRole: message.isUser ? "user" : "assistant"
        )
    }

    private func applyRealtimeMetadata(_ metadata: RealtimeTimelineMetadata, to message: inout ChatMessage) {
        let existingSource = message.realtime?.source
        message.realtime = MessageRealtimeMetadata(
            source: MessageRealtimeSource(
                sessionId: metadata.sessionId ?? existingSource?.sessionId,
                turnId: metadata.turnId ?? metadata.interactionId ?? existingSource?.turnId,
                entryId: metadata.entryId ?? existingSource?.entryId,
                timelineItemId: metadata.timelineItemId ?? existingSource?.timelineItemId,
                contentItemId: metadata.contentItemId ?? existingSource?.contentItemId,
                interactionId: metadata.interactionId ?? existingSource?.interactionId
            )
        )

        if let previousEntryId = metadata.previousEntryId {
            message.realtimePreviousEntryId = previousEntryId
        }

        if let entryIndex = metadata.entryIndex {
            message.realtimeEntryIndex = entryIndex
        }

        if let previousItemId = metadata.previousItemId {
            message.realtimePreviousItemId = previousItemId
        }

        if let receivedSequence = metadata.receivedSequence {
            message.realtimeReceivedSequence = receivedSequence
        }

        if let displayMessageId = metadata.displayMessageId {
            message.realtimeDisplayMessageId = displayMessageId
        }

        if let interactionUserItemId = metadata.interactionUserItemId {
            message.realtimeInteractionUserItemId = interactionUserItemId
        }
    }

    private func upsertRealtimeUserMessage(text: String, metadata: RealtimeTimelineMetadata, messageId: String? = nil, sequence: Int? = nil) {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return
        }

        let contentItem = MessageContentItem(type: "text", text: text, url: nil, contentItemId: metadata.contentItemId)
        if let existingIndex = realtimeMessageIndex(for: metadata, isUser: true) {
            applyRealtimeMetadata(metadata, to: &messages[existingIndex])
            messages[existingIndex].backendMessageId = messageId ?? messages[existingIndex].backendMessageId
            messages[existingIndex].sequence = sequence ?? messages[existingIndex].sequence
            messages[existingIndex].upsertContentItem(contentItem)
            return
        }

        var message = ChatMessage(
            id: messageId ?? realtimeMessageId(for: metadata, isUser: true),
            message: text,
            isUser: true,
            sequence: sequence,
            content: [contentItem],
            backendMessageId: messageId,
            isRealtime: true,
            realtime: metadata.messageRealtime,
            realtimePreviousEntryId: metadata.previousEntryId,
            realtimeEntryIndex: metadata.entryIndex,
            realtimePreviousItemId: metadata.previousItemId,
            realtimeReceivedSequence: metadata.receivedSequence,
            realtimeDisplayMessageId: metadata.displayMessageId,
            realtimeInteractionUserItemId: metadata.interactionUserItemId
        )
        applyRealtimeMetadata(metadata, to: &message)
        insertRealtimeMessage(message, metadata: metadata)
    }

    private func insertRealtimeAssistantMessageIndex(metadata: RealtimeTimelineMetadata, messageId: String? = nil) -> Int {
        var message = ChatMessage(
            id: messageId ?? realtimeMessageId(for: metadata, isUser: false),
            message: "",
            isUser: false,
            content: [],
            isPending: true,
            backendMessageId: messageId,
            isRealtime: true,
            realtime: metadata.messageRealtime,
            realtimePreviousEntryId: metadata.previousEntryId,
            realtimeEntryIndex: metadata.entryIndex,
            realtimePreviousItemId: metadata.previousItemId,
            realtimeReceivedSequence: metadata.receivedSequence,
            realtimeDisplayMessageId: metadata.displayMessageId,
            realtimeInteractionUserItemId: metadata.interactionUserItemId
        )
        applyRealtimeMetadata(metadata, to: &message)
        insertRealtimeMessage(message, metadata: metadata)
        return realtimeMessageIndex(for: metadata, isUser: false) ?? messages.indices.last ?? 0
    }

    private func upsertRealtimeAssistantText(text: String, contentType: String, metadata: RealtimeTimelineMetadata) {
        let index = realtimeMessageIndex(for: metadata, isUser: false)
            ?? mergeableAssistantContinuationIndex(for: metadata)
            ?? insertRealtimeAssistantMessageIndex(metadata: metadata)
        applyRealtimeMetadata(metadata, to: &messages[index])
        let contentItem = MessageContentItem(
            type: contentType,
            text: text,
            url: nil,
            contentItemId: metadata.contentItemId
        )
        messages[index].upsertContentItem(contentItem)
        messages[index].isPending = true
        messages[index].pendingApproval = nil
    }

    private func settleSupersededApprovalContent(_ contentItems: [MessageContentItem], sessionId: String?) -> [MessageContentItem] {
        var unsettledContent: [MessageContentItem] = []

        for item in contentItems {
            if settleSupersededApprovalContentItem(item, sessionId: sessionId) {
                continue
            }

            unsettledContent.append(item)
        }

        return unsettledContent
    }

    private func settleSupersededApprovalContentItem(_ item: MessageContentItem, sessionId: String?) -> Bool {
        ChatMessage.reconcileToolInvocation(item, in: &messages, isRealtime: true, sessionId: sessionId)
    }

    private func reconcileToolInvocations() {
        messages = reconciledToolInvocations(in: messages)
    }

    private func reconciledToolInvocations(in messageList: [ChatMessage]) -> [ChatMessage] {
        var result = approvalState.applyingAcknowledgments(to: messageList)
        for message in messageList where !message.isUser {
            for item in message.toolInvocationItems {
                ChatMessage.reconcileToolInvocation(item, in: &result, isRealtime: message.isRealtime, sessionId: message.realtime?.source?.sessionId)
            }
        }
        return result
    }

    private func shouldDisplayRealtimeContentItem(_ item: MessageContentItem) -> Bool {
        (showIntermediateMessages || item.type != "intermediate_text" || item.contentItemId?.hasPrefix("subagent_update_") == true)
            && (showReasoningText || item.type != "reasoning_text")
    }

    private func hasVisibleContent(_ message: ChatMessage) -> Bool {
        message.content.contains { item in
            if item.type == "text" || item.type == "intermediate_text" || item.type == "reasoning_text" {
                return item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }

            return item.type == "tool_invocation" || item.url != nil
        } || message.streamingReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || !(message.webSources?.viewableEntries.isEmpty ?? true)
            || !(message.conversationSources?.isEmpty ?? true)
    }

    private func removeDuplicateRealtimeStreamingAssistants(representedBy completedMessage: ChatMessage, preserving preservedIndex: Int) {
        messages = messages.enumerated().filter { index, message in
            guard index != preservedIndex,
                  !message.isUser,
                  message.isPending,
                  isAssistantMessage(message, representedBy: completedMessage.content) else {
                return true
            }

            return false
        }.map(\.element)
    }

    private func isAssistantMessage(_ message: ChatMessage, representedBy content: [MessageContentItem]) -> Bool {
        let visibleItems = message.content.filter { item in
            if item.type == "text" || item.type == "intermediate_text" || item.type == "reasoning_text" {
                return item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }

            return item.type == "tool_invocation"
        }

        guard !visibleItems.isEmpty else {
            return false
        }

        return visibleItems.allSatisfy { item in
            content.contains { completedItem in
                Self.contentItemIdentity(item) != nil && Self.contentItemIdentity(item) == Self.contentItemIdentity(completedItem)
                    || item.type == completedItem.type
                    && item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    && completedItem.text?.contains(item.text ?? "") == true
            }
        }
    }

    private func filteredDisplayContent(_ contentItems: [MessageContentItem]) -> [MessageContentItem] {
        contentItems.filter { item in
            (showIntermediateMessages || item.type != "intermediate_text" || item.contentItemId?.hasPrefix("subagent_update_") == true)
                && (showReasoningText || item.type != "reasoning_text")
        }
    }

    private func makeRunStreamHandlers(
        placeholderId initialPlaceholderId: String,
        conversationId: String,
        existingRunId: String? = nil,
        triggerLocalID: String? = nil,
        companionConsent: UUID? = nil
    ) -> (handlers: RunStreamHandlers, currentPlaceholder: @MainActor () -> String) {
        let generation = runGeneration
        var placeholderId = initialPlaceholderId
        let handlers = RunStreamHandlers(
            onRunCreated: { [weak self] receipt in
                guard let self, receipt.conversationId == conversationId,
                      self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                let runId = receipt.runId
                // Only this exact submission can grant a cue. Resuming an old run never can.
                if existingRunId == nil {
                    self.submittedCompanionConsent = companionConsent
                    self.latestSubmittedRunId = runId
                    self.runExperience.attachRun(runId)
                    if let triggerLocalID {
                        self.updateMessage(id: triggerLocalID) { $0.backendMessageId = receipt.triggerMessageId }
                    }
                }
                self.activeRunId = runId
                self.isStartingRun = false
                self.persistPendingRun(runId: runId, conversationId: conversationId)
                self.updateMessage(id: placeholderId) { message in
                    message.runId = runId
                    message.isPending = true
                }
            },
            onMessageDelta: { [weak self] delta, contentItem in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                self.runExperience.resumed(existingRunId ?? self.activeRunId)
                self.executionPause = nil
                self.updateMessage(id: placeholderId) { message in
                    message.upsertTextDelta(delta, contentItemId: contentItem?.contentItemId)
                    message.isPending = true
                }
            },
            onIntermediateMessageDelta: { [weak self] _, contentItem in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                guard let contentItem else { return }
                self.updateMessage(id: placeholderId) { message in
                    message.upsertContentItem(Self.messageContentItem(from: contentItem))
                    message.isPending = true
                }
            },
            onReasoningDelta: { [weak self] delta in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                self.reasoningText += delta
                self.updateMessage(id: placeholderId) { message in
                    message.streamingReasoningText += delta
                    message.isPending = true
                }
            },
            onReasoningDone: { [weak self] text, contentItem in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                self.updateMessage(id: placeholderId) { message in
                    message.streamingReasoningText = ""
                    message.upsertContentItem(
                        contentItem.map(Self.messageContentItem(from:))
                            ?? MessageContentItem(type: "reasoning_text", text: text, url: nil)
                    )
                    message.isPending = true
                }
            },
            onToolInvocationUpdated: { [weak self] toolInvocation in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                let item = Self.messageContentItem(from: toolInvocation)
                let runId = existingRunId ?? self.activeRunId
                if item.isInteractiveAnswerTool, let runId {
                    // A replay of a saved invocation does not start a new message.
                    if self.messages.contains(where: {
                        $0.runId == runId && $0.backendMessageId != nil && $0.content.contains(item)
                    }) { return }
                    // After message.completed the next answer has no saved owner yet. Bind it
                    // only when a message or the final result supplies its authoritative ID.
                    placeholderId = self.prepareRunContinuation(runId: runId, recoveredMessageId: placeholderId)
                }
                if !ChatMessage.reconcileToolInvocation(item, in: &self.messages, isRealtime: false) {
                    self.updateMessage(id: placeholderId) { $0.upsertContentItem(item) }
                }
                if let runId {
                    if item.status != "requires_approval", item.pendingApproval?.status != .pending {
                        self.runExperience.resumed(runId)
                    }
                    self.reconcileApprovalProgress([item], runId: runId, conversationId: conversationId)
                }
            },
            onMessageCompleted: { [weak self] backendMessageId, content in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                let runId = existingRunId ?? self.activeRunId
                self.runExperience.resumed(runId)
                placeholderId = self.bindRunMessage(placeholderId: placeholderId, backendMessageId: backendMessageId, runId: runId)
                if let content {
                    self.mergeRunContent(content.map(Self.messageContentItem(from:)), into: placeholderId, runId: runId)
                }
                self.updateMessage(id: placeholderId) { message in
                    message.streamingReasoningText = ""
                }
                self.reconcileToolInvocations()
            },
            onApprovalRequired: { [weak self] approval in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                if let existingRunId {
                    self.activeRunId = existingRunId
                    self.persistPendingRun(runId: existingRunId, conversationId: conversationId)
                    self.updateMessage(id: placeholderId) { message in
                        message.runId = existingRunId
                    }
                }
                guard let runId = existingRunId ?? self.activeRunId,
                      let approval = self.approvalState.actionable(approval, runId: runId) else { return }
                self.assignPendingApproval(approval, runId: runId, messageId: placeholderId)
                self.recoveryRunId = nil
                self.isStartingRun = false
                self.updateMessage(id: placeholderId) { message in
                    message.isPending = true
                    message.pendingApproval = approval
                }
                self.schedulePendingApprovalObservation()
            },
            onApprovalApproved: { [weak self] approvalId in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId),
                      let runId = existingRunId ?? self.activeRunId else { return }
                self.recordApprovalAcknowledgment(approvalId, runId: runId, conversationId: conversationId,
                    toolStatus: "approved", tools: self.approvalToolIdentities(approvalId: approvalId, runId: runId))
                self.clearApproval(matching: approvalId, runId: runId)
                self.reconcileToolInvocations()
            },
            onApprovalRejected: { [weak self] approvalId in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId),
                      let runId = existingRunId ?? self.activeRunId else { return }
                self.recordApprovalAcknowledgment(approvalId, runId: runId, conversationId: conversationId,
                    toolStatus: "rejected", tools: self.approvalToolIdentities(approvalId: approvalId, runId: runId))
                self.clearApproval(matching: approvalId, runId: runId)
                self.reconcileToolInvocations()
            },
            onRunCompleted: { [weak self] in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                if let runId = existingRunId ?? self.activeRunId {
                    self.runExperience.resumed(runId)
                    self.settledRunStatuses[runId] = .completed
                }
                self.executionPause = nil
                self.isStartingRun = false
                self.pendingApproval = nil
                self.updatePendingApprovalOnMessage(nil)
            },
            onRunCancelled: { [weak self] in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId),
                      let runId = existingRunId ?? self.activeRunId else { return }
                self.executionPause = nil
                self.settleCancelledRun(runId: runId, conversationId: conversationId, placeholderId: placeholderId)
            },
            onRunFailed: { [weak self] error in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId) else { return }
                if let runId = existingRunId ?? self.activeRunId {
                    if self.runExperience.observing(runId) { self.runExperience.clear() }
                    self.settledRunStatuses[runId] = .failed
                }
                self.isStartingRun = false
                self.pendingApproval = nil
                self.updatePendingApprovalOnMessage(nil)
                self.errorMessage = error
                self.executionPause = nil
            },
            onRunPaused: { [weak self] pause in
                guard let self, self.acceptsRunUpdate(generation, conversationId: conversationId),
                      pause.runId == (existingRunId ?? self.activeRunId) else { return }
                self.executionPause = pause
                self.activeRunId = pause.runId
                self.isStartingRun = false
                self.persistPendingRun(runId: pause.runId, conversationId: conversationId)
                for index in self.messages.indices where self.messages[index].runId == pause.runId {
                    self.messages[index].isPending = false
                }
            }
        )
        return (handlers, { placeholderId })
    }

    private func handleStreamCompletion(
        _ streamResponse: RunChatStreamResponse,
        placeholderId initialPlaceholderId: String,
        conversationId: String
    ) {
        guard isObservingChat, chatId == conversationId,
              activeRunId == nil || activeRunId == streamResponse.runId else { return }
        let placeholderId = bindRunMessage(placeholderId: initialPlaceholderId, backendMessageId: streamResponse.resultMessageId, runId: streamResponse.runId)
        updateMessage(id: placeholderId) { message in
            message.webSources = streamResponse.result?.message?.webSources ?? streamResponse.webSources ?? message.webSources
            message.conversationSources = streamResponse.result?.message?.conversationSources ?? streamResponse.conversationSources ?? message.conversationSources
            message.sequence = streamResponse.result?.message?.sequence ?? message.sequence
        }
        mergeRunContent(streamResponse.content.map(Self.messageContentItem(from:)), into: placeholderId,
                        runId: streamResponse.runId, isRunSummary: true)
        defer { reconcileToolInvocations() }
        isStartingRun = false

        switch streamResponse.finalStatus {
        case .completed:
            executionPause = nil
            runExperience.completed(run: streamResponse.runId, messageID: streamResponse.resultMessageId)
            settledRunStatuses[streamResponse.runId] = .completed
            // Earlier saved answers in a multi-message run can now sync against their own IDs.
            for index in messages.indices where messages[index].runId == streamResponse.runId
                && messages[index].isPending && messages[index].backendMessageId != nil
                && messages[index].content.contains(where: \.isCompletedAnswer) {
                messages[index].isPending = false
            }
            clearPendingRun(conversationId: conversationId)
            activeRunId = nil
            pendingApproval = nil
            updateMessage(id: placeholderId) { message in
                if streamResponse.content.isEmpty {
                    message.replaceTextContent(with: streamResponse.text)
                }
                message.streamingReasoningText = ""
                message.isPending = false
                message.backendMessageId = streamResponse.resultMessageId ?? message.backendMessageId
                message.pendingApproval = nil
            }
        case .paused:
            executionPause = streamResponse.pause
            activeRunId = streamResponse.runId
            persistPendingRun(runId: streamResponse.runId, conversationId: conversationId)
            updateMessage(id: placeholderId) { message in
                message.isPending = false
                message.isIncomplete = true
                message.backendMessageId = streamResponse.resultMessageId ?? message.backendMessageId
            }
        case .waitingForApproval:
            activeRunId = streamResponse.runId
            assignPendingApproval(approvalState.actionable(streamResponse.pendingApproval, runId: streamResponse.runId), runId: streamResponse.runId, messageId: placeholderId)
            persistPendingRun(runId: streamResponse.runId, conversationId: conversationId)
            updateMessage(id: placeholderId) { message in
                message.runId = streamResponse.runId
                message.backendMessageId = streamResponse.resultMessageId ?? message.backendMessageId
                let hasOrderedReasoning = message.content.contains { $0.type == "reasoning_text" }
                if !hasOrderedReasoning,
                   !streamResponse.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    message.streamingReasoningText = streamResponse.reasoningText
                } else if hasOrderedReasoning {
                    message.streamingReasoningText = ""
                }
                message.isPending = pendingApproval != nil
                message.pendingApproval = pendingApproval
            }
            recoveryRunId = pendingApproval == nil && streamResponse.pendingApproval != nil ? streamResponse.runId : nil
            schedulePendingApprovalObservation()
        case .cancelled:
            clearPendingRun(conversationId: conversationId)
            updateMessage(id: placeholderId) { message in
                message.backendMessageId = streamResponse.resultMessageId ?? message.backendMessageId
                if streamResponse.content.isEmpty && !streamResponse.text.isEmpty {
                    message.replaceTextContent(with: streamResponse.text)
                }
            }
            settleCancelledRun(runId: streamResponse.runId, conversationId: conversationId, placeholderId: placeholderId)
        case .failed:
            executionPause = nil
            if runExperience.observing(streamResponse.runId) { runExperience.clear() }
            settledRunStatuses[streamResponse.runId] = .failed
            clearPendingRun(conversationId: conversationId)
            activeRunId = nil
            pendingApproval = nil

            let failureMessage = streamResponse.result?.errorMessage
                ?? streamResponse.terminalPayload?.objectValue?["errorMessage"]?.stringValue
                ?? streamResponse.terminalPayload?.objectValue?["error"]?.stringValue
                ?? streamResponse.terminalPayload?.objectValue?["message"]?.stringValue
                ?? failureMessage(
                    code: streamResponse.result?.errorCode
                        ?? streamResponse.terminalPayload?.objectValue?["errorCode"]?.stringValue
                        ?? streamResponse.terminalPayload?.objectValue?["code"]?.stringValue,
                    retryable: streamResponse.result?.errorRetryable
                        ?? streamResponse.terminalPayload?.objectValue?["errorRetryable"]?.boolValue
                        ?? streamResponse.terminalPayload?.objectValue?["retryable"]?.boolValue
                )

            settleFailedAssistantPlaceholder(
                placeholderId: placeholderId,
                streamResponse: streamResponse
            )
            errorMessage = failureMessage
        }
    }

    private func settleFailedAssistantPlaceholder(
        placeholderId: String,
        streamResponse: RunChatStreamResponse
    ) {
        guard let index = messages.firstIndex(where: { $0.id == placeholderId }) else {
            return
        }

        let completedContent = filteredDisplayContent(messages[index].content)
        let existingContent = messages[index].content
        let fallbackText = streamResponse.content.isEmpty ? streamResponse.text.trimmingCharacters(in: .whitespacesAndNewlines) : ""

        if completedContent.isEmpty,
           existingContent.allSatisfy({ ($0.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
           fallbackText.isEmpty,
           messages[index].webSources?.viewableEntries.isEmpty ?? true,
           messages[index].conversationSources?.isEmpty ?? true,
           messages[index].streamingReasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.remove(at: index)
            return
        }

        messages[index].backendMessageId = streamResponse.resultMessageId
        if !completedContent.isEmpty {
            messages[index].content = Self.mergeCompletedContent(
                existingContent: existingContent,
                nextContent: completedContent
            )
        } else if !fallbackText.isEmpty {
            messages[index].upsertContentItem(
                MessageContentItem(type: "text", text: fallbackText, url: nil, contentItemId: "gaia_text_1")
            )
        }
        messages[index].streamingReasoningText = ""
        messages[index].isPending = false
        messages[index].isIncomplete = true
        messages[index].pendingApproval = nil
    }

    private func failureMessage(from snapshot: RunRecoveryResponse) -> String {
        if let message = snapshot.errorMessage,
           !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }

        return failureMessage(code: snapshot.errorCode, retryable: snapshot.errorRetryable)
    }

    private func failureMessage(code: String?, retryable: Bool?) -> String {
        switch code {
        case "llm_context_window_exceeded":
            return "The selected model does not have enough context for this request. Reduce the conversation or enabled tools, or choose a larger-context model."
        case "llm_response_incomplete":
            return "The model response ended before it completed. Please try again."
        case "provider_rate_limited":
            return "The model provider is temporarily rate limited. Please try again shortly."
        case "provider_request_rejected":
            return "The model provider rejected this request. Review the selected model and request settings."
        case "provider_unavailable":
            return "The selected model provider is temporarily unavailable. Please try again."
        case "provider_timeout":
            return "The model provider did not respond in time. Please try again."
        case "operation_cancelled":
            return "The operation was cancelled."
        default:
            return retryable == false
                ? "GAIA could not complete this response."
                : "GAIA could not complete this response. Please try again."
        }
    }

    private func updatePendingApprovalOnMessage(_ approval: PendingRunApproval?) {
        guard let index = messages.lastIndex(where: { !$0.isUser && ($0.isPending || $0.pendingApproval != nil) }) else {
            return
        }

        messages[index].pendingApproval = approval
    }

    private func contentItems(from partialMessage: RunRecoveryPartialMessage?) -> [MessageContentItem] {
        guard let partialMessage else {
            return []
        }

        return partialMessage.contentItems.map(Self.messageContentItem(from:))
    }

    private static func messageContentItem(from item: RunContentItem) -> MessageContentItem {
        MessageContentItem(
            type: item.type,
            text: item.text,
            url: item.url,
            contentItemId: item.contentItemId,
            toolInvocationId: item.toolInvocationId,
            toolId: item.toolId,
            functionName: item.functionName,
            status: item.status,
            displayArguments: item.displayArguments,
            displayResult: item.displayResult,
            pendingApproval: item.pendingApproval,
            mediaId: item.mediaId, fileName: item.fileName, mimeType: item.mimeType,
            fileSize: item.fileSize, urlExpiresAt: item.urlExpiresAt
        )
    }

    private static func contentItemIdentity(_ item: MessageContentItem) -> String? {
        if let reference = SavedImageReference(item) { return "image:\(reference.mediaId)" }
        if item.type == "text" {
            return item.contentItemId.map { "text:\($0)" }
        }

        if item.type == "reasoning_text" {
            if let contentItemId = item.contentItemId {
                return "reasoning_text:\(contentItemId)"
            }
            return item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? "reasoning_text:\(item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")"
                : nil
        }

        if item.type == "intermediate_text" {
            if let contentItemId = item.contentItemId {
                return "intermediate_text:\(contentItemId)"
            }
            return item.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? "intermediate_text:\(item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")"
                : nil
        }

        if item.type == "tool_invocation" {
            if let toolInvocationId = item.toolInvocationId {
                return "tool_invocation:\(toolInvocationId)"
            }
            if let contentItemId = item.contentItemId {
                return "tool_invocation_content:\(contentItemId)"
            }
        }

        return nil
    }

    private static func mergeCompletedContent(
        existingContent: [MessageContentItem],
        nextContent: [MessageContentItem]
    ) -> [MessageContentItem] {
        ChatMessage.mergeCompletedContent(existingContent: existingContent, nextContent: nextContent)
    }
    
    func stopReadAloud() {
        readAloudGeneration = UUID()
        readAloudTask?.cancel()
        readAloudTask = nil
        isPreparingReadAloud = false
        readAloudMessageId = nil
        audioService.stopAudio()
    }

    func fetchSpeech(for text: String, voiceName: String, platform: String, messageId: String? = nil) {
        stopReadAloud()
        guard !VoiceSessionManager.hasActiveCall else { return }
        VoiceRecordingPlayer.stopCurrent()
        let expected = readAloudGeneration
        readAloudMessageId = messageId
        isPreparingReadAloud = true
        readAloudTask = Task {
            defer {
                if readAloudGeneration == expected {
                    isPreparingReadAloud = false
                    readAloudTask = nil
                }
            }
            do {
                let data = try await speechService?.fetchSpeech(from: text, voiceName: voiceName, platform: platform)
                try Task.checkCancellation()
                guard readAloudGeneration == expected, !VoiceSessionManager.hasActiveCall else { return }
                guard let data else { throw ErrorResponse(error: "Speech data is unavailable") }
                audioService.playAudio(from: data)
            } catch is CancellationError {
                // Cancellation needs no error message.
            } catch {
                guard readAloudGeneration == expected else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    struct ConversationModelSnapshot: Equatable {
        let id: String
        let model: String
        let assistantId: String?
        let projectId: String?
        let version: Int?
        let fresh: Bool?

        init(_ chat: Chat) {
            id = chat.id
            model = chat.model
            assistantId = chat.assistantId
            projectId = chat.projectId
            version = chat.summaryVersion
            fresh = chat.fresh
        }
    }

    func observeConversationModel(_ incoming: ConversationModelSnapshot) {
        guard incoming.id == chatId else { return }
        if let version = observedModel?.version, let next = incoming.version, next < version { return }
        if let previous = awaitingModelEchoAfter, incoming.model != selectedModel {
            // A snapshot started before the PATCH can still come back after its response.
            if incoming == previous { return }
            if let old = previous.version, let next = incoming.version, next <= old { return }
        }
        observedModel = incoming
        if !isChangingChatModel {
            awaitingModelEchoAfter = nil
            selectedModel = incoming.model
        }
    }

    func setDraftModelIfNeeded(_ defaultModel: String) {
        if chatId == nil, draftAssistant == nil, !choseDraftModel { selectedModel = defaultModel }
    }

    @discardableResult
    func chooseChatModel(_ id: String) async -> Bool {
        chatModelChangeError = nil
        guard canChangeChatModel, imageChatModels.contains(where: { $0.id == id }) else { return false }
        guard id != selectedModel else { return true }
        guard let chatId else {
            selectedModel = id
            choseDraftModel = true
            return true
        }
        guard let conversationService, let previous = observedModel else { return false }
        let generation = viewGeneration
        isChangingChatModel = true
        defer { if viewGeneration == generation { isChangingChatModel = false } }
        do {
            try await conversationService.updateChatModel(chatId: chatId, model: id)
            guard viewGeneration == generation, self.chatId == chatId else { return false }
            guard let current = observedModel, current.assistantId == nil else {
                selectedModel = observedModel?.model ?? previous.model
                return false
            }
            let previousSwitchPending = awaitingModelEchoAfter != nil && current.model != selectedModel
            awaitingModelEchoAfter = current.model == id ? nil : current
            selectedModel = id
            if previousSwitchPending {
                // Two writes overtook the summary stream. Read the current version so a late
                // intermediate model cannot undo this choice, but newer device changes still apply.
                let latest = try? await conversationService.fetchChat(chatId: chatId)
                guard viewGeneration == generation, self.chatId == chatId else { return false }
                if let latest { observeConversationModel(.init(latest)) }
                if let confirmed = observedModel, confirmed != current {
                    awaitingModelEchoAfter = nil
                    selectedModel = confirmed.model
                }
            }
            return true
        } catch {
            guard viewGeneration == generation, self.chatId == chatId else { return false }
            // A previous successful switch can still be waiting for its conversation summary.
            if let current = observedModel, current != previous { selectedModel = current.model }
            chatModelChangeError = "Couldn’t save the model for this chat. Try again."
            return false
        }
    }

    private func emitLocalUserActivity(
        conversationId: String,
        title: String,
        createdAt: String?,
        onLocalUserActivity: ((LocalConversationActivity) -> Void)?
    ) {
        let activityAt = Self.localActivityTimestampFormatter.string(from: Date())
        onLocalUserActivity?(
            LocalConversationActivity(
                conversationId: conversationId,
                title: title,
                model: selectedModel,
                activityAt: activityAt,
                createdAt: createdAt ?? activityAt,
                assistantId: currentAssistantContextId
            )
        )
    }

    private var currentAssistantContextId: String? {
        draftAssistant?.id ?? pendingConversationAssistantId ?? resolvingAssistantId ?? activeAssistant?.id
    }

    private static let localActivityTimestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
