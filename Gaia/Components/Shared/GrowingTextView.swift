import SwiftUI

struct GrowingTextView: UIViewRepresentable {
    @Binding var text: String
    var minHeight: CGFloat
    var maxHeight: CGFloat
    var onHeightChange: (CGFloat) -> Void

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        textView.font = UIFont.systemFont(ofSize: 17)
        textView.backgroundColor = .clear
        textView.isScrollEnabled = false  // ✅ Default: No scrolling until needed
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
        textView.textContainer.lineBreakMode = .byWordWrapping
        textView.delegate = context.coordinator

        // ✅ Lock width to prevent horizontal expansion
        let fixedWidth = UIScreen.main.bounds.width - 72 - 50
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.widthAnchor.constraint(equalToConstant: fixedWidth).isActive = true

        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        textView.text = text
        textView.textColor = UIColor.label

        let textWidth = UIScreen.main.bounds.width - 72 - 50
        let size = textView.sizeThatFits(CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude))

        let newHeight = min(maxHeight, max(minHeight, size.height))

        // ✅ Enable scrolling immediately when height exceeds maxHeight
        textView.isScrollEnabled = newHeight >= maxHeight

        DispatchQueue.main.async {
            onHeightChange(newHeight)
        }
    }

    func makeCoordinator() -> Coordinator {
        return Coordinator(self)
    }

    class Coordinator: NSObject, UITextViewDelegate {
        var parent: GrowingTextView
        private var isPasting = false  // ✅ Track when a paste event is happening

        init(_ parent: GrowingTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            DispatchQueue.main.async {
                self.parent.text = textView.text
                let textWidth = UIScreen.main.bounds.width - 72 - 50
                let size = textView.sizeThatFits(CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude))
                let newHeight = min(self.parent.maxHeight, max(self.parent.minHeight, size.height))

                // ✅ Ensure scrolling activates when max height is reached
                textView.isScrollEnabled = newHeight >= self.parent.maxHeight

                self.parent.onHeightChange(newHeight)
            }
        }

        // ✅ Detect and handle paste events properly
        func textView(_: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text.count > 50 {  // Large paste detected
                isPasting = true
                DispatchQueue.main.async {
                    let textWidth = UIScreen.main.bounds.width - 72 - 50
                    let estimatedHeight = self.parent.measureTextHeight(text, width: textWidth)

                    // ✅ Lock height BEFORE UIKit applies incorrect expansion
                    self.parent.onHeightChange(min(self.parent.maxHeight, estimatedHeight))
                }
            }
            return true
        }

        // ✅ Ensure proper height update after paste completes
        func textViewDidChangeSelection(_ textView: UITextView) {
            if isPasting {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    let textWidth = UIScreen.main.bounds.width - 72 - 50
                    let newHeight = self.parent.measureTextHeight(textView.text, width: textWidth)

                    if newHeight >= self.parent.maxHeight {
                        textView.isScrollEnabled = true
                    }

                    self.parent.onHeightChange(newHeight)
                    self.isPasting = false  // ✅ Reset flag after paste finishes
                }
            }
        }
    }

    // ✅ Pre-measure text height before applying changes
    func measureTextHeight(_ text: String, width: CGFloat) -> CGFloat {
        let textView = UITextView()
        textView.font = UIFont.systemFont(ofSize: 17)
        textView.text = text
        return min(maxHeight, max(minHeight, textView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height))
    }
}
