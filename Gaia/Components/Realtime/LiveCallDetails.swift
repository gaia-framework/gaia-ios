import GaiaSDK
import SwiftUI
import PhotosUI
import UIKit

struct LiveCallDetails: View {
    @ObservedObject var session: LiveVoiceSession
    let services: ServiceBundle
    @ObservedObject private var tasks: VoiceTaskReview
    @ObservedObject private var subagents: SubagentActivityModel
    @State private var selectedSubagentParent: SubagentInspectionSelection?
    @StateObject private var player = VoiceRecordingPlayer()
    enum Page: String, CaseIterable { case conversation = "Conversation", activity = "Run activity" }
    @State private var page: Page
    @State private var composerExpanded = false
    @State private var showingSavedAudio = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var text = ""
    @FocusState private var composerFocused: Bool
    @State private var inputError: String?
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var loadingImages = false
    @State private var exportTask: Task<Void, Never>?
    @State private var exported: VoiceExportFile?
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var exportError: String?

    init(session: LiveVoiceSession, services: ServiceBundle, initialPage: Page = .conversation) {
        _page = State(initialValue: initialPage)
        self.session = session
        self.services = services
        _tasks = ObservedObject(wrappedValue: session.tasks)
        _subagents = ObservedObject(wrappedValue: session.subagents)
    }

