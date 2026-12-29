import GaiaSDK
import Foundation
import SwiftUI
import LiveKit

enum RealtimeMediaViewerConnection {
    @MainActor
    static func connect(timeoutNanoseconds: UInt64 = 30_000_000_000,
                        establish: @escaping @MainActor @Sendable () async throws -> Void,
                        subscribe: @escaping @MainActor @Sendable () async throws -> Void) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await establish() }
            group.addTask {
                while true {
                    try Task.checkCancellation()
                    try await subscribe()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                throw DeviceFormError("Viewer connection timed out")
            }
            try await group.next()
        }
    }
}

struct RealtimeMediaViewerRecovery {
    private(set) var failures = 0
    private var lastProgressAt: TimeInterval = 0
    private var healthySince: TimeInterval?

    mutating func beginAttempt(now: TimeInterval) {
        lastProgressAt = now
        healthySince = nil
    }

    mutating func observe(rendering: Bool, now: TimeInterval) throws {
        guard rendering else {
            healthySince = nil
            guard now - lastProgressAt < 30 else { throw DeviceFormError("Viewer video stalled") }
            return
        }
        lastProgressAt = now
        let since = healthySince ?? now
        healthySince = since
        if now - since >= 30 { failures = 0 }
    }

    mutating func retryAfterFailure() -> Bool {
        failures += 1
        return failures <= 3
    }

    var retryDelayNanoseconds: UInt64 { UInt64(1 << failures) * 1_000_000_000 }
}

@MainActor
final class RealtimeMediaViewerModel: ObservableObject {
    @Published private(set) var track: VideoTrack?
    @Published private(set) var message = "Connecting to live stream..."
    @Published var rendering = false
    private var room: Room?
    private var generation = UUID()
    private let service: any RealtimeMediaServing

    init(service: any RealtimeMediaServing) { self.service = service }

    func watch(sessionId: String) async {
        await close()
        let current = generation
        var recovery = RealtimeMediaViewerRecovery()
        while !Task.isCancelled && current == generation {
            let connection = Room()
            do {
                let session = try await service.getSession(sessionId)
                try Task.checkCancellation()
                guard current == generation else { return }
                guard session.active else { message = "This stream has ended."; return }
                let grant = try await service.viewerGrant(sessionId)
                try Task.checkCancellation()
                guard current == generation else { return }
                guard let expires = Self.date(grant.expiresAt), expires > Date().addingTimeInterval(10) else {
                    throw DeviceFormError("The viewer grant is already expired")
                }
                room = connection
                message = recovery.failures == 0 ? "Connecting to live stream..." : "Reconnecting to live stream..."
                // LiveKit Swift 2.16.0 waits for primary transport; join publications arrive before connect returns.
                try await RealtimeMediaViewerConnection.connect {
                    try await connection.connect(url: grant.websocketUrl, token: grant.token,
                        connectOptions: ConnectOptions(autoSubscribe: false, reconnectAttempts: 3,
                            socketConnectTimeoutInterval: 10, primaryTransportConnectTimeout: 10, enableMicrophone: false))
                } subscribe: { [self] in
                    guard current == generation else { throw CancellationError() }
                    _ = try await subscribeToVideo(in: connection)
                }
                try Task.checkCancellation()
                guard current == generation else { await connection.disconnect(); return }
                var ticks = 0
                recovery.beginAttempt(now: ProcessInfo.processInfo.systemUptime)
                while !Task.isCancelled && current == generation && Date() < expires.addingTimeInterval(-10) {
                    if connection.connectionState == .disconnected { throw DeviceFormError("Viewer disconnected") }
                    let publications = try await subscribeToVideo(in: connection)
                    guard current == generation else { break }
                    let nextTrack = publications.compactMap { $0.track as? VideoTrack }.first
                    if track !== nextTrack { rendering = false }
                    track = nextTrack
                    try recovery.observe(rendering: track != nil && rendering, now: ProcessInfo.processInfo.systemUptime)
                    message = if connection.connectionState == .reconnecting {
                        "Reconnecting to live stream..."
                    } else if track == nil {
                        "Waiting for the device video track..."
                    } else {
                        ""
                    }
                    if ticks % 5 == 0 {
                        let latest = try await service.getSession(sessionId)
                        guard latest.active else {
                            await connection.disconnect()
                            if current == generation { track = nil; rendering = false; message = "This stream has ended."; room = nil }
                            return
                        }
                    }
                    ticks += 1
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
                try Task.checkCancellation()
                guard current == generation else { await connection.disconnect(); return }
                if track == nil || !rendering { throw DeviceFormError("Viewer grant ended without video") }
                await connection.disconnect()
                if current == generation { track = nil; rendering = false; room = nil }
            } catch {
                await connection.disconnect()
                guard current == generation, !Task.isCancelled else { return }
                track = nil; rendering = false; room = nil
                guard recovery.retryAfterFailure() else {
                    message = "Live view could not reconnect. Close this view and try again."; return
                }
                message = "Reconnecting to live stream..."
                do { try await Task.sleep(nanoseconds: recovery.retryDelayNanoseconds) }
                catch { return }
            }
        }
    }

    private func subscribeToVideo(in connection: Room) async throws -> [RemoteTrackPublication] {
        let publications = connection.remoteParticipants.values.flatMap { $0.trackPublications.values }
            .compactMap { $0 as? RemoteTrackPublication }.filter { $0.kind == .video }
        for publication in publications where !publication.isSubscribed {
            try Task.checkCancellation()
            try await publication.set(subscribed: true)
        }
        return publications
    }

    func close() async {
        generation = UUID()
        let previous = room
        room = nil
        track = nil
        rendering = false
        // Viewer disposal is intentionally not a realtime-media Stop operation.
        await previous?.disconnect()
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

struct RealtimeMediaViewer: View {
    let sessionId: String
    @StateObject private var model: RealtimeMediaViewerModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    init(sessionId: String, service: any RealtimeMediaServing) {
        self.sessionId = sessionId
        _model = StateObject(wrappedValue: RealtimeMediaViewerModel(service: service))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black
                NativeDeviceVideo(track: model.track, rendering: $model.rendering)
                if !model.message.isEmpty || !model.rendering {
                    Text(model.message.isEmpty ? "Waiting for video frames..." : model.message)
                        .foregroundStyle(.white).padding().background(.black.opacity(0.7))
                }
            }
            .navigationTitle("Live View")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task(id: scenePhase) {
                if scenePhase == .active { await model.watch(sessionId: sessionId) }
                else { await model.close() }
            }
            .onDisappear { Task { await model.close() } }
        }
    }
}

private struct NativeDeviceVideo: UIViewRepresentable {
    let track: VideoTrack?
    @Binding var rendering: Bool

    func makeCoordinator() -> Coordinator { Coordinator(rendering: $rendering) }
    func makeUIView(context: Context) -> VideoView {
        let view = VideoView()
        view.layoutMode = .fit
        view.mirrorMode = .off
        context.coordinator.observe(view)
        return view
    }
    func updateUIView(_ uiView: VideoView, context _: Context) { uiView.track = track }
    static func dismantleUIView(_ uiView: VideoView, coordinator: Coordinator) {
        coordinator.timer?.invalidate()
        uiView.track = nil
    }

    final class Coordinator {
        let rendering: Binding<Bool>
        var timer: Timer?
        init(rendering: Binding<Bool>) { self.rendering = rendering }
        func observe(_ view: VideoView) {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak view] _ in
                let value = view?.isRendering == true
                if self?.rendering.wrappedValue != value { self?.rendering.wrappedValue = value }
            }
        }
        deinit { timer?.invalidate() }
    }
}
