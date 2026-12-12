import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import GaiaSDK

struct LibraryImageUpload: View {
    private struct Entry: Identifiable {
        let id = UUID()
        let file: URL
        let mime: String
        let suffix: String
        let preview: UIImage
        var name: String
        var failure: String?
    }

    let service: MediaLibraryService
    var maximumCount: Int? = nil
    let onSaved: (MediaItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var entries: [Entry] = []
    @State private var pickingFiles = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var busy = false
    @State private var error: String?
    nonisolated private static let byteLimit = 20 * 1024 * 1024

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Choose files", systemImage: "folder") { pickingFiles = true }
                    PhotosPicker(selection: $photos, maxSelectionCount: max(1, min(50, (maximumCount ?? 50) - entries.count)),
                                 matching: .images, preferredItemEncoding: .compatible) {
                        Label("Choose photos", systemImage: "photo.on.rectangle")
                    }
                    PasteButton(supportedContentTypes: [.png, .jpeg, .webP]) { providers in
                        Task { await paste(providers) }
                    }
                } footer: {
                    Text("PNG, JPEG or WebP. Up to 20 MB per image.")
                }.disabled(busy || entries.count >= (maximumCount ?? Int.max))
                ForEach($entries) { $entry in
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 10))
                    layout {
                        Image(uiImage: entry.preview).resizable().scaledToFit().frame(width: 54, height: 54)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading) {
                            HStack {
                                TextField("File name", text: $entry.name)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.done)
                                    .frame(minHeight: 44)
                                    .accessibilityLabel("File name")
                                Text("." + entry.suffix).foregroundStyle(.secondary).fixedSize()
                            }
                            if let failure = entry.failure { Text(failure).font(.caption).foregroundStyle(.red) }
                        }
                        Button(role: .destructive) {
                            remove(entry)
                        } label: {
                            if typeSize.isAccessibilitySize {
                                Label("Remove", systemImage: "minus.circle").frame(minHeight: 44)
                            } else {
                                Image(systemName: "minus.circle").frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove " + entry.name)
                    }
                }.disabled(busy)
                if let error { Text(error).foregroundStyle(.red) }
                if busy { ProgressView("Processing images…") }
            }
            .gaiaReadableListContent()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Upload images")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(entries.isEmpty || busy)
                }
            }
            .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.png, .jpeg, .webP], allowsMultipleSelection: maximumCount != 1) { result in
                switch result {
                case .success(let urls):
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false }
                        for url in urls {
                            do { try await add(.file(url)) }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                case .failure(let failure):
                    if (failure as? CocoaError)?.code != .userCancelled {
                        error = failure.localizedDescription
                    }
                }
            }
            .onChange(of: photos) { _, chosen in
                guard !chosen.isEmpty else { return }
                busy = true
                Task {
                    defer { busy = false; photos = [] }
                    error = nil
                    for photo in chosen {
                        do {
                            guard let data = try await photo.loadTransferable(type: Data.self) else { throw NativeImageError.unavailable }
                            try await add(.bytes(data, "Photo"))
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onDisappear { for entry in entries { try? FileManager.default.removeItem(at: entry.file) } }
    }

    nonisolated private static func uploadError(_ message: String) -> NSError {
        NSError(domain: "LibraryImageUpload", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func paste(_ providers: [NSItemProvider]) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        for provider in providers {
            guard let type = [UTType.png, .jpeg, .webP].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) else { continue }
            do {
                let data: Data = try await withCheckedThrowingContinuation { continuation in
                    provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, failure in
                        if let data { continuation.resume(returning: data) }
                        else { continuation.resume(throwing: failure ?? NativeImageError.invalid) }
                    }
                }
                try await add(.bytes(data, provider.suggestedName ?? "Pasted image"))
            } catch { self.error = error.localizedDescription }
        }
    }

    private enum Source: Sendable {
        case file(URL)
        case bytes(Data, String)
    }

    private func add(_ source: Source) async throws {
        guard entries.count < (maximumCount ?? Int.max) else {
            throw Self.uploadError("The reference limit has been reached.")
        }
        let entry = try await Self.prepare(source)
        entries.append(entry)
    }

    // Keep file access, ImageIO validation and thumbnail decoding off the main actor.
    nonisolated private static func prepare(_ source: Source) async throws -> Entry {
        switch source {
        case .file(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let length = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            guard let length, length <= byteLimit else { throw uploadError("Images must be 20 MB or smaller.") }
            return try stage(Data(contentsOf: url, options: .mappedIfSafe), name: url.lastPathComponent)
        case .bytes(let data, let name):
            return try stage(data, name: name)
        }
    }

    nonisolated private static func stage(_ data: Data, name: String) throws -> Entry {
        guard data.count <= byteLimit else { throw uploadError("Images must be 20 MB or smaller.") }
        let original = try OriginalNativeImage.validated(data: data, mimeType: nil, fileName: name)
        let thumbnail = try original.preview(maximumDimension: 162)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try original.data.write(to: file, options: [.atomic, .completeFileProtection])
        let base = (name as NSString).deletingPathExtension
        return Entry(file: file, mime: original.mimeType, suffix: (original.fileName as NSString).pathExtension,
                     preview: UIImage(cgImage: thumbnail), name: base.isEmpty ? "Image" : String(base.prefix(160)))
    }

    private func remove(_ entry: Entry) {
        try? FileManager.default.removeItem(at: entry.file)
        entries.removeAll { $0.id == entry.id }
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let authority = service.authorizationGeneration
        for entry in entries {
            guard service.authorizationGeneration == authority else { return }
            do {
                let stem = String(entry.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
                let suffix = "." + entry.suffix
                let name = stem.lowercased().hasSuffix(suffix) ? stem : (stem.isEmpty ? "Image" : stem) + suffix
                let item = try await service.uploadImage(data: Data(contentsOf: entry.file, options: .mappedIfSafe), mimeType: entry.mime, fileName: name)
                guard service.authorizationGeneration == authority else { return }
                onSaved(item)
                remove(entry)
            } catch {
                if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index].failure = error.localizedDescription }
            }
        }
        if entries.isEmpty { dismiss() }
    }
}
