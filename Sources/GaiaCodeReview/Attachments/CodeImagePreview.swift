import GaiaSDK
import SwiftUI

/// Preview the actual attachment with a bounded decode and a useful title,
/// even if the system file viewer can't present this format in a sheet.
struct CodeImagePreview: View {
    let file: CodeAttachmentFile

    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var failed = false
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    private var scale: CGFloat { min(max(1, zoom * magnification), 5) }

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    GeometryReader { size in
                        let extent = Self.displaySize(
                            image: CGSize(width: image.width, height: image.height),
                            viewport: size.size, zoom: scale)
                        ScrollView([.horizontal, .vertical]) {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .frame(width: extent.width, height: extent.height)
                                .frame(minWidth: size.size.width, minHeight: size.size.height)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(verbatim: file.metadata.name))
                                .accessibilityValue(Double(scale).formatted(.percent))
                                .accessibilityIdentifier("code.attachments.image")
                        }
                        .defaultScrollAnchor(.center)
                        .simultaneousGesture(MagnifyGesture()
                            .updating($magnification) { value, state, _ in state = value.magnification }
                            .onEnded { value in zoom = min(max(1, zoom * value.magnification), 5) })
                        .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                    }
                } else if failed {
                    ContentUnavailableView("Can’t preview this image", systemImage: "photo")
                } else {
                    ProgressView("Opening image…")
                }
            }
            .privacySensitive()
            .task {
                let image = await CodeMediaImporter.thumbnail(file, maximum: 4096)
                guard !Task.isCancelled else { return }
                self.image = image
                failed = image == nil
            }
            .navigationTitle(file.metadata.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("code.attachments.done")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Zoom out", systemImage: "minus.magnifyingglass") { zoom = max(1, zoom / 2) }
                        .disabled(zoom <= 1)
                    Button("Zoom in", systemImage: "plus.magnifyingglass") { zoom = min(5, zoom * 2) }
                        .disabled(zoom >= 5)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 720, minHeight: 320, idealHeight: 560)
        #endif
    }

    /// Scale only the fitted image. A wide screenshot
    /// should not acquire a full screen of blank vertical scrolling at 2×.
    static func displaySize(image: CGSize, viewport: CGSize, zoom: CGFloat) -> CGSize {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let fit = min(viewport.width / image.width, viewport.height / image.height)
        return CGSize(width: image.width * fit * zoom, height: image.height * fit * zoom)
    }
}
