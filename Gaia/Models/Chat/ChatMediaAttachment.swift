import AVFoundation
import Foundation
import GaiaSDK
import UniformTypeIdentifiers

/// Count saved references alongside new attachments. Only local files contribute inline bytes.
struct ChatAttachmentLimits {
    let catalog: ModelInputLimits?

    func totalLimit(includesClips: Bool) -> Int? {
        catalog?.maxAttachments ?? (includesClips ? 5 : nil)
    }

    var inlineLimit: Int {
        min(catalog?.maxInlineBytes ?? ChatMediaAttachment.encodedLimit, ChatMediaAttachment.encodedLimit)
    }

    var recordingSeconds: Int {
        min(catalog?.maxAudioDurationSeconds ?? Int.max, catalog?.maxAudioRecordingSeconds ?? 1200)
    }

    func countIssue(images: Int, audio: Int, videos: Int) -> String? {
        if let maximum = totalLimit(includesClips: audio + videos > 0), images + audio + videos > maximum {
            return "Choose up to \(maximum) \(maximum == 1 ? "attachment" : "attachments") for this model."
        }
        if let maximum = catalog?.maxImages, images > maximum {
            return "Choose up to \(maximum) \(maximum == 1 ? "image" : "images"), including saved images."
        }
        if let maximum = catalog?.maxVideos, videos > maximum {
            return "Choose up to \(maximum) \(maximum == 1 ? "video" : "videos") for this model."
        }
        if let maximum = catalog?.maxAudioFiles, audio > maximum {
            return "Choose up to \(maximum) audio \(maximum == 1 ? "file" : "files") for this model."
        }
        return nil
    }

    func uploadLimit(for kind: ChatMediaAttachment.Kind) -> Int? {
        if kind == .video { return catalog?.maxVideoUploadBytes }
        guard catalog?.uploadPartBytes != nil else { return nil }
        return catalog?.maxAudioUploadBytes
    }

    func needsUpload(_ clip: ChatMediaAttachment) -> Bool {
        clip.uploadedMediaID == nil && uploadLimit(for: clip.kind) != nil
    }

    func clipIssue(_ clips: [ChatMediaAttachment], imageURLBytes: Int = 0) -> String? {
        // Older catalogs apply the encoded limit only to turns with audio or video.
        guard !clips.isEmpty || catalog?.maxInlineBytes != nil else { return nil }

        if let maximum = catalog?.maxAudioDurationSeconds {
            let durations = clips.filter { $0.kind == .audio }.compactMap(\.durationSeconds)
            let fileTooLong = durations.contains { $0 > Double(maximum) }
            if fileTooLong || (catalog?.audioSegmentSeconds != nil && durations.reduce(0, +) > Double(maximum)) {
                let length = Duration.seconds(maximum).formatted(.units(allowed: [.hours, .minutes, .seconds]))
                return fileTooLong ? "Each audio file must be \(length) or shorter for this model."
                    : "Choose up to \(length) of audio in total for this model."
            }
        }

        for clip in clips {
            if let maximum = uploadLimit(for: clip.kind), clip.byteCount > maximum {
                return PreparedMediaUpload.UploadError.tooLarge(maximum).errorDescription
            }
            if clip.pendingUpload != nil, uploadLimit(for: clip.kind) == nil {
                return "Choose a model that accepts \(clip.kind.rawValue) uploads, or remove this attachment."
            }
        }

        // Compressed sizes cannot measure the provider's decoded audio budget.
        let inline = clips.filter { !needsUpload($0) }
        guard ChatMediaAttachment.withinBudget(inline, imageURLBytes: imageURLBytes, maximum: inlineLimit) else {
            let limit = Int64(inlineLimit).formatted(.byteCount(style: .binary))
            return "Use smaller files or remove attachments. The combined encoded limit is \(limit)."
        }
        return nil
    }
}

struct ChatMediaAttachment: Identifiable {
    enum Kind: String {
        case audio, video

        var title: String { self == .audio ? "Audio attachment" : "Video attachment" }
        var icon: String { self == .audio ? "waveform" : "film" }
        var fileTypes: [UTType] {
            if self == .video { return [.mpeg4Movie] }
            return ["wav", "mp3", "m4a", "ogg", "webm"].compactMap { UTType(filenameExtension: $0) }
        }
    }

    let id = UUID()
    let name: String
    let data: Data
    let kind: Kind
    let mimeType: String

    var durationSeconds: Double?
    var pendingUpload: PreparedMediaUpload?
    private(set) var uploadedMediaID: String?
    private(set) var confirmedUpload: PreparedMediaUpload?

