import SwiftUI

struct BottomSheetView: View {
    @Binding var isVisible: Bool
    @State private var offset: CGFloat = 0
    
    var body: some View {
        GeometryReader { geometry in
            VStack {
                Spacer()
                VStack {
                    Capsule()
                        .fill(Color.gray)
                        .frame(width: 40, height: 6)
                        .padding(10)
                    
                    Text("Bottom Sheet Content")
                        .font(.title)
                        .foregroundStyle(Color.white)
                        .padding()
                    
                    Image(systemName: "star.fill")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 100, height: 100)
                        .padding()
                    
                    Button(action: {
                        print("Button tapped")
                    }) {
                        Text("Press Me")
                            .font(.headline)
                            .padding()
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                    }
                    .padding()
                    
                    Spacer()
                }
                .frame(width: geometry.size.width, height: geometry.size.height * 0.8) // 80% of screen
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

struct BottomSheetView_Previews: PreviewProvider {
    static var previews: some View {
        BottomSheetView(isVisible: .constant(true))
    }
}
