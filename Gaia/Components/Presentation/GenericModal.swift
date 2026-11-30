import SwiftUI

struct GenericModal<Content: View>: View {
    @Environment(\.presentationMode) var presentationMode
    let content: Content
    
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    
    var body: some View {
        VStack {
            content
                .padding()
            
            Button(action: {
                presentationMode.wrappedValue.dismiss()
            }) {
                Text("Dismiss")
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

struct GenericModal_Previews: PreviewProvider {
    static var previews: some View {
        GenericModal {
            Text("This is a generic modal view")
                .font(.largeTitle)
        }
    }
}
