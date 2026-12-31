import GaiaSDK
import Foundation
import CoreGraphics
import CoreVideo
import LiveKit

extension DesktopAuthority {
    func validate(_ id: String, _ view: DesktopViewBinding) throws {
        guard workspaceId == id, generation == view.generation, parentRunId == view.parentRunId else {
            throw DeviceFormError("The workspace has changed. Reopen its desktop.")
        }
    }
}

struct DesktopFrameReader {
    struct Frame { let pts: UInt64; let bytes: Data }
    static func header(_ data: Data) throws -> (Int, UInt64) {
        guard data.count == 12 else { throw NetworkError.invalidResponse }
        let length = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard (3...262144).contains(length) else { throw NetworkError.invalidResponse }
        return (length, data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self)) })
    }
    private var pending = Data()
    mutating func append(_ chunk: Data) throws -> [Frame] {
        guard chunk.count <= 2_097_152 - pending.count else { throw NetworkError.invalidResponse }
        pending.append(chunk)
        var frames = [Frame]()
        var i = 0
        while pending.count - i >= 12 {
            let (length, pts) = try Self.header(pending.subdata(in: i..<(i+12)))
            guard pending.count - i >= 12 + length else { break }
            frames.append(Frame(pts: pts, bytes: pending.subdata(in: (i+12)..<(i+12+length))))
            i += 12 + length
        }
        if i > 0 { pending = Data(pending.dropFirst(i)) }
        return frames
    }
}

struct DesktopGrant: Decodable {
    let type: String
    let url: String
    let token: String
    let room: String
    let identity: String
    let publisherIdentity: String
    let trackName: String
    let frameRate: Int
    let localCursor: Bool
    func validate(rate: Int) throws {
        guard type == "session", trackName == "desktop", frameRate == rate, !localCursor,
              identity != publisherIdentity, [token, room, identity, publisherIdentity].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              let parts = URLComponents(string: url), parts.scheme == "wss", parts.host?.isEmpty == false,
              parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil else {
            throw DeviceFormError("The server returned an invalid desktop viewing grant.")
        }
    }
}

@MainActor
final class DesktopStream: ObservableObject {
    @Published private(set) var track: VideoTrack?
    @Published private(set) var showingHTTPS = false
    let frames = DesktopFrameSurface()
    @Published private(set) var message: String?
    var didDisconnect: ((String) -> Void)?
    private(set) var lifetime = UUID()
    private let connectRoom: (Room, DesktopGrant) async throws -> Void

    init(connectRoom: @escaping (Room, DesktopGrant) async throws -> Void = { room, grant in
        try await room.connect(url: grant.url, token: grant.token,
                               connectOptions: ConnectOptions(autoSubscribe: false, reconnectAttempts: 0, enableMicrophone: false))
    }) {
        self.connectRoom = connectRoom
    }
    private var room: Room?
    private var bytesTask: URLSessionTask?
    private var watchTask: Task<Void, Never>?
    private var joinTask: Task<Void, Never>?
    private var expiry: Task<Void, Never>?

    func stop() {
        lifetime = UUID()
        showingHTTPS = false
        frames.invalidDimensions = nil
        frames.clear()
        track = nil
        bytesTask?.cancel()
        bytesTask = nil
        watchTask?.cancel()
        watchTask = nil
        joinTask?.cancel()
        joinTask = nil
        expiry?.cancel()
        expiry = nil
        let previous = room
        room = nil
        if let previous { Task { await previous.disconnect() } }
        message = nil
    }

    func watch(service: ComputersService, workspace: String, view: DesktopViewBinding, rate: Int) {
        stop()
        let ticket = lifetime
        frames.invalidDimensions = { [weak self] in
            guard let self, self.lifetime == ticket else { return }
            self.disconnected("The server returned an unexpected desktop size.")
        }
        message = "Connecting…"
        watchTask = Task {
            do {
                try service.checkAuthority()
                let (bytes, response) = try await service.desktopVideo(workspace, view: view, rate: rate)
                guard lifetime == ticket else { bytes.task.cancel(); return }
                defer { bytes.task.cancel() }
                try service.checkAuthority()
                bytesTask = bytes.task
                if response.mimeType == "application/vnd.gaia.vp8" {
                    guard Self.matchesHTTPS(response.value(forHTTPHeaderField: "Content-Type"), rate: rate) else {
                        throw DeviceFormError("The server could not provide the selected frame rate and cursor mode.")
                    }
                    showingHTTPS = true
                    try await DesktopVP8Decoder.read(bytes, rate: rate) { [weak self] buffer in
                        try await self?.present(buffer, ticket: ticket, service: service)
                    }
                    throw DeviceFormError("The desktop stream ended. Resume to reconnect.")
                }
                guard response.mimeType == "application/vnd.gaia.livekit+ndjson" else {
                    throw DeviceFormError("Live video is unavailable for this desktop on this device. Use Refresh screenshot.")
                }
                deadline(seconds: 12, ticket: ticket)
                var line = Data()
                var receivedGrant = false
                for try await byte in bytes {
                    guard lifetime == ticket else { return }
                    if byte != 10 {
                        guard line.count < 16_384 else { throw NetworkError.invalidResponse }
                        line.append(byte)
                        continue
                    }
                    try service.checkAuthority()
                    if receivedGrant {
                        struct Heartbeat: Decodable { let type: String }
                        guard try JSONDecoder().decode(Heartbeat.self, from: line).type == "heartbeat" else { throw NetworkError.invalidResponse }
                    } else {
                        let grant = try JSONDecoder().decode(DesktopGrant.self, from: line)
                        try grant.validate(rate: rate)
                        receivedGrant = true
                        joinTask = Task { await join(grant, ticket: ticket, service: service) }
                    }
                    line.removeAll(keepingCapacity: true)
                    deadline(seconds: 4.5, ticket: ticket)
                }
                throw DeviceFormError("Desktop authorization ended. Resume to reconnect.")
            } catch {
                if lifetime == ticket { disconnected((error as? DeviceFormError)?.localizedDescription ?? "Desktop disconnected.") }
            }
        }
    }

