import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Isolated from the app's credentials. The receiving account is chosen in Activity.
final class ActivityShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let inputs = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = inputs.flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier(UTType.url.identifier) }
        guard providers.count == 1, let source = providers.first else { show(nil); return }
        source.loadObject(ofClass: NSURL.self) { [weak self] item, _ in
            let link = (item as? URL).flatMap { ActivityLink.githubLink($0.absoluteString) }
            DispatchQueue.main.async { self?.show(link) }
        }
    }

    private func show(_ link: String?) {
        let view = ActivityShare(link: link) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
        }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct ActivityShare: View {
    let link: String?
    let close: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if let link {
                    Section("Selected GitHub link") {
                        Text(verbatim: link).privacySensitive()
                        Text("Only the repository and pull request or release path will be copied. No data is sent to GAIA yet.")
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Button("Copy for one minute", systemImage: "doc.on.doc") {
                            UIPasteboard.general.setItems([[UTType.url.identifier: link]], options: [
                                .localOnly: true,
                                .expirationDate: Date().addingTimeInterval(60)
                            ])
                            close()
                        }
                    } footer: {
                        Text("This replaces the clipboard on this device. Open Activity in GAIA, tap + and choose a destination. Under Add a GitHub link, tap Paste to review it.")
                    }
                } else {
                    ContentUnavailableView("Choose a GitHub link", systemImage: "link",
                        description: Text("Share one HTTPS link to a pull request or release on github.com."))
                }
            }
            .navigationTitle("GAIA Activity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
            }
        }
    }
}
