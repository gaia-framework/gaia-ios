import SwiftUI

struct BottomSheetContentView: View {
    var body: some View {
        VStack {
            Text("Bottom Sheet Content Second")
                .font(.title)
                .foregroundStyle(Color.white)
                .padding()
            
            Image(systemName: "star.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 100, height: 100)
                .foregroundStyle(Color.yellow)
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
        }
    }
}

struct BottomSheetContentView_Previews: PreviewProvider {
    static var previews: some View {
        BottomSheetContentView()
    }
}