    private var active: Bool { session.state.connection == .active }
    private var audioOpen: Bool { [.connecting, .active, .recovering, .closing].contains(session.state.connection) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(active ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(connectionLabel).font(.subheadline.weight(.semibold))
                    Spacer()
                    if session.state.recordingActive {
                        Label("Recording", systemImage: "record.circle.fill").font(.caption).foregroundStyle(.red)
                    }
                }
                if session.state.restoredContext && active {
                    Text("Reconnected with your conversation restored.").font(.caption).foregroundStyle(VoiceDetailStyle.secondaryText)
                }
                if let warning = session.state.recordingWarning {
                    Label(warning == "Some audio could not be saved. Check recordings for gaps." ? "Some audio wasn’t saved." : warning, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(VoiceDetailStyle.attention)
                }
                if let error = session.state.error {
                    Text(error).font(.footnote).foregroundStyle(session.state.connection == .recovering ? Color.secondary : .red)
                }
            }.padding(.horizontal, 20).padding(.top, 8)
            Group {
                if typeSize.isAccessibilitySize {
                    Menu {
                        pagePicker
                    } label: {
                        HStack(spacing: 12) {
                            Text(page.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Call details")
                    .accessibilityValue(page.rawValue)
                    .accessibilityIdentifier("voice.details.page.menu")
                }
                else { pagePicker.pickerStyle(.segmented) }
            }.padding(.horizontal, 20).padding(.vertical, 12)
            Group {
                switch page {
                case .conversation: conversation
                case .activity:
                    VoiceActivityView(session: session, services: services) { parentRunId in
                        if let conversationId = session.state.conversationId {
                            selectedSubagentParent = SubagentInspectionSelection(conversationId: conversationId, parentRunId: parentRunId)
                        }
                    }
                }
            }
        }
        .navigationDestination(isPresented: $showingSavedAudio) {
            recordings
                .navigationTitle("Saved audio")
                .navigationBarTitleDisplayMode(.inline)
                .modifier(LiveCallControlsInset(session: session))
        }
        .navigationDestination(item: $selectedSubagentParent) { selection in
            SubagentOverviewView(activity: subagents, selection: selection, services: services,
                audioPlaybackAllowed: !audioOpen, ownsDiscovery: false, parentTaskTitle: { parent in
                    let title = tasks.items.first { $0.id == parent.id }?.title
                    return title == "Task" ? nil : title
                })
                .modifier(LiveCallControlsInset(session: session))
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    DeskView(client: services.integrationService.apiClient)
                        .modifier(LiveCallControlsInset(session: session))
                } label: {
                    Label("Review in Desk", systemImage: "tray.full")
                }
                .accessibilityIdentifier("desk.voice")
            }
            if !session.state.recordings.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Saved audio & details", systemImage: "waveform") { showingSavedAudio = true }
                            .accessibilityIdentifier("voice.recordings.open")
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("More call options")
                    .accessibilityIdentifier("voice.details.more")
                }
            }
        }
        .modifier(LiveCallControlsInset(session: session))
        .onChange(of: showingSavedAudio) { _, _ in player.stop() }
        .onChange(of: session.state.conversationId) { _, _ in selectedSubagentParent = nil }
        .navigationTitle("Call details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .bottomBar)
        .toolbarBackground(.visible, for: .bottomBar)
        .sheet(item: $exported, onDismiss: clearExport) { file in
            VoiceExportShareSheet(url: file.url) { clearExport() }
        }
        .onChange(of: audioOpen) { _, opened in if opened { player.stop() } }
        .task(id: selectedPhotos) {
            guard !selectedPhotos.isEmpty else { return }
            loadingImages = true
            defer { loadingImages = false }
            do {
                var loaded: [UIImage] = []
                for item in selectedPhotos {
                    guard let bytes = try await item.loadTransferable(type: Data.self), bytes.count <= 8 * 1024 * 1024,
                          let image = UIImage(data: bytes) else { throw VoiceProtocolError.invalidImage }
                    try Task.checkCancellation()
                    loaded.append(image)
                }
                images = loaded; inputError = nil
            } catch { if !Task.isCancelled { inputError = error.localizedDescription } }
        }
        .onChange(of: session.state.sessionId) { _, _ in images = []; selectedPhotos = []; text = ""; exportTask?.cancel(); clearExport() }
        .onDisappear { player.stop(); exportTask?.cancel(); clearExport() }
        .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in exportTask?.cancel(); clearExport() }
    }

    private var connectionLabel: String {
        switch session.state.connection {
        case .active: return session.state.muted ? "Microphone muted" : "Call active"
        case .recovering: return "Reconnecting"
        case .closed: return "Call ended"
        case .closing: return "Ending call"
        case .failed: return "Call interrupted"
        case .connecting: return "Connecting"
        case .idle: return "Ready"
        }
    }

    private var pagePicker: some View {
        Picker("Call details", selection: $page) {
            ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.accessibilityIdentifier("voice.details.pages")
    }

    private var conversation: some View {
        List {
            callRecording
            recordingFeedback
            if active && session.state.textContext {
                Section {
                    DisclosureGroup("Send text or images", isExpanded: $composerExpanded) {
                        TextField("Message, correction, or image question", text: $text, axis: .vertical)
                            .lineLimit(2...5).focused($composerFocused).disabled(session.state.pendingText)
                            .accessibilityIdentifier("voice.details.message")
                        if !images.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(spacing: 12) {
                                    ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                                        VStack(spacing: 6) {
                                            Image(uiImage: image).resizable().scaledToFill().frame(width: 72, height: 72).clipped()
                                                .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("Attached image \(index + 1)")
                                            Button("Remove") {
                                                images.remove(at: index)
                                                if selectedPhotos.indices.contains(index) { selectedPhotos.remove(at: index) }
                                            }.font(.caption).buttonStyle(.borderless)
                                                .disabled(loadingImages || session.state.pendingText)
                                        }
                                    }
                                }
                            }
                        }
                        Group {
                            if typeSize.isAccessibilitySize {
                                VStack(alignment: .leading, spacing: 16) { imagePicker; sendButton }
                            } else {
                                ViewThatFits(in: .horizontal) {
                                    HStack { imagePicker; Spacer(minLength: 12); sendButton }
                                    VStack(alignment: .leading, spacing: 12) { imagePicker; sendButton }
                                }
                            }
                        }.buttonStyle(.borderless)
                        if let inputError { Text(inputError).font(.footnote).foregroundStyle(.red) }
                    }
                } footer: {
                    Text("Send a message or images. Task results appear in Run activity.").font(.footnote).foregroundStyle(VoiceDetailStyle.secondaryText)
                }
            }
            Section {
                if session.state.captionRows.isEmpty {
                    VoiceDetailEmptyState(title: active ? "Ready to listen" : "No captions", systemImage: "text.bubble",
                        message: active ? "Your words and GAIA’s replies appear here as you talk." : "This call has no saved transcript.")
                }
                ForEach(session.state.captionRows) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(entry.speaker == "user" ? "You" : "GAIA", systemImage: entry.speaker == "user" ? "person.crop.circle" : "sparkles")
                            .font(.caption.weight(.semibold)).foregroundStyle(VoiceDetailStyle.secondaryText)
                        Text(entry.text)
                            .font(.body)
                            .foregroundStyle(entry.isPreview ? VoiceDetailStyle.secondaryText : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }.padding(.vertical, 4).accessibilityIdentifier("voice.caption.\(entry.id)")
                }
            } header: {
                Text("Captions").font(.subheadline.weight(.semibold)).foregroundStyle(VoiceDetailStyle.secondaryText)
            }
            Section {
                DisclosureGroup("Connection details") {
                    LabeledContent("Connection", value: connectionLabel)
                    LabeledContent("Microphone", value: session.state.muted ? "Muted" : "On")
                    LabeledContent("Output", value: session.state.outputMuted ? "Muted" : "On")
                    LabeledContent("Input level", value: "\(Int(min(max(session.state.inputLevel, 0), 1) * 100))%")
                    LabeledContent("GAIA audio", value: "\(Int(min(max(session.state.outputLevel, 0), 1) * 100))%")
                }.foregroundStyle(VoiceDetailStyle.secondaryText)
            }
        }.listStyle(.insetGrouped).font(.body)
    }

    private var imagePicker: some View {
        PhotosPicker(selection: $selectedPhotos, maxSelectionCount: 4, matching: .images) {
            composerActionLabel(loadingImages ? "Loading…" : "Attach images", icon: "photo.badge.plus")
        }.disabled(loadingImages || session.state.pendingText)
    }

    private var sendButton: some View {
        Button { Task { await sendText() } } label: {
            composerActionLabel(session.state.pendingText ? "Sending…" : "Send", icon: "arrow.up.circle.fill")
        }.disabled(loadingImages || session.state.pendingText || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty))
            .accessibilityIdentifier("voice.details.send")
    }

    private func composerActionLabel(_ title: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
    }

    @ViewBuilder private var callRecording: some View {
        let segments = recordingSegments("full_call")
        if (audioOpen && session.state.recordingAllowed) || !segments.isEmpty {
            Section {
                if audioOpen && session.state.recordingAllowed {
                    Toggle("Record full call", isOn: Binding(get: { session.state.recordingActive }, set: session.setRecording))
                        .disabled(!active).accessibilityIdentifier("voice.recording.toggle")
                }
                if !segments.isEmpty {
                    recordingActions("full_call", segments: segments)
                    if audioOpen {
                        Text("Playback is available after the call ends.")
                            .font(.footnote).foregroundStyle(VoiceDetailStyle.secondaryText)
                    }
                }
            } header: {
                Text("Call recording").font(.subheadline.weight(.semibold)).foregroundStyle(VoiceDetailStyle.secondaryText)
            } footer: {
                Text(audioOpen ? "Off by default. Saves both voices once recording starts; earlier audio isn’t included." : "Includes both voices while recording was on.").font(.footnote).foregroundStyle(VoiceDetailStyle.secondaryText)
            }
        }
    }

    private var recordings: some View {
        List {
            ForEach(["full_call", "assistant"], id: \.self) { kind in
                recordingGroup(kind)
            }
            if session.state.recordings.isEmpty {
                ContentUnavailableView("No saved audio", systemImage: "waveform")
            }
            recordingFeedback
        }.listStyle(.insetGrouped).font(.body)
    }

    @ViewBuilder private var recordingFeedback: some View {
        if exporting {
            Section {
                Label("Preparing recording…", systemImage: "square.and.arrow.up")
                Button("Cancel sharing", role: .cancel) { exportTask?.cancel() }
                    .accessibilityIdentifier("voice.recordings.export.cancel")
            }
        }
        if let notice = player.notice { Section { Text(notice).font(.footnote) } }
        if let error = player.error ?? exportError { Section { Text(error).foregroundStyle(.red) } }
    }

    private func recordingSegments(_ kind: String) -> [VoiceRecording] {
        session.state.recordings.filter { $0.kind == kind }
            .sorted { $0.epoch == $1.epoch ? $0.index < $1.index : $0.epoch < $1.epoch }
    }

    @ViewBuilder private func recordingActions(_ kind: String, segments: [VoiceRecording]) -> some View {
        let ids = segments.compactMap(\.mediaId)
        let playing = player.mediaId.map { ids.contains($0) } ?? false
        Button {
            if playing || player.preparing { player.stop() }
            else { Task { await player.play(ids, service: services.mediaLibraryService) } }
        } label: {
            let playbackAction: LocalizedStringKey = if playing {
                "Stop playback"
            } else if player.preparing { "Cancel loading" } else { "Play recording" }
            Label(playbackAction, systemImage: playing || player.preparing ? "stop.fill" : "play.fill")
        }.disabled(audioOpen || ids.isEmpty).accessibilityIdentifier("voice.recordings.play.\(kind)")
        Button { export(kind) } label: { Label("Share recording", systemImage: "square.and.arrow.up") }
            .disabled(exporting || ids.isEmpty).accessibilityIdentifier("voice.recordings.export.\(kind)")
        if segments.contains(where: { $0.status == "partial" || $0.status == "failed" }) {
            Label("Incomplete recording", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(VoiceDetailStyle.attention)
        }
    }

    @ViewBuilder private func recordingGroup(_ kind: String) -> some View {
        let segments = recordingSegments(kind)
        if !segments.isEmpty {
            Section {
                recordingActions(kind, segments: segments)
                DisclosureGroup("Recording details") {
                    ForEach(segments) { recording in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Part \(recording.index + 1) · \(recording.status.capitalized)")
                            ForEach(Array(recording.gaps.enumerated()), id: \.offset) { _, gap in
                                Text(recordingGapSummary(gap, in: recording))
                                    .font(.caption).foregroundStyle(VoiceDetailStyle.secondaryText)
                            }
                            if let mediaId = recording.mediaId {
                                Button(player.mediaId == mediaId ? "Stop segment" : "Play segment") {
                                    if player.mediaId == mediaId { player.stop() }
                                    else { Task { await player.play(mediaId, service: services.mediaLibraryService) } }
                                }.disabled(audioOpen)
                            }
                        }.padding(.vertical, 4)
                    }
                    if kind == "assistant" {
                        Text("Saved GAIA replies can differ from audio heard live when playback was interrupted or muted.")
                            .font(.footnote).foregroundStyle(VoiceDetailStyle.secondaryText)
                    }
                }
            } header: {
                Text(kind == "full_call" ? "Call recording" : "GAIA audio").font(.subheadline.weight(.semibold)).foregroundStyle(VoiceDetailStyle.secondaryText)
            } footer: {
                Text(kind == "full_call" ? "Includes both voices while recording was on." : "GAIA’s replies, saved separately from the full call.").font(.footnote).foregroundStyle(VoiceDetailStyle.secondaryText)
            }
        }
    }

    private func recordingTime(_ milliseconds: Double) -> String {
        let seconds = Int(max(0, milliseconds) / 1_000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func recordingGapSummary(_ gap: VoiceRecording.Gap, in recording: VoiceRecording) -> String {
        let milliseconds = max(0, gap.endMs - gap.startMs)
        let duration = milliseconds < 1_000 ? "\(Int(milliseconds.rounded())) ms" : String(format: "%.1f s", milliseconds / 1_000)
        return "Audio gap at \(recordingTime(gap.startMs - recording.startMs)) (\(duration))"
    }

    private func export(_ kind: String) {
        guard let id = session.state.sessionId else { return }
        exporting = true; exportError = nil
        exportTask = Task {
            defer { exporting = false }
            do {
                let url = try await services.voiceService.exportRecordings(id, kind: kind)
                if Task.isCancelled { try? FileManager.default.removeItem(at: url); return }
                exportURL = url
                exported = VoiceExportFile(url: url)
            } catch { if !Task.isCancelled { exportError = "Recording export failed. Try again." } }
        }
    }

    private func clearExport() {
        // SwiftUI clears the sheet item before onDismiss. Keep the owned URL
        // separately so cancelling the system share sheet still removes the ZIP.
        if let exportURL { try? FileManager.default.removeItem(at: exportURL) }
        exportURL = nil
        exported = nil
    }

    private func sendText() async {
        let submitted = text
        let submittedImages = images
        do {
            try await session.sendText(submitted, imageDataUrls: submittedImages.map(voiceImageDataUrl))
            if text == submitted { text = "" }
            images.removeAll { image in submittedImages.contains { $0 === image } }; selectedPhotos = []
            inputError = nil
            composerFocused = false
        } catch { inputError = "Delivery was not confirmed. Check the conversation before sending again." }
    }


}

private struct VoiceExportFile: Identifiable { let id = UUID(); let url: URL }
private struct VoiceExportShareSheet: UIViewControllerRepresentable {
    let url: URL
    let completed: () -> Void
    func makeUIViewController(context _: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in completed() }
        return controller
    }
    func updateUIViewController(_: UIActivityViewController, context _: Context) { /* Configuration is fixed for this presentation. */ }
}


