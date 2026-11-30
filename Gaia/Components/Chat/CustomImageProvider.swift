import SwiftUI
import MarkdownUI

struct CustomImageProvider: ImageProvider {
    let action: (URL) -> Void

    func makeImage(url: URL?) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .empty:
                ProgressView()
            case .success(let image):
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 300, maxHeight: 300)
                    .contextMenu {
                        Button(action: {
                            if let url = url {
                                saveImage(from: url)
                            }
                        }) {
                            Text("Save to Photos")
                            Image(systemName: "square.and.arrow.down")
                        }
                        Button(action: {
                            if let url = url {
                                copyImage(from: url)
                            }
                        }) {
                            Text("Copy")
                            Image(systemName: "doc.on.doc")
                        }
                    }
            case .failure:
                Image(systemName: "photo")
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 300, maxHeight: 300)
            @unknown default:
                EmptyView()
            }
        }
    }
    
    private func saveImage(from url: URL) {
        DispatchQueue.global().async {
            if let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            }
        }
    }
    
    private func copyImage(from url: URL) {
        DispatchQueue.global().async {
            if let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                UIPasteboard.general.image = image
            }
        }
    }
}
