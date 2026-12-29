import SwiftUI
import UIKit

struct ChatScrollViewportState: Equatable {
    let offsetY: CGFloat
    let distanceFromBottom: CGFloat
    let isNearBottom: Bool
}

struct MessageInputHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let nextValue = nextValue()

        guard nextValue > 0 else {
            return
        }

        value = nextValue
    }
}

// SwiftUI's initial bottom anchoring can settle before the final input inset and
// lazy content sizes are fully resolved, so we run one controlled UIKit pass.
struct InitialBottomScrollCorrector: UIViewRepresentable {
    let isActive: Bool
    let trigger: String
    let onSettledAtBottom: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context _: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.update(
            view: uiView,
            isActive: isActive,
            trigger: trigger,
            onSettledAtBottom: onSettledAtBottom
        )
    }

    final class Coordinator {
        private struct Metrics {
            let contentHeight: CGFloat
            let boundsHeight: CGFloat
            let insetTop: CGFloat
            let insetBottom: CGFloat

            func isClose(to other: Metrics) -> Bool {
                abs(contentHeight - other.contentHeight) <= 0.5 &&
                abs(boundsHeight - other.boundsHeight) <= 0.5 &&
                abs(insetTop - other.insetTop) <= 0.5 &&
                abs(insetBottom - other.insetBottom) <= 0.5
            }
        }

        private var generation = 0
        private var runningTrigger: String?

        func update(
            view: UIView,
            isActive: Bool,
            trigger: String,
            onSettledAtBottom: @escaping () -> Void
        ) {
            guard isActive else {
                generation += 1
                runningTrigger = nil
                return
            }

            guard runningTrigger != trigger else {
                return
            }

            runningTrigger = trigger
            generation += 1

            runCorrectionPass(
                from: view,
                generation: generation,
                attempt: 0,
                stableSampleCount: 0,
                previousMetrics: nil,
                onSettledAtBottom: onSettledAtBottom
            )
        }

        private func runCorrectionPass(
            from view: UIView,
            generation: Int,
            attempt: Int,
            stableSampleCount: Int,
            previousMetrics: Metrics?,
            onSettledAtBottom: @escaping () -> Void
        ) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self, weak view] in
                guard let self,
                      let view,
                      generation == self.generation else {
                    return
                }

                guard let scrollView = self.enclosingScrollView(from: view),
                      scrollView.bounds.height > 0 else {
                    self.retryOrFinish(
                        from: view,
                        generation: generation,
                        attempt: attempt,
                        stableSampleCount: stableSampleCount,
                        previousMetrics: previousMetrics,
                        onSettledAtBottom: onSettledAtBottom
                    )
                    return
                }

                scrollView.layoutIfNeeded()

                let adjustedInset = scrollView.adjustedContentInset
                let metrics = Metrics(
                    contentHeight: scrollView.contentSize.height,
                    boundsHeight: scrollView.bounds.height,
                    insetTop: adjustedInset.top,
                    insetBottom: adjustedInset.bottom
                )

                let minimumOffsetY = -adjustedInset.top
                let maximumOffsetY = max(
                    minimumOffsetY,
                    scrollView.contentSize.height - scrollView.bounds.height + adjustedInset.bottom
                )

                UIView.performWithoutAnimation {
                    scrollView.setContentOffset(
                        CGPoint(x: scrollView.contentOffset.x, y: maximumOffsetY),
                        animated: false
                    )
                    scrollView.layoutIfNeeded()
                }

                let distanceFromTrueBottom = abs(scrollView.contentOffset.y - maximumOffsetY)
                let isMetricsStable = previousMetrics?.isClose(to: metrics) ?? false
                let isSettledAtBottom = distanceFromTrueBottom <= 0.5 && isMetricsStable
                let nextStableSampleCount = isSettledAtBottom ? stableSampleCount + 1 : 0

                if nextStableSampleCount >= 3 {
                    self.runningTrigger = nil
                    onSettledAtBottom()
                    return
                }

                self.retryOrFinish(
                    from: view,
                    generation: generation,
                    attempt: attempt + 1,
                    stableSampleCount: nextStableSampleCount,
                    previousMetrics: metrics,
                    onSettledAtBottom: onSettledAtBottom
                )
            }
        }

        private func retryOrFinish(
            from view: UIView,
            generation: Int,
            attempt: Int,
            stableSampleCount: Int,
            previousMetrics: Metrics?,
            onSettledAtBottom: @escaping () -> Void
        ) {
            guard attempt < 90 else {
                runningTrigger = nil
                onSettledAtBottom()
                return
            }

            runCorrectionPass(
                from: view,
                generation: generation,
                attempt: attempt,
                stableSampleCount: stableSampleCount,
                previousMetrics: previousMetrics,
                onSettledAtBottom: onSettledAtBottom
            )
        }

        private func enclosingScrollView(from view: UIView) -> UIScrollView? {
            var current: UIView? = view

            while let candidate = current {
                if let scrollView = candidate as? UIScrollView {
                    return scrollView
                }

                current = candidate.superview
            }

            return nil
        }
    }
}

/// Measure the same row on both sides of a page insertion. Heights can vary with
/// Dynamic Type, Markdown and saved media. Do not fight a subsequent user gesture.
@MainActor
final class TranscriptAnchorProbe {
    private let views = NSMapTable<NSString, UIView>.strongToWeakObjects()
    private var generation = UUID()

    func register(_ view: UIView, for id: String) {
        views.setObject(view, forKey: id as NSString)
    }

    func preserve(_ id: String) -> Bool {
        guard let row = views.object(forKey: id as NSString), let window = row.window else { return false }
        var parent: UIView? = row.superview
        while parent != nil, !(parent is UIScrollView) { parent = parent?.superview }
        guard let scroll = parent as? UIScrollView else { return false }
        let y = row.convert(.zero, to: window).y
        generation = UUID()
        let token = generation
        Task { @MainActor [weak self, weak scroll, weak window] in
            for _ in 0..<3 {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, let scroll, let window, self.generation == token,
                      let updated = self.views.object(forKey: id as NSString), updated.window === window,
                      !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else { return }
                let delta = updated.convert(.zero, to: window).y - y
                if abs(delta) > 0.5 {
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y + delta), animated: false)
                }
            }
        }
        return true
    }
}

struct TranscriptAnchorRow: UIViewRepresentable {
    let id: String
    let probe: TranscriptAnchorProbe
    func makeUIView(context _: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: UIView, context _: Context) { probe.register(view, for: id) }
}
