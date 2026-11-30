import GaiaSDK
import SwiftUI

struct RealtimeMediaFleetView: View {
    let services: ServiceBundle
    let devices: [ConnectedDevice]
    @StateObject private var model: RealtimeMediaFleetViewModel
    @State private var viewing: RealtimeMediaSession?
    @State private var historySource: CameraHistorySource?
    @State private var analyzing: RealtimeMediaSession?
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var router: AppRouter

    init(services: ServiceBundle, devices: [ConnectedDevice]) {
        self.services = services; self.devices = devices
        _model = StateObject(wrappedValue: RealtimeMediaFleetViewModel(service: services.realtimeMediaService))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = model.error {
                VStack(alignment: .leading, spacing: 8) {
                    Label(error, systemImage: "exclamationmark.triangle").font(.subheadline)
                    Button("Try Refreshing") { Task { await model.refresh() } }
                }.padding().background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
            }
            if let capabilities = model.capabilities {
                if !capabilities.enabled {
                    ContentUnavailableView("Live Video Unavailable", systemImage: "video.slash", description: Text("Live video is not enabled for this deployment."))
                } else {
                    if !capabilities.ready {
                        Label("The video service is temporarily unavailable. You can still stop an existing stream.", systemImage: "wifi.exclamationmark")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(devices.filter { $0.status != "revoked" }) { device in
                        ForEach(device.mediaSources.filter { $0.publisherModes.contains("whip") }) { source in
                            sourceRow(device, source: source)
                        }
                    }
                    if devices.filter({ $0.status != "revoked" }).allSatisfy({ !$0.mediaSources.contains { $0.publisherModes.contains("whip") } }) {
                        ContentUnavailableView("No Cameras", systemImage: "video.slash", description: Text("Cameras advertised by your connected devices appear here."))
                    }
                }
            } else { ProgressView("Loading cameras…").frame(maxWidth: .infinity).padding() }
        }
        .task(id: scenePhase) { if scenePhase == .active { await model.poll() } else { model.suspend() } }
        .onDisappear { model.suspend(clear: true) }
        .sheet(item: $viewing) { session in RealtimeMediaViewer(sessionId: session.id, service: services.realtimeMediaService) }
        .sheet(item: $historySource) { source in
            CameraHistoryView(source: source, model: model, services: services) { analysis in openAnalysis(analysis) }
        }
        .sheet(item: $analyzing) { session in analysisSheet(session) }
    }