/// Reserves space for controls instead of letting a floating toolbar cover the list.
struct LiveCallControlsInset: ViewModifier {
    @ObservedObject var session: LiveVoiceSession

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if [.connecting, .active, .recovering].contains(session.state.connection) {
                LiveCallDetailControls(session: session)
            }
        }
        .toolbar {
            ToolbarItem(placement: .keyboard) {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                } label: { Image(systemName: "keyboard.chevron.compact.down") }
                .accessibilityLabel("Hide keyboard").accessibilityIdentifier("voice.keyboard.hide")
            }
        }
    }
}

private struct LiveCallDetailControls: View {
    @ObservedObject var session: LiveVoiceSession
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    private var active: Bool { session.state.connection == .active }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            Group {
                if typeSize.isAccessibilitySize && heightClass != .compact {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) { microphone; output }
                        end
                    }
                } else {
                    HStack(spacing: 12) { microphone; output; end }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Color(uiColor: .systemGroupedBackground))
    }

    private var microphone: some View {
        Button { session.setMuted(!session.state.muted) } label: {
            Label(session.state.muted ? "Unmute microphone" : "Mute microphone",
                  systemImage: session.state.muted ? "mic.slash.fill" : "mic.fill")
                .labelStyle(.iconOnly).font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.bordered)
            .tint(.primary)
            .accessibilityValue(session.state.muted ? "Muted" : "On")
            .accessibilityIdentifier("voice.details.microphone").disabled(!active)
    }

    private var output: some View {
        Button { session.setOutputMuted(!session.state.outputMuted) } label: {
            Label(session.state.outputMuted ? "Unmute output" : "Mute output",
                  systemImage: session.state.outputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .labelStyle(.iconOnly).font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.bordered)
            .tint(.primary)
            .accessibilityValue(session.state.outputMuted ? "Muted" : "On")
            .accessibilityIdentifier("voice.details.output").disabled(!active)
    }

    private var end: some View {
        Button(role: .destructive) { session.end() } label: {
            Group {
                if heightClass == .compact {
                    Label("End Call", systemImage: "phone.down.fill").labelStyle(.iconOnly)
                } else {
                    Text("End Call")
                }
            }.font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }.buttonStyle(.borderedProminent).tint(VoiceDetailStyle.destructive)
            .foregroundStyle(.white).accessibilityIdentifier("voice.details.end")
    }
}

struct VoiceDetailEmptyState: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.title).foregroundStyle(VoiceDetailStyle.secondaryText)
                .accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(.primary)
            Text(message).font(.subheadline).foregroundStyle(VoiceDetailStyle.secondaryText)
        }.fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 24)
    }
}

/// Readable supporting text and destructive controls in both call appearances.
enum VoiceDetailStyle {
    static let secondaryText = Color.primary.opacity(0.7)
    static let attention = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.65, blue: 0.25, alpha: 1)
            : UIColor(red: 0.55, green: 0.26, blue: 0, alpha: 1)
    })
    static let destructive = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.85, green: 0.12, blue: 0.18, alpha: 1)
            : UIColor(red: 0.72, green: 0.08, blue: 0.13, alpha: 1)
    })
}