    // A confirmed file can still be previewed if another attachment or the run fails.
    var playbackUpload: PreparedMediaUpload? { pendingUpload ?? confirmedUpload }
    var byteCount: Int { playbackUpload?.byteCount ?? data.count }
    var inlineByteCount: Int {
        guard pendingUpload == nil, uploadedMediaID == nil else { return 0 }
        return urlPrefix.utf8.count + 4 * ((data.count + 2) / 3)
    }

    mutating func recordUpload(mediaID: String) {
        confirmedUpload = pendingUpload
        uploadedMediaID = mediaID
        pendingUpload = nil
    }

    static let encodedLimit = 24 * 1024 * 1024
    static let budgetMessage = "Use a shorter clip or remove attachments. The combined encoded limit is 24 MiB."

    private var urlPrefix: String { "data:\(mimeType);base64," }
    var runContent: RunContentItem? {
        guard pendingUpload == nil else { return nil }
        if let uploadedMediaID { return RunContentItem(type: kind.rawValue, mediaId: uploadedMediaID) }
        return RunContentItem(type: kind.rawValue, text: nil, url: urlPrefix + data.base64EncodedString())
    }
    var localContent: MessageContentItem {
        MessageContentItem(type: kind.rawValue, text: nil, url: nil, mediaId: uploadedMediaID,
                           fileName: name, mimeType: mimeType, fileSize: byteCount)
    }

    func preparedUpload(maximumBytes: Int) async throws -> PreparedMediaUpload {
        guard byteCount <= maximumBytes else { throw PreparedMediaUpload.UploadError.tooLarge(maximumBytes) }
        if let pendingUpload { return pendingUpload }
        return try PreparedMediaUpload(name: name, mimeType: mimeType, data: data, maximumBytes: maximumBytes)
    }

    func legacyVideo(maximumBytes: Int) async throws -> PreparedVideoUpload {
        if let pendingUpload { return try PreparedVideoUpload(video: pendingUpload, maximumBytes: maximumBytes) }
        return try PreparedVideoUpload(name: name, data: data, maximumBytes: maximumBytes)
    }

