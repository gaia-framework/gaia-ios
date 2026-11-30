import SwiftUI

struct ModalContentView: View {
    var body: some View {
        VStack {
            Text("Modal Content")
                .font(.title)
                .padding()
            
            Image(systemName: "star.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 100, height: 100)
                .foregroundStyle(Color.yellow)
                .padding()
            
            Button(action: {
                print("Modal Button tapped")
            }) {
                Text("Modal Button")
                    .font(.headline)
                    .padding()
                    .background(Color.green)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
            .padding()
        }
    }
}

struct ModalContentView_Previews: PreviewProvider {
    static var previews: some View {
        ModalContentView()
    }
}
