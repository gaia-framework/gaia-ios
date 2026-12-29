import GaiaSDK
import SwiftUI

extension EnvironmentValues {
    @Entry var companionShowsProgress = false
}

struct CompanionProgress: View {
    @ObservedObject var center: CompanionCenter
    let work: CompanionWork
    let expressive: Bool
    let started: Date
    let showTime: Bool
    let dismiss: () -> Void
    @StateObject private var director = CompanionDirector()
    @State private var ready = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene

    private var completed: Bool { work.activity == .completed }
    private var approval: Bool { work.activity == .approval }
    private var tint: Color {
        if approval {
            .orange
        } else if completed { .green } else { .cyan }
    }
    private var eligible: Bool {
        ready && expressive && !work.terminal && !work.id.isEmpty && center.prefs.canDirectChat &&
            !reduceMotion && scene == .active
    }

    var body: some View {
        HStack(spacing: 10) {
            let phase: CompanionFrame.Phase = if work.terminal {
                .idle
            } else if approval { .attend } else { .busy }
            CompanionScene(frame: CompanionFrame(phase: phase,
                                                  style: center.prefs.style, completed: completed,
                                                  direction: director.direction, cueId: director.cue),
                           still: center.prefs.still, ready: $ready)
                .frame(width: 50, height: 60)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { status }
                VStack(alignment: .leading, spacing: 2) { status }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Hide companion for this response")
        }
        .padding(.leading, 8)
        .padding(.vertical, 4)
        .background(LinearGradient(colors: [tint.opacity(0.11), .clear], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 680, alignment: .leading)
        .accessibilityIdentifier("companion.progress")
        .onChange(of: eligible, initial: true) { _, available in
            if available { direct() }
            else { director.cancel(clear: !center.prefs.canDirectChat) }
        }
        .onChange(of: work.activity) { _, _ in direct() }
        .onDisappear { director.cancel() }
    }

    @ViewBuilder private var status: some View {
        Text(work.title).fixedSize(horizontal: false, vertical: true)
        if showTime && !work.terminal {
            Text(started, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func direct() {
        guard eligible else { return }
        if work.activity == .working && Date().timeIntervalSince(started) > 9.5 { return }
        let event: CompanionEvent = work.activity == .working
            ? .message(run: work.id, personalize: center.prefs.personalize)
            : .runActivity(run: work.id, activity: work.activity)
        let delay = if work.activity == .approval {
            450
        } else if work.activity == .working { 650 } else { 1400 }
        director.direct(event, key: "\(work.id):\(work.activity.rawValue)", center: center, delay: delay)
    }
}

/// Part of the native safe area, above the current page. Only a single dock can own a canvas.
struct CompanionDock: View {
    @ObservedObject var center: CompanionCenter
    let services: ServiceBundle
    let open: (CompanionWork) -> Void

    @Environment(\.scenePhase) private var scene
    @State private var selected: String?
    @State private var ready = false

    private var selection: CompanionWork? {
        center.visible.first { $0.id == selected } ?? center.visible.first
    }

    private var watch: [String] {
        guard scene == .active, center.prefs.tracksWork else { return [] }
        return center.tasks.map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let manager = center.call {
                if !center.expanded {
                    MiniVoiceCall(center: center, manager: manager)
                }
            } else if let item = selection, !center.previewing && !center.voicePresented {
                workRow(item)
                    .task(id: item) {
                        guard item.activity == .completed else { return }
                        try? await Task.sleep(for: .seconds(6))
                        if !Task.isCancelled { center.remove(conversation: item.conversation) }
                    }
            }
        }
        .background(.bar)
        .task(id: watch) {
            if !watch.isEmpty { await center.refreshWork() }
        }
        .sheet(isPresented: $center.expanded) {
            if let manager = center.call {
                NavigationStack { CallView(services: services, restoring: manager) }
            }
        }
    }

    private func workRow(_ item: CompanionWork) -> some View {
        HStack(spacing: 2) {
            Button {
                center.remove(conversation: item.conversation)
                open(item)
            } label: {
                HStack(spacing: 8) {
                    let phase: CompanionFrame.Phase = if item.terminal {
                        .idle
                    } else if item.activity == .approval { .attend } else { .busy }
                    CompanionScene(frame: CompanionFrame(phase: phase,
                                                         style: center.prefs.style, completed: item.activity == .completed),
                                   still: center.prefs.still, ready: $ready)
                        .frame(width: 44, height: 52)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.subheadline.weight(.semibold))
                        Text("Open chat").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            if center.visible.count > 1 {
                Button {
                    let index = center.visible.firstIndex(of: item) ?? 0
                    selected = center.visible[(index + 1) % center.visible.count].id
                } label: {
                    Image(systemName: "chevron.forward.2").frame(width: 44, height: 44)
                }.accessibilityLabel("Next task")
            }
            Button {
                center.remove(conversation: item.conversation)
            } label: {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }.accessibilityLabel("Stop showing this task")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: 680)
    }
}

private struct MiniVoiceCall: View {
    @ObservedObject var center: CompanionCenter
    @ObservedObject var manager: VoiceSessionManager

    var body: some View {
        HStack(spacing: 4) {
            Button {
                center.expanded = true
            } label: {
                HStack(spacing: 6) {
                    if center.prefs.enabled && manager.showsCompanion && !center.previewing {
                        VoiceCompanion(manager).frame(width: 46, height: 56)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(manager.isReconnecting ? "Reconnecting" : "Voice call")
                            .font(.subheadline.weight(.semibold))
                        let seconds = Int(manager.callDuration)
                        Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Expand voice call")
            Button { manager.isMuted.toggle() } label: {
                Image(systemName: manager.isMuted ? "mic.slash.fill" : "mic.fill")
                    .frame(width: 44, height: 44)
                    .background(.secondary.opacity(0.1), in: Circle())
            }.accessibilityLabel(manager.isMuted ? "Unmute microphone" : "Mute microphone")
            Button {
                manager.liveSession?.setOutputMuted(!manager.liveState.outputMuted)
            } label: {
                Image(systemName: manager.liveState.outputMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .frame(width: 44, height: 44)
                    .background(.secondary.opacity(0.1), in: Circle())
            }.accessibilityLabel(manager.liveState.outputMuted ? "Unmute speaker" : "Mute speaker")
            Button(role: .destructive) { manager.disconnect() } label: {
                Image(systemName: "phone.down.fill").foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.red, in: Circle())
            }.accessibilityLabel("End call")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: 680)
    }
}