    static func displayName(for item: MessageContentItem) -> String {
        let fallback = item.type == "audio" ? Kind.audio.title : Kind.video.title
        guard let name = item.fileName, !name.isEmpty,
              name.range(of: #"^[0-9]+-[a-f0-9]{64}\.[a-z0-9]+$"#, options: .regularExpression) == nil else { return fallback }
        return name
    }

    static func withinBudget(_ clips: [Self], imageURLBytes: Int = 0, maximum: Int = encodedLimit) -> Bool {
        clips.reduce(imageURLBytes) { $0 + $1.inlineByteCount } <= maximum
    }

    static func capabilityIssue(_ attachments: [Self], modalities: [String]) -> String? {
        let blocked = Set(attachments.map(\.kind.rawValue)).subtracting(modalities)
        guard !blocked.isEmpty else { return nil }
        let media = blocked.sorted().joined(separator: " and ")
        return "Choose a model that accepts \(media), or remove those attachments to send."
    }

    /// A preview must never move or consume the file used by a resumable upload.
    func preparePreview() async throws -> URL {
        let task = Task.detached(priority: .userInitiated) {
            let upload = try playbackUpload ?? PreparedMediaUpload(
                name: name, mimeType: mimeType, data: data, maximumBytes: data.count
            )
            return try upload.makePlaybackCopy()
        }
        let file = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        defer { try? FileManager.default.removeItem(at: file) }
        try Task.checkCancellation()
        return try MediaPlaybackFiles.store(file, extension: file.pathExtension)
    }

    static func read(_ url: URL, kind: Kind, uploadLimit: Int? = nil) async throws -> Self {
        let task = Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let size = try file.seekToEnd()
            guard size > 0 else { throw ImportError.empty }
            if let uploadLimit {
                guard uploadLimit > 0, size <= UInt64(uploadLimit) else {
                    throw PreparedMediaUpload.UploadError.tooLarge(uploadLimit)
                }
            } else if size > UInt64(encodedLimit / 4 * 3) {
                throw ImportError.oversized
            }

            try file.seek(toOffset: 0)
            let header = try file.read(upToCount: 64) ?? Data()
            let mime = try await validatedType(url, kind: kind, header: header)
            try Task.checkCancellation()
            var durationSeconds: Double?
            if let duration = try? await AVURLAsset(url: url).load(.duration),
               duration.seconds.isFinite, duration.seconds > 0 {
                durationSeconds = duration.seconds
            }
            try Task.checkCancellation()
            if let uploadLimit {
                let upload = try PreparedMediaUpload(file: url, mimeType: mime, maximumBytes: uploadLimit)
                return Self(name: url.lastPathComponent, data: Data(), kind: kind, mimeType: mime,
                            durationSeconds: durationSeconds, pendingUpload: upload)
            }

            try file.seek(toOffset: 0)
            guard let data = try file.read(upToCount: Int(size)), data.count == Int(size) else {
                throw ImportError.empty
            }
            return Self(name: url.lastPathComponent, data: data, kind: kind, mimeType: mime,
                        durationSeconds: durationSeconds)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func validatedType(_ url: URL, kind: Kind, header: Data) async throws -> String {
        let detected = SpeechAudioResult.detect(header)
        switch (kind, url.pathExtension.lowercased()) {
        case (.audio, "webm"):
            let mapped = try Data(contentsOf: url, options: .alwaysMapped)
            guard AudioOnlyWebM.matches(mapped) else { throw ImportError.format }
            return "audio/webm"
        case (.audio, "m4a"), (.video, "mp4"):
            guard detected.0 == "audio/mp4" else { throw ImportError.format }
            let asset = AVURLAsset(url: url)
            let video = try await asset.loadTracks(withMediaType: .video)
            if kind == .audio {
                guard video.isEmpty else { throw ImportError.format }
                let audio = try await asset.loadTracks(withMediaType: .audio)
                guard !audio.isEmpty else { throw ImportError.format }
                return "audio/mp4"
            }
            guard !video.isEmpty else { throw ImportError.format }
            return "video/mp4"
        case (.audio, "mp3"), (.audio, "wav"), (.audio, "ogg"):
            guard detected.1 == url.pathExtension.lowercased() else { throw ImportError.format }
            return detected.0
        default: throw ImportError.format
        }
    }

    private enum ImportError: LocalizedError {
        case empty, format, oversized
        var errorDescription: String? {
            switch self {
            case .empty: return "Choose a file that contains audio or video."
            case .format: return "Choose a WAV, MP3, M4A, Ogg, audio-only WebM, or an MP4 video."
            case .oversized: return ChatMediaAttachment.budgetMessage
            }
        }
    }
}

// AVFoundation support for WebM varies by OS. Read the declared track types without decoding the media.
enum AudioOnlyWebM {
    private struct Element {
        let id: Int
        let body: Range<Int>
    }

    static func matches(_ data: Data) -> Bool {
        var cursor = data.startIndex
        guard let header = next(data, cursor: &cursor, limit: data.endIndex), header.id == 0x1A45DFA3 else { return false }
        var field = header.body.lowerBound
        var isWebM = false
        while field < header.body.upperBound {
            guard let item = next(data, cursor: &field, limit: header.body.upperBound) else { return false }
            if item.id == 0x4282 { isWebM = data[item.body].elementsEqual("webm".utf8) }
        }
        guard isWebM, let segment = next(data, cursor: &cursor, limit: data.endIndex), segment.id == 0x18538067 else { return false }
        var child = segment.body.lowerBound
        var foundAudio = false
        while child < segment.body.upperBound {
            guard let item = next(data, cursor: &child, limit: segment.body.upperBound) else { return false }
            if item.id == 0x1654AE6B {
                guard !foundAudio, audioTracks(data, in: item.body) else { return false }
                foundAudio = true
            }
        }
        return foundAudio
    }

    private static func audioTracks(_ data: Data, in range: Range<Int>) -> Bool {
        var cursor = range.lowerBound
        var foundAudio = false
        while cursor < range.upperBound {
            guard let track = next(data, cursor: &cursor, limit: range.upperBound) else { return false }
            guard track.id == 0xAE else { continue }
            var field = track.body.lowerBound
            var isAudio = false
            while field < track.body.upperBound {
                guard let item = next(data, cursor: &field, limit: track.body.upperBound) else { return false }
                if item.id == 0x83 {
                    guard item.body.count <= 8, data[item.body].drop(while: { $0 == 0 }).elementsEqual([2]) else { return false }
                    isAudio = true
                }
            }
            guard isAudio else { return false }
            foundAudio = true
        }
        return foundAudio
    }

    private static func next(_ data: Data, cursor: inout Int, limit: Int) -> Element? {
        guard let id = integer(data, cursor: &cursor, limit: limit, isID: true),
              let size = integer(data, cursor: &cursor, limit: limit, isID: false) else { return nil }
        let count = size == -1 ? limit - cursor : size
        guard count <= limit - cursor else { return nil }
        let body = cursor..<(cursor + count)
        cursor = body.upperBound
        return Element(id: id, body: body)
    }

    private static func integer(_ data: Data, cursor: inout Int, limit: Int, isID: Bool) -> Int? {
        guard cursor < limit else { return nil }
        let first = data[cursor]
        let width = first.leadingZeroBitCount + 1
        guard width <= (isID ? 4 : 8), width <= limit - cursor else { return nil }
        let mask = UInt8(0xff >> width)
        var value = Int(isID ? first : first & mask)
        for offset in 1..<width { value = (value << 8) | Int(data[cursor + offset]) }
        cursor += width
        return !isID && value == (1 << (7 * width)) - 1 ? -1 : value
    }
}
