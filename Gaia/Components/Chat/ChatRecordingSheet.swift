import AVFoundation
import SwiftUI
import UIKit

struct ChatRecordingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var chat: ChatViewModel
    @StateObject private var recording = ChatAttachmentRecording()
    @State private var preview: NativeVoiceRecordingPlayback?
    @State private var attaching = false
    @State private var importIssue: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let error = recording.error {
                        Text(error)
                        if AVAudioApplication.shared.recordPermission == .denied,
                           let settings = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open Settings", destination: settings).frame(minHeight: 44)
                        }
                    } else if recording.started {
                        if recording.finished {
                            reviewControls
                        } else {
                            recordingControls
                        }
                    } else {
                        ProgressView("Opening microphone…")
                    }
                }
                .multilineTextAlignment(.center)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding()
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("Record audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(attaching) } }
            .task {
                VoiceRecordingPlayer.stopCurrent()
                await recording.start(maximumSeconds: chat.attachmentLimits.recordingSeconds)
            }
            .task(id: attaching) { @MainActor in
                guard attaching else { return }
                defer { attaching = false }
                guard let url = recording.finish() else {
                    importIssue = recording.error ?? "This recording is unavailable. Cancel and record again."
                    return
                }
                let imported = await chat.importMedia([url], kind: .audio)
                guard !Task.isCancelled else { return }
                if imported { dismiss() } else {
                    importIssue = chat.errorMessage ?? "Couldn’t attach this recording."
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    stopPreview()
                    if recording.started && !recording.finished { _ = recording.finish() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { note in
                if let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   type == AVAudioSession.InterruptionType.began.rawValue {
                    stopPreview()
                    if recording.started && !recording.finished { _ = recording.finish() }
                }
            }
            .onDisappear {
                stopPreview()
                recording.discard()
            }
        }
        .interactiveDismissDisabled(attaching)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var recordingControls: some View {
        Group {
            Label("Recording audio", systemImage: "waveform").font(.headline)
            Text(recording.startTime, style: .timer)
                .font(.largeTitle.monospacedDigit())
            let limit = Duration.seconds(chat.attachmentLimits.recordingSeconds)
                .formatted(.units(allowed: [.minutes, .seconds]))
            Text("Recording stops after \(limit).").font(.footnote).foregroundStyle(.secondary)
            Button("Stop recording", systemImage: "stop.fill") {
                _ = recording.finish()
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .accessibilityIdentifier("chat.record.stop")
        }
    }

    private var reviewControls: some View {
        Group {
            Label("Recording ready", systemImage: "waveform").font(.headline)
            if let importIssue { Text(importIssue).font(.footnote).foregroundStyle(.secondary) }
            Button(preview == nil ? "Play recording" : "Stop playback",
                   systemImage: preview == nil ? "play.fill" : "stop.fill", action: togglePreview)
                .buttonStyle(.bordered)
                .disabled(attaching)
            Button(attaching ? "Attaching…" : "Attach recording") {
                stopPreview()
                attaching = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(attaching)
            .accessibilityIdentifier("chat.record.attach")
        }
    }

    private func togglePreview() {
        guard preview == nil else { stopPreview(); return }
        guard !VoiceSessionManager.hasActiveCall else {
            importIssue = "End the voice call before playing the recording."
            return
        }
        guard let url = recording.finish() else { return }
        importIssue = nil
        preview = NativeVoiceRecordingPlayback(url: url, finished: stopPreview) { _ in
            stopPreview()
            importIssue = "Couldn’t play this recording. Try recording again."
        }
        preview?.play()
    }

    private func stopPreview() {
        preview?.stop()
        preview = nil
    }
}

@MainActor
private final class ChatAttachmentRecording: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var started = false
    @Published private(set) var finished = false
    @Published private(set) var startTime = Date()
    @Published private(set) var error: String?
    private var recorder: AVAudioRecorder?
    private var directory: URL?
    private var ownsSession = false
    private var previousSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func start(maximumSeconds: Int) async {
        guard !VoiceSessionManager.hasActiveCall else { error = "End the voice call before recording an attachment."; return }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard !Task.isCancelled else { return }
        guard allowed else { error = "Allow microphone access in Settings to record an audio attachment."; return }
        guard !VoiceSessionManager.hasActiveCall else { error = "End the voice call before recording an attachment."; return }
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
            startTime = Date()
            started = true
        } catch {
            discard()
            self.error = "Couldn’t start the microphone. Check microphone access and try again."
        }
    }

    func finish() -> URL? {
        guard let recorder else { return nil }
        recorder.delegate = nil
        recorder.stop()
        finished = true
        releaseSession()
        return recorder.url
    }

    func discard() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        releaseSession()
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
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
            guard let self, self.recorder?.url == recordingURL, self.recorder?.delegate === self else { return }
            self.finished = true
            self.releaseSession()
            if !flag { self.error = "Recording was interrupted. Cancel and record again." }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let recordingURL = recorder.url
        Task { @MainActor [weak self] in
            guard let self, self.recorder?.url == recordingURL, self.recorder?.delegate === self else { return }
            self.discard()
            self.error = "Couldn’t save this recording. Cancel and try again."
        }
    }
}
