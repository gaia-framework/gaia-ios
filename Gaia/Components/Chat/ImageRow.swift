import SwiftUI

struct ImageRow: View {
    @Binding var images: [UIImage]
    var thumbnailSize: CGFloat = 108
    var horizontalPadding: CGFloat = 16
    var rowSpacing: CGFloat = 12
    var rowHeightPadding: CGFloat = 4
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: rowSpacing) {
                ForEach(images.indices, id: \.self) { index in
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: images[index])
                            .resizable()
                            .scaledToFill()
                            .frame(width: thumbnailSize, height: thumbnailSize)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        
                        Button(action: {
                            images.remove(at: index)
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.primary)
                                .frame(width: 22, height: 22)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                    }
                }
            }
            .padding(.horizontal, horizontalPadding)
        }
        .frame(height: thumbnailSize + rowHeightPadding)
    }
}

#Preview {
    ImageRow(images: .constant([
        UIImage(systemName: "photo")!,
        UIImage(systemName: "photo.fill")!
    ]))
}