    private func sourceRow(_ device: ConnectedDevice, source: RealtimeMediaSource) -> some View {
        let key = RealtimeMediaFleetViewModel.sourceKey(deviceId: device.id, sourceId: source.sourceId)
        let session = model.currentSession(deviceId: device.id, sourceId: source.sourceId)
        let selected = model.selectedProfiles[key] ?? source.profiles.first?.id ?? ""
        let active = session?.active == true
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                Image(systemName: "video.fill").font(.title2).foregroundStyle(.tint)
                    .frame(width: 44, height: 44).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.fleetName).font(.headline)
                    Text(source.label ?? "Camera").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack {
                Label(cameraStatus(session, online: device.status == "online"), systemImage: session?.state == "live" ? "dot.radiowaves.left.and.right" : "circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(session?.state == "live" ? Color.green : .secondary)
                Spacer()
                if let profile = source.profiles.first(where: { $0.id == (active ? session?.profileId : selected) }) {
                    Text(profile.title).font(.caption).foregroundStyle(.secondary)
                }
            }
            if session?.state == "failed" {
                Text("The camera could not start. Check the device connection and try again.").font(.subheadline).foregroundStyle(.orange)
            }
            if !active {
                if source.profiles.count > 1 {
                    Picker("Video quality", selection: Binding(get: { selected }, set: { model.selectedProfiles[key] = $0 })) {
                        ForEach(source.profiles) { Text($0.title).tag($0.id) }
                        if !source.profiles.contains(where: { $0.id == selected }) { Text("Choose a profile").tag(selected) }
                    }.pickerStyle(.menu)
                }
                Button { model.start(device: device, source: source, profileId: selected) } label: {
                    Label("Start Live Stream", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 32)
                }.buttonStyle(.borderedProminent)
                    .disabled(device.status != "online" || model.capabilities?.ready != true || !model.restored || model.busy.contains(key) || !source.profiles.contains(where: { $0.id == selected }))
            }
            if let session, active {
                Button { viewing = session } label: {
                    Label("Watch Live", systemImage: "video.fill").frame(maxWidth: .infinity, minHeight: 32)
                }.buttonStyle(.borderedProminent).disabled(!model.canAcquire(session))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130))], spacing: 10) {
                    Button { model.snapshot(session) } label: { Label("Snapshot", systemImage: "camera") }
                        .disabled(!model.canAcquire(session) || model.busy.contains(key))
                    if let recording = model.recordings[session.id]?.first(where: \.canFinish) {
                        Button { model.finish(recording, session: session) } label: { Label("Finish", systemImage: "stop.circle.fill") }
                            .tint(.red).disabled(model.busy.contains(RealtimeMediaFleetViewModel.finishKey(recording.id)))
                    } else {
                        Button { model.record(session) } label: { Label("Record", systemImage: "record.circle") }
                            .disabled(!model.canAcquire(session) || model.busy.contains(key) || model.recordings[session.id]?.contains(where: \.active) == true)
                    }
                    if model.capabilities?.visionEnabled == true {
                        Button { analyzing = session } label: { Label("Analyze", systemImage: "sparkles") }
                            .disabled(!model.canAcquire(session) || model.busy.contains(key) || model.analyses[session.id]?.contains(where: \.active) == true)
                    }
                    Button(role: .destructive) { model.stop(session) } label: { Label("Stop Stream", systemImage: "stop.fill") }
                        .disabled(model.busy.contains(RealtimeMediaFleetViewModel.stopKey(session.id)) || session.state == "stopping")
                }.buttonStyle(.bordered).controlSize(.large).font(.subheadline)
                if let recording = model.recordings[session.id]?.first(where: \.active) {
                    Label(recording.state == "finalizing" ? "Saving your recording…" : "Recording in progress", systemImage: "record.circle")
                        .font(.subheadline).foregroundStyle(.red)
                }
                if model.analyses[session.id]?.contains(where: \.active) == true {
                    Label("Analyzing the camera view…", systemImage: "sparkles").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if model.busy.contains(key) { ProgressView("Updating camera…").font(.caption) }
            if let session, let snapshot = model.snapshots[session.id] {
                NavigationLink { CameraMediaResultView(mediaId: snapshot.mediaId, services: services) } label: {
                    Label("View Snapshot", systemImage: "photo").frame(minHeight: 44)
                }
            }
            Divider()
            Button {
                historySource = CameraHistorySource(deviceId: device.id, sourceId: source.sourceId, name: device.fleetName)
            } label: {
                HStack {
                    Label("Recordings & Analyses", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(.tint)
            Text("Saved results are kept in your camera history. Closing live view leaves the stream running.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func cameraStatus(_ session: RealtimeMediaSession?, online: Bool) -> String {
        guard let session else { return online ? "Ready to stream" : "Device offline" }
        switch session.state {
        case "stopped": return online ? "Ready to stream" : "Device offline"
        case "expired": return "Stream ended"
        case "live": return "Live"
        case "requested", "provisioning", "starting": return "Starting…"
        case "reconnecting": return "Reconnecting…"
        case "stopping": return "Stopping…"
        case "failed": return "Unable to stream"
        default: return session.state.capitalized
        }
    }

    private func analysisSheet(_ session: RealtimeMediaSession) -> some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What would you like to know?", text: $model.prompt, axis: .vertical).lineLimit(3...8)
                    Stepper("Frames: \(model.frameCount)", value: $model.frameCount, in: 1...5)
                } header: { Text("Analyze Camera View") } footer: { Text("GAIA samples a few frames and opens the result in a conversation.") }
                Section {
                    Toggle("Keep sampled images", isOn: $model.retainEvidence)
                } footer: { Text("Off by default. Enable to also save the sampled frames in your Media Library.") }
                Section {
                    Button {
                        model.analyze(session)
                        analyzing = nil
                    } label: { Label("Start Analysis", systemImage: "sparkles") }
                    .disabled(model.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.prompt.count > 8000 || !model.canAcquire(session))
                }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Analyze").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { analyzing = nil } } }
        }
    }

    private func openAnalysis(_ analysis: RealtimeMediaAnalysis) {
        guard let conversationId = analysis.conversationId else { return }
        historySource = nil
        router.activeConversationDestination = AppRouter.ConversationDestination(id: conversationId, runId: analysis.runId, approvalRequestId: nil)
        router.navigateToHome()
    }
}

