import GaiaSDK
import SwiftUI

/// The paired app and the web client authenticate independently of Assistant.
struct OpenCodeClient: View {
    let link: CodeHandoff
    let webOrigin: String?
    @Environment(\.openURL) private var openURL
    @State private var unavailable = false

    var body: some View {
        Button {
            guard let url = link.nativeURL else { return }
            openURL(url) { opened in unavailable = !opened }
        } label: {
            Label("Open in GAIA Code", systemImage: "arrow.up.forward.app")
        }
        .accessibilityIdentifier("code.open.client")
        .alert("GAIA Code couldn’t open", isPresented: $unavailable) {
            if let web = link.webURL(origin: webOrigin) {
                Button("Open in browser") { openURL(web) }
            }
            Button("Cancel", role: .cancel) { unavailable = false }
        } message: {
            Text("Install GAIA Code and use Pair app on the Code page. You can also share the session ID and enter it under Open shared session.")
        }
    }
}
