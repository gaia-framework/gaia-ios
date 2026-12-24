import GaiaSDK
import ImageIO
import SwiftUI

struct DebugEvidenceView: View {
    let evidence: CodeDebugEvidence
    @State private var image: CGImage?
    @State private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: evidence.label).font(.headline)
            Text("Revision \(evidence.revision.prefix(12))")
                .font(.caption.monospaced()).foregroundStyle(.secondary)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement().accessibilityLabel("Isolated browser capture")
            } else if unavailable {
                Label("Capture unavailable", systemImage: "photo")
            } else {
                ProgressView()
            }
        }
        .task(id: evidence.jpeg) {
            image = nil
            unavailable = true
            guard let data = evidence.capture,
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetType(source) as String? == "public.jpeg"
            else { return }
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
            ] as CFDictionary
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        }
    }
}