private struct CameraHistorySource: Identifiable {
    let deviceId: String
    let sourceId: String
    let name: String
    var id: String { deviceId + ":" + sourceId }
}

private struct CameraHistoryView: View {
    let source: CameraHistorySource
    @ObservedObject var model: RealtimeMediaFleetViewModel
    let services: ServiceBundle
    let openAnalysis: (RealtimeMediaAnalysis) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var visibleCount = 10
    @Environment(\.dynamicTypeSize) private var typeSize

    private var sessions: [RealtimeMediaSession] {
        model.sessions.filter { $0.deviceId == source.deviceId && $0.sourceId == source.sourceId }
    }

    var body: some View {
        NavigationStack {
            List {
                Section { Text(source.name).font(.headline) } footer: { Text("Recordings and analyses grouped by camera session, newest first. Snapshots are available in Media Library.") }
                if sessions.isEmpty {
                    ContentUnavailableView("No Camera History", systemImage: "clock", description: Text("Your recordings and analyses will appear here after using the camera."))
                }
                ForEach(Array(sessions.prefix(visibleCount))) { session in
                    Section {
                        if model.loadingHistory.contains(session.id) { ProgressView("Loading results…") }
                        else if model.historyErrors.contains(session.id) {
                            Button("Could not load results. Tap to retry.") { Task { await model.loadHistory(session.id) } }
                        } else {
                            ForEach(model.recordings[session.id] ?? []) { recording in
                                if let mediaId = recording.mediaId {
                                    NavigationLink { CameraMediaResultView(mediaId: mediaId, services: services) } label: {
                                        resultRow("Recording", subtitle: recording.interrupted ? "Interrupted recording · View video" : "Saved video · View recording", icon: "play.rectangle.fill", date: recording.createdAt)
                                    }
                                } else {
                                    resultRow("Recording", subtitle: recording.state.capitalized, icon: "record.circle", date: recording.createdAt)
                                    if recording.canFinish {
                                        Button("Finish Recording") { model.finish(recording, session: session) }
                                            .disabled(model.busy.contains(RealtimeMediaFleetViewModel.finishKey(recording.id)))
                                    }
                                }
                            }
                            ForEach(model.analyses[session.id] ?? []) { analysis in
                                if analysis.conversationId != nil {
                                    Button { openAnalysis(analysis) } label: {
                                        resultRow("Analysis", subtitle: "\(analysis.state.capitalized) · \(analysis.prompt)", icon: "sparkles", date: analysis.createdAt)
                                    }.buttonStyle(.plain)
                                } else { resultRow("Analysis", subtitle: analysis.state.capitalized, icon: "sparkles", date: analysis.createdAt) }
                            }
                            if model.recordings[session.id]?.isEmpty == true && model.analyses[session.id]?.isEmpty == true {
                                Text("No recordings or analyses in this session").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    } header: { Text(cameraDate(session.createdAt)) }
                    .task { await model.loadHistory(session.id) }
                }
                if sessions.count > visibleCount { Button("Show Older Sessions") { visibleCount += 10 } }
            }
            .gaiaReadableListContent()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Camera History").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func resultRow(_ title: String, subtitle: String, icon: String, date: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(cameraDate(date)).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4)
    }
}

private func cameraDate(_ value: String) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return "Earlier session" }
    return date.formatted(date: .abbreviated, time: .shortened)
}
