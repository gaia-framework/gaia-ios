import GaiaSDK
import QuickLook
import SwiftUI

/// Visible image tiles fetch just in time. Audio and movies transfer only on demand.
struct CodeAttachmentTile: View {
    @ScaledMetric(relativeTo: .caption) private var labelWidth: CGFloat = 114

    let item: CodeAttachment
    var local: CodeAttachmentFile?
    var load: (@MainActor () async throws -> CodeAttachmentFile)?
    var remove: (() -> Void)?

    @State private var download: CodeAttachmentFile?
    @State private var thumbnail: CGImage?
    @State private var preview: URL?
    @State private var showingImage = false
    @State private var loading = false
    @State private var failed = false
    @State private var requested = false
    @State private var retry = 0

    private var icon: String {
        switch item.kind {
        case .image: "photo"
        case .audio: "waveform"
        case .video: "film"
        case nil: "doc"
        }
    }

    private var description: String {
        if failed { return "Retry preview" }
        return ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 6) {
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 66, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        if loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: failed ? "arrow.clockwise" : icon)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).truncationMode(.middle)
                            Text(description).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .font(.caption)
                        .frame(maxWidth: min(210, labelWidth), alignment: .leading)
                    }
                }
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(failed ? "Retry \(item.name)" : "Preview \(item.name)")
            .accessibilityValue(loading ? "Preparing preview" : description)
            .accessibilityHint(failed ? "Try loading this attachment again." : "Open the attachment preview.")
            .accessibilityIdentifier("code.attachments.preview")
            .help(item.name)

            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: activityHitHeight)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Remove \(item.name)")
                .accessibilityHint("Removes this file from your draft.")
                .accessibilityIdentifier("code.attachments.remove")
                .help("Remove attachment")
            }
        }
        .buttonStyle(.plain)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
        .quickLookPreview($preview)
        .sheet(isPresented: $showingImage) {
            if let file = local ?? download {
                CodeImagePreview(file: file)
            }
        }
        .task(id: retry) { await prepare() }
        .onDisappear {
            if preview == nil && !showingImage {
                download = nil
                thumbnail = nil
                requested = false
            }
        }
    }

    private func open() {
        if let file = local ?? download {
            show(file)
        } else {
            requested = true
            if !loading { retry += 1 }
        }
    }

    private func show(_ file: CodeAttachmentFile) {
        if item.kind == .image {
            showingImage = true
        } else {
            preview = file.previewURL
        }
    }

    private func prepare() async {
        guard requested || item.kind == .image else { return }
        loading = true
        failed = false
        defer { loading = false }

        do {
            let file: CodeAttachmentFile
            if let existing = local ?? download {
                file = existing
            } else if let load {
                // Avoid starting downloads when quickly scrolling through history.
                if !requested { try await Task.sleep(for: .milliseconds(180)) }
                file = try await load()
                try Task.checkCancellation()
                download = file
            } else {
                return
            }

            if item.kind == .image && thumbnail == nil {
                let image = await CodeMediaImporter.thumbnail(file)
                try Task.checkCancellation()
                thumbnail = image
            }
            if requested {
                requested = false
                show(file)
            }
        } catch {
            guard !Task.isCancelled else { return }
            failed = true
            requested = false
        }
    }
}
