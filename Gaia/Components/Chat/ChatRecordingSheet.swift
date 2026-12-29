import AVFoundation
import Combine
import SwiftUI
import UIKit

struct ChatRecordingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var chat: ChatViewModel
    @StateObject private var recording = ChatAttachmentRecording()
    @State private var attaching = false
    @State private var importIssue: String?

    private var canStart: Bool { scenePhase == .active && recording.phase == .opening }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    switch recording.phase {
                    case .opening:
                        ProgressView("Opening microphone…")
                    case .permissionDenied:
                        Label("Microphone access is off", systemImage: "mic.slash").font(.headline)
                        Text("Allow microphone access in Settings to record an audio attachment.")
                        if let settings = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: settings)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("chat.record.settings")
                        }
                    case .unavailable(let reason):
                        Text(reason)
                        Button("Start recording", systemImage: "mic", action: recording.retry)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("chat.record.retry")
                    case .recording(let start, let limit):
                        recordingControls(start: start, limit: limit)
                    case .review(let duration, let interrupted):
                        reviewControls(duration: duration, interrupted: interrupted)
                    case .discarded:
                        EmptyView()
                    }
                }
                .multilineTextAlignment(.center)
                .lineLimit(nil)
                .controlSize(.large)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Record audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(attaching)
                }
            }
            .task(id: canStart) { @MainActor in
                guard canStart else { return }
                chat.stopReadAloud()
                VoiceRecordingPlayer.stopCurrent()
                await recording.start(maximumSeconds: chat.attachmentLimits.recordingSeconds)
            }
            .task(id: attaching) { @MainActor in
                guard attaching else { return }
                defer { attaching = false }
                guard let url = recording.recordedURL else {
                    importIssue = "This recording is unavailable. Cancel and record again."
                    return
                }
                let imported = await chat.importMedia([url], kind: .audio)
                guard !Task.isCancelled else { return }
                if imported { dismiss() } else {
                    importIssue = chat.errorMessage ?? "Couldn’t attach this recording."
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { recording.interrupt() }
                if phase == .active, AVAudioApplication.shared.recordPermission == .granted {
                    recording.permissionRestored()
                }
            }
            .onReceive(ChatAudioInterruption.events) { _ in recording.interrupt() }
            .onReceive(NotificationCenter.default.publisher(for: .gaiaSessionEnding)) { _ in
                recording.discard()
                dismiss()
            }
            .onDisappear { recording.discard() }
        }
        .interactiveDismissDisabled(attaching)
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityAction(.escape, cancel)
    }

    private func cancel() {
        guard !attaching else { return }
        recording.discard()
        dismiss()
    }

    private func recordingControls(start: Date, limit: Int) -> some View {
        Group {
            Label("Recording audio", systemImage: "waveform").font(.headline)
            Text(start, style: .timer)
                .font(.largeTitle.monospacedDigit())
                .accessibilityIdentifier("chat.record.elapsed")
            let length = Duration.seconds(limit).formatted(.units(allowed: [.minutes, .seconds]))
            Text("Recording stops after \(length).").font(.footnote).foregroundStyle(.secondary)
            Button("Stop recording", systemImage: "stop.fill") { recording.finish() }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .accessibilityIdentifier("chat.record.stop")
        }
    }

    private func reviewControls(duration: TimeInterval, interrupted: Bool) -> some View {
        Group {
            Label(interrupted ? "Recording interrupted" : "Recording ready", systemImage: "waveform")
                .font(.headline)
            Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                .font(.title.monospacedDigit())
                .accessibilityLabel(Duration.seconds(duration).formatted(.units(
                    allowed: [.minutes, .seconds], width: .wide)))
            if interrupted {
                Text("Listen to the saved portion before attaching it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let issue = importIssue ?? recording.playbackIssue {
                Text(issue).font(.footnote).foregroundStyle(.secondary)
            }
            Button(recording.isPlaying ? "Stop playback" : "Play recording",
                   systemImage: recording.isPlaying ? "stop.fill" : "play.fill") {
                importIssue = nil
                recording.togglePreview()
            }
            .buttonStyle(.bordered)
            .disabled(attaching)
            .accessibilityIdentifier("chat.record.preview")
            Button(attaching ? "Attaching…" : "Attach recording") {
                recording.stopPreview()
                importIssue = nil
                attaching = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(attaching)
            .accessibilityIdentifier("chat.record.attach")
        }
    }
}

/// Only loss of an audio route should stop playback. Changing our own category also posts a route change.
enum ChatAudioInterruption {
    static var events: some Publisher<Notification, Never> {
        let center = NotificationCenter.default
        return Publishers.MergeMany([
            center.publisher(for: AVAudioSession.interruptionNotification),
            center.publisher(for: AVAudioSession.routeChangeNotification),
            center.publisher(for: AVAudioSession.mediaServicesWereLostNotification),
            center.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
        ]).filter(shouldStop).receive(on: DispatchQueue.main)
    }

    static func shouldStop(_ note: Notification) -> Bool {
        switch note.name {
        case AVAudioSession.interruptionNotification:
            return note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
        case AVAudioSession.routeChangeNotification:
            guard let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return false }
            return reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                || reason == AVAudioSession.RouteChangeReason.noSuitableRouteForCategory.rawValue
        default:
            return note.name == AVAudioSession.mediaServicesWereLostNotification
                || note.name == AVAudioSession.mediaServicesWereResetNotification
        }
    }
}

