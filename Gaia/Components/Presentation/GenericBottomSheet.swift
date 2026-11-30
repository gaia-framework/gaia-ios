import SwiftUI

struct GenericBottomSheet<Content: View>: View {
    @Binding var isVisible: Bool
    @State private var offset: CGFloat = 0
    let content: Content
    
    init(isVisible: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self._isVisible = isVisible
        self.content = content()
    }
    
    var body: some View {
        GeometryReader { geometry in
            VStack {
                Spacer()
                VStack {
                    Capsule()
                        .fill(Color.gray)
                        .frame(width: 40, height: 6)
                        .padding(10)
                    
                    content // Display the passed content
                    
                    Spacer()
                }
                .frame(width: geometry.size.width, height: geometry.size.height * 0.9) // 90% of screen height
                .background(Color(hex: 0x282828))
                .cornerRadius(20)
                .shadow(radius: 20)
                .offset(y: max(self.offset, 0))
                .gesture(
                    DragGesture()
                        .onChanged { gesture in
                            self.offset = gesture.translation.height
                        }
                        .onEnded { _ in
                            if self.offset > 100 {
                                withAnimation {
                                    self.isVisible = false
                                }
                            }
                            self.offset = 0
                        }
                )
            }
        }
        .edgesIgnoringSafeArea(.all)
        .background(Color.black.opacity(isVisible ? 0.3 : 0).onTapGesture {
            withAnimation {
                isVisible = false
            }
        })
    }
}

struct GenericBottomSheet_Previews: PreviewProvider {
    static var previews: some View {
        GenericBottomSheet(isVisible: .constant(true)) {
            Text("Bottom Sheet Content")
                .font(.title)
                .foregroundStyle(Color.white)
                .padding()
        }
    }
}
