import GaiaSDK
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One draft per composer. Changing a model keeps its files visible for removal
/// or for returning to a compatible model. Imports never contact the backend.
@MainActor @Observable
public final class CodeAttachmentDraft {
    public private(set) var files: [CodeAttachmentFile] = []
    public private(set) var importing = false
    private(set) var error: String?

    @ObservationIgnored private var importTask: Task<Void, Never>?
    private var generation = UUID()

    public init() {}

    public var occupied: Bool { importing || !files.isEmpty }
    public var ids: [String] { files.map(\.id) }

    public func ready(for kinds: Set<CodeAttachment.Kind>) -> Bool {
        !importing && error == nil && files.allSatisfy { file in
            guard let kind = file.metadata.kind else { return false }
            return kinds.contains(kind)
        }
    }

    public func clear() {
        cancelImport()
        files = []
        error = nil
    }

    public func clearIfSubmitted(_ submitted: [CodeAttachmentFile]) {
        if !importing && submitted.map(\.id) == ids { clear() }
    }

    func remove(_ file: CodeAttachmentFile) {
        guard !importing else { return }
        files.removeAll { $0.id == file.id }
        error = nil
    }

    func cancelImport() {
        generation = UUID()
        importTask?.cancel()
        importTask = nil
        importing = false
    }

    func dismissError() {
        error = nil
    }

    func report(_ problem: Error) {
        guard !(problem is CancellationError) else { return }
        error = (problem as? CodeAttachmentError)?.errorDescription ?? "Couldn’t open this file. Choose a different one."
    }

    func append(_ newFiles: [CodeAttachmentFile], kinds: Set<CodeAttachment.Kind>) throws {
        let newItems = newFiles.map(\.metadata)
        try CodeAttachment.validate(newItems, supported: kinds)
        let combined = files + newFiles
        try CodeAttachment.validate(combined.map(\.metadata), supported: Set(CodeAttachment.Kind.allCases))
        files = combined
        error = nil
    }

    func choose(_ urls: [URL], kinds: Set<CodeAttachment.Kind>) {
        begin(count: urls.count, kinds: kinds) { index in
            try await CodeMediaImporter.pick(urls[index])
        }
    }

    func choose(_ photos: [PhotosPickerItem], kinds: Set<CodeAttachment.Kind>) {
        begin(count: photos.count, kinds: kinds) { index in
            guard let item = try await photos[index].loadTransferable(type: CodePickedMedia.self) else {
                throw CodeAttachmentError.invalidFile
            }
            return item.file
        }
    }

    private static let pasteFormats: [UTType] = [.png, .jpeg, .webP, .heic, .heif, .tiff, .gif]

    #if os(macOS)
    static func imageData(from clipboard: NSPasteboard) -> Data? {
        pasteFormats.lazy.compactMap { clipboard.data(forType: .init($0.identifier)) }.first
    }
    #endif

    @discardableResult
    func paste(kinds: Set<CodeAttachment.Kind>) -> Bool {
        guard !importing else { return false }
        #if os(macOS)
        let data = Self.imageData(from: .general)
        #else
        let clipboard = UIPasteboard.general
        guard clipboard.hasImages else { return false }
        let data = Self.pasteFormats.lazy.compactMap { clipboard.data(forPasteboardType: $0.identifier) }.first
            ?? clipboard.image?.pngData()
        #endif
        guard let data else { return false }
        begin(count: 1, kinds: kinds) { _ in try await CodeMediaImporter.paste(data) }
        return true
    }

    private func begin(
        count: Int, kinds: Set<CodeAttachment.Kind>,
        load: @escaping @MainActor (Int) async throws -> CodeAttachmentFile
    ) {
        guard !importing, count > 0 else { return }
        guard count <= CodeAttachment.maximumCount - files.count else {
            report(CodeAttachmentError.tooMany)
            return
        }
        importing = true
        error = nil
        let token = generation
        let used = files.reduce(0) { $0 + $1.metadata.size }

        importTask = Task { [weak self] in
            defer {
                if let self, generation == token {
                    importing = false
                    importTask = nil
                }
            }
            do {
                var available = CodeAttachment.maximumTotalBytes - used
                var staged: [CodeAttachmentFile] = []
                for index in 0..<count {
                    try Task.checkCancellation()
                    let file = try await load(index)
                    guard file.metadata.size <= available else { throw CodeAttachmentError.totalTooLarge }
                    available -= file.metadata.size
                    staged.append(file)
                }
                try Task.checkCancellation()
                guard let self, generation == token else { return }
                try append(staged, kinds: kinds)
            } catch {
                guard let self, generation == token, !Task.isCancelled else { return }
                report(error)
            }
        }
    }

    deinit {
        importTask?.cancel()
    }
}