    private func disconnected(_ reason: String) {
        stop()
        message = reason
        didDisconnect?(reason)
    }

    private func present(_ buffer: CVPixelBuffer, ticket: UUID, service: ComputersService) throws {
        try service.checkAuthority()
        guard lifetime == ticket else { throw CancellationError() }
        frames.submit(buffer)
        if message != nil { message = nil }
    }

    static func matchesHTTPS(_ header: String?, rate: Int) -> Bool {
        let pieces = header?.lowercased().split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        guard pieces.first == "application/vnd.gaia.vp8" else { return false }
        var fps: Int?
        for item in pieces.dropFirst() {
            let parts = item.components(separatedBy: "=")
            guard parts.count == 2, parts[0] == "fps", fps == nil else { return false }
            switch parts[1] {
            case "12", "\"12\"": fps = 12
            case "30", "\"30\"": fps = 30
            case "60", "\"60\"": fps = 60
            default: return false
            }
        }
        return (fps ?? 12) == rate
    }

    private func deadline(seconds: Double, ticket: UUID) {
        expiry?.cancel()
        expiry = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            if lifetime == ticket { disconnected("Desktop authorization expired.") }
        }
    }

    func join(_ grant: DesktopGrant, ticket: UUID, service: ComputersService) async {
        let connection = Room()
        guard ticket == lifetime else { return }
        room = connection
        do {
            try service.checkAuthority()
            try await connectRoom(connection, grant)
            while lifetime == ticket {
                try service.checkAuthority()
                guard connection.connectionState == .connected, connection.name == grant.room,
                      connection.localParticipant.identity?.stringValue == grant.identity else { throw NetworkError.invalidResponse }
                let publisher = connection.remoteParticipants.values.first { $0.identity?.stringValue == grant.publisherIdentity }
                let videos = publisher?.trackPublications.values.compactMap { $0 as? RemoteTrackPublication }
                    .filter { $0.kind == .video && $0.source == .screenShareVideo && $0.name == grant.trackName } ?? []
                guard videos.count <= 1 else { throw NetworkError.invalidResponse }
                if let publication = videos.first, !publication.isSubscribed { try await publication.set(subscribed: true) }
                guard lifetime == ticket else { break }
                let next = videos.first?.track as? VideoTrack
                if let track, track !== next { throw NetworkError.invalidResponse }
                if track !== next { track = next }
                message = track == nil ? "Waiting for the desktop…" : nil
                try await Task.sleep(for: .milliseconds(150))
            }
        } catch {
            if ticket == lifetime { disconnected("The desktop connection ended.") }
        }
        await connection.disconnect()
    }
}

enum DesktopCoordinates {
    static func point(_ position: CGPoint, size: CGSize) -> [String: JSONValue]? {
        let scale = min(size.width / 1280, size.height / 800)
        guard scale > 0 else { return nil }
        let x = (position.x - (size.width - 1280 * scale) / 2) / scale
        let y = (position.y - (size.height - 800 * scale) / 2) / scale
        guard x >= 0, x < 1280, y >= 0, y < 800 else { return nil }
        return ["x": .number(floor(x)), "y": .number(floor(y))]
    }
}

/// The same center-based transform drives rendering and its inverse for guest input.
struct DesktopViewport {
    private(set) var zoom: CGFloat
    private(set) var offset = CGSize.zero

    init(zoom: CGFloat = 1) {
        self.zoom = min(4, max(1, zoom))
    }

    mutating func magnify(by factor: CGFloat, from previous: CGPoint, to current: CGPoint, in size: CGSize) {
        guard factor.isFinite, factor > 0 else { return }
        let next = min(4, max(1, zoom * factor))
        let ratio = next / zoom
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        offset = CGSize(width: current.x - center.x - ratio * (previous.x - center.x - offset.width),
                        height: current.y - center.y - ratio * (previous.y - center.y - offset.height))
        zoom = next
        constrain(to: size)
    }

    mutating func pan(by delta: CGPoint, in size: CGSize) {
        offset.width += delta.x
        offset.height += delta.y
        constrain(to: size)
    }

    mutating func constrain(to size: CGSize) {
        let scale = min(size.width / 1280, size.height / 800) * zoom
        let limitX = max(0, (1280 * scale - size.width) / 2)
        let limitY = max(0, (800 * scale - size.height) / 2)
        offset.width = min(limitX, max(-limitX, offset.width))
        offset.height = min(limitY, max(-limitY, offset.height))
    }

    func point(_ location: CGPoint, in size: CGSize) -> [String: JSONValue]? {
        let x = size.width / 2 + (location.x - size.width / 2 - offset.width) / zoom
        let y = size.height / 2 + (location.y - size.height / 2 - offset.height) / zoom
        return DesktopCoordinates.point(CGPoint(x: x, y: y), size: size)
    }
}