@MainActor
final class ChatAttachmentRecording: NSObject, ObservableObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    enum Phase: Equatable {
        case opening
        case permissionDenied
        case unavailable(String)
        case recording(start: Date, limit: Int)
        case review(duration: TimeInterval, interrupted: Bool)
        case discarded
    }

    @Published private(set) var phase: Phase = .opening
    @Published private(set) var playbackIssue: String?
    @Published private var preview: AVAudioPlayer?
    private var recorder: AVAudioRecorder?
    private var directory: URL?
    private var ownsSession = false
    private var previousSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    var isPlaying: Bool { preview != nil }
    var recordedURL: URL? {
        guard case .review = phase else { return nil }
        return directory?.appendingPathComponent("Recording.m4a")
    }

    func start(maximumSeconds: Int, requestPermission: () async -> Bool = {
        await AVAudioApplication.requestRecordPermission()
    }) async {
        guard phase == .opening, !Task.isCancelled else { return }
        let busy = "End the voice call before recording an attachment."
        guard !VoiceSessionManager.hasActiveCall else { phase = .unavailable(busy); return }
        let allowed = await requestPermission()
        // The system prompt may return after dismissal, backgrounding or an interruption.
        guard phase == .opening, !Task.isCancelled else { return }
        guard allowed else { phase = .permissionDenied; return }
        guard !VoiceSessionManager.hasActiveCall else { phase = .unavailable(busy); return }
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            directory = folder
            let session = AVAudioSession.sharedInstance()
            let previous = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.record, mode: .default)
            previousSession = previous
            try session.setActive(true)
            ownsSession = true
            let url = folder.appendingPathComponent("Recording.m4a")
            let device = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000,
            ])
            recorder = device
            device.delegate = self
            guard device.record(forDuration: TimeInterval(maximumSeconds)) else { throw CocoaError(.fileWriteUnknown) }
            phase = .recording(start: Date(), limit: maximumSeconds)
        } catch {
            fail("Couldn’t start the microphone. Check microphone access and try again.")
        }
    }

    func permissionRestored() {
        guard phase == .permissionDenied else { return }
        phase = .unavailable("Microphone access is on.")
    }

    func retry() {
        guard case .unavailable = phase else { return }
        phase = .opening
    }

    func interrupt() {
        stopPreview()
        if phase == .opening {
            phase = .unavailable("Microphone access was interrupted.")
        } else {
            finish(interrupted: true)
        }
    }

    func finish(interrupted: Bool = false) {
        guard case .recording = phase, let recorder else { return }
        recorder.delegate = nil
        recorder.stop()
        self.recorder = nil
        releaseSession()
        guard let file = try? AVAudioFile(forReading: recorder.url),
              file.length > 0, file.processingFormat.sampleRate > 0 else {
            fail("No audio was saved. Try recording again.")
            return
        }
        phase = .review(duration: Double(file.length) / file.processingFormat.sampleRate, interrupted: interrupted)
    }

    func togglePreview() {
        guard preview == nil else { stopPreview(); return }
        guard let url = recordedURL else { return }
        guard !VoiceSessionManager.hasActiveCall else {
            playbackIssue = "End the voice call before playing the recording."
            return
        }
        playbackIssue = nil
        VoiceRecordingPlayer.stopCurrent()
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            guard player.play() else { throw CocoaError(.fileReadUnknown) }
            preview = player
        } catch {
            playbackIssue = "Couldn’t play this recording. Try again."
        }
    }

    func stopPreview() {
        preview?.delegate = nil
        preview?.stop()
        preview = nil
    }

    func discard() {
        phase = .discarded
        stopPreview()
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        releaseSession()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    private func fail(_ reason: String) {
        discard()
        phase = .unavailable(reason)
    }

    private func releaseSession() {
        guard let previousSession else { return }
        self.previousSession = nil
        let session = AVAudioSession.sharedInstance()
        defer { ownsSession = false }
        guard session.category == .record, !VoiceSessionManager.hasActiveCall else { return }
        if ownsSession { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
        try? session.setCategory(previousSession.0, mode: previousSession.1, options: previousSession.2)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let recordingURL = recorder.url
        Task { @MainActor [weak self] in
            guard let self, self.recorder?.url == recordingURL else { return }
            self.finish(interrupted: !flag)
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error _: Error?) {
        let recordingURL = recorder.url
        Task { @MainActor [weak self] in
            guard let self, self.recorder?.url == recordingURL else { return }
            self.fail("Couldn’t save this recording. Try again.")
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self, weak player] in
            guard let self, let player, self.preview === player else { return }
            self.stopPreview()
            if !flag { self.playbackIssue = "Couldn’t play this recording. Try again." }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error _: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }
}
