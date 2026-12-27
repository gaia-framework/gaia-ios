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
                        ScrollView([.horizontal, .vertical]) {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .scaledToFit()
                                .frame(width: size.size.width * scale, height: size.size.height * scale)
                                .accessibilityLabel(Text(verbatim: file.metadata.name))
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
}
