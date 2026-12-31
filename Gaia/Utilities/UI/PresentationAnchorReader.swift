import AuthenticationServices
import SwiftUI
import UIKit

struct PresentationAnchorReader: UIViewRepresentable {
    let onResolve: (ASPresentationAnchor) -> Void

    func makeUIView(context _: Context) -> AnchorReaderView {
        let view = AnchorReaderView()
        view.onResolve = onResolve
        return view
    }

    func updateUIView(_ uiView: AnchorReaderView, context _: Context) {
        uiView.onResolve = onResolve
        DispatchQueue.main.async {
            uiView.resolveAnchorIfNeeded()
        }
    }
}

final class AnchorReaderView: UIView {
    var onResolve: ((ASPresentationAnchor) -> Void)?
    private weak var lastResolvedWindow: UIWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        resolveAnchorIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        resolveAnchorIfNeeded()
    }

    func resolveAnchorIfNeeded() {
        guard let window, window !== lastResolvedWindow else {
            return
        }

        lastResolvedWindow = window
        let onResolve = onResolve
        DispatchQueue.main.async { [weak self, weak window] in
            guard self?.window === window, let window else {
                return
            }

            onResolve?(window)
        }
    }
}
