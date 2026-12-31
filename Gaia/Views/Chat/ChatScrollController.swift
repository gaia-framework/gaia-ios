import SwiftUI

enum ChatScrollToBottomButtonVisibilityChange: Equatable {
    case none
    case set(isVisible: Bool, animated: Bool)
}

struct ChatScrollControllerStateChange {
    let nextState: ChatScrollControllerState?
    let buttonVisibilityChange: ChatScrollToBottomButtonVisibilityChange
}

struct ChatScrollControllerState: Equatable {
    var shouldAutoFollowStreaming = true
    var hasPerformedInitialConversationScroll = false
    var isInitialConversationPositioning = true
    var isNearBottom = true
    var shouldShowScrollToBottomButton = false
    var isProgrammaticScrollToBottomInProgress = false
    var scrollToBottomRequestGeneration = 0
    var isAwayFromBottomForSettleChecks = false

    mutating func resetForConversationChange() -> ChatScrollToBottomButtonVisibilityChange {
        scrollToBottomRequestGeneration += 1
        hasPerformedInitialConversationScroll = false
        isInitialConversationPositioning = true
        shouldAutoFollowStreaming = true
        isNearBottom = true
        isProgrammaticScrollToBottomInProgress = false
        shouldShowScrollToBottomButton = false
        isAwayFromBottomForSettleChecks = false
        return .set(isVisible: false, animated: false)
    }

    mutating func prepareForInitialConversationScroll() -> ChatScrollToBottomButtonVisibilityChange {
        isInitialConversationPositioning = true
        shouldAutoFollowStreaming = true
        isNearBottom = true
        isProgrammaticScrollToBottomInProgress = false
        return .set(isVisible: false, animated: false)
    }

    mutating func completeInitialConversationScroll(focusingSource: Bool = false) -> ChatScrollToBottomButtonVisibilityChange {
        guard !hasPerformedInitialConversationScroll else {
            return .none
        }

        hasPerformedInitialConversationScroll = true
        isInitialConversationPositioning = false
        shouldAutoFollowStreaming = !focusingSource
        isNearBottom = !focusingSource
        shouldShowScrollToBottomButton = focusingSource
        isProgrammaticScrollToBottomInProgress = false
        isAwayFromBottomForSettleChecks = focusingSource
        return .set(isVisible: focusingSource, animated: false)
    }

    func updateViewport(
        oldState: ChatScrollViewportState,
        newState: ChatScrollViewportState,
        hideScrollToBottomButtonDistance: CGFloat,
        showScrollToBottomButtonDistance: CGFloat
    ) -> ChatScrollControllerStateChange {
        var nextState = self
        let buttonVisibilityChange = nextState.applyViewportUpdate(
            oldState: oldState,
            newState: newState,
            hideScrollToBottomButtonDistance: hideScrollToBottomButtonDistance,
            showScrollToBottomButtonDistance: showScrollToBottomButtonDistance
        )

        return ChatScrollControllerStateChange(
            nextState: nextState == self ? nil : nextState,
            buttonVisibilityChange: buttonVisibilityChange
        )
    }

    private mutating func applyViewportUpdate(
        oldState: ChatScrollViewportState,
        newState: ChatScrollViewportState,
        hideScrollToBottomButtonDistance: CGFloat,
        showScrollToBottomButtonDistance: CGFloat
    ) -> ChatScrollToBottomButtonVisibilityChange {
        isAwayFromBottomForSettleChecks = newState.distanceFromBottom > hideScrollToBottomButtonDistance

        if isInitialConversationPositioning || !hasPerformedInitialConversationScroll {
            isNearBottom = true
            shouldAutoFollowStreaming = true
            isProgrammaticScrollToBottomInProgress = false
            isAwayFromBottomForSettleChecks = false
            return .set(isVisible: false, animated: false)
        }

        let isAtBottom = newState.distanceFromBottom <= hideScrollToBottomButtonDistance
        let didMoveAwayFromBottom = newState.distanceFromBottom > oldState.distanceFromBottom + 2

        if isAtBottom {
            return finishScrollToBottomState()
        }

        isNearBottom = false

        if isProgrammaticScrollToBottomInProgress {
            return .set(isVisible: true, animated: true)
        }

        if didMoveAwayFromBottom {
            shouldAutoFollowStreaming = false
        }

        if newState.distanceFromBottom >= showScrollToBottomButtonDistance,
           didMoveAwayFromBottom || !shouldAutoFollowStreaming || shouldShowScrollToBottomButton {
            return .set(isVisible: true, animated: true)
        }

        return .none
    }

    @available(iOS 18.0, *)
    func handleScrollPhaseChange(
        _ newPhase: ScrollPhase,
        hideScrollToBottomButtonDistance: CGFloat
    ) -> ChatScrollControllerStateChange {
        var nextState = self
        let buttonVisibilityChange = nextState.applyScrollPhaseChange(
            newPhase,
            hideScrollToBottomButtonDistance: hideScrollToBottomButtonDistance
        )

        return ChatScrollControllerStateChange(
            nextState: nextState == self ? nil : nextState,
            buttonVisibilityChange: buttonVisibilityChange
        )
    }

    @available(iOS 18.0, *)
    private mutating func applyScrollPhaseChange(
        _ newPhase: ScrollPhase,
        hideScrollToBottomButtonDistance _: CGFloat
    ) -> ChatScrollToBottomButtonVisibilityChange {
        guard hasPerformedInitialConversationScroll,
              !isInitialConversationPositioning else {
            return .none
        }

        if newPhase == .tracking || newPhase == .interacting {
            if !isProgrammaticScrollToBottomInProgress && !isNearBottom {
                shouldAutoFollowStreaming = false
            }

            if isProgrammaticScrollToBottomInProgress {
                return cancelProgrammaticScrollToBottom(keepButtonVisible: !isNearBottom)
            }
        }

        if newPhase == .idle {
            if isNearBottom || !isAwayFromBottomForSettleChecks {
                return finishScrollToBottomState()
            }

            if isProgrammaticScrollToBottomInProgress {
                return .set(isVisible: true, animated: true)
            }
        }

        return .none
    }

    mutating func prepareForImmediateScrollToBottom() -> ChatScrollToBottomButtonVisibilityChange {
        scrollToBottomRequestGeneration += 1
        shouldAutoFollowStreaming = true
        isProgrammaticScrollToBottomInProgress = false
        isNearBottom = true
        return .set(isVisible: false, animated: false)
    }

    mutating func prepareForAnimatedScrollToBottomRequest() -> ChatScrollToBottomButtonVisibilityChange {
        scrollToBottomRequestGeneration += 1
        shouldAutoFollowStreaming = true
        isProgrammaticScrollToBottomInProgress = true
        isNearBottom = false
        return .set(isVisible: true, animated: false)
    }

    mutating func resolveAnimatedScrollToBottomRequest(
        hideScrollToBottomButtonDistance _: CGFloat
    ) -> ChatScrollToBottomButtonVisibilityChange {
        if !isAwayFromBottomForSettleChecks || isNearBottom {
            return finishScrollToBottomState()
        }

        isProgrammaticScrollToBottomInProgress = false
        shouldAutoFollowStreaming = false
        isNearBottom = false
        return .set(isVisible: true, animated: false)
    }

    mutating func cancelProgrammaticScrollToBottom(
        keepButtonVisible: Bool
    ) -> ChatScrollToBottomButtonVisibilityChange {
        scrollToBottomRequestGeneration += 1
        isProgrammaticScrollToBottomInProgress = false
        shouldAutoFollowStreaming = false

        guard keepButtonVisible else {
            return .none
        }

        return .set(isVisible: true, animated: false)
    }

    mutating func finishScrollToBottomState() -> ChatScrollToBottomButtonVisibilityChange {
        shouldAutoFollowStreaming = true
        isNearBottom = true
        isProgrammaticScrollToBottomInProgress = false
        isAwayFromBottomForSettleChecks = false
        return .set(isVisible: false, animated: true)
    }
}
/// Keeps the beginning of the rendered history stable while new messages arrive.
struct ChatHistoryWindow {
    private(set) var firstVisibleID: String?
    let batchSize: Int

    init(batchSize: Int = 40) {
        self.batchSize = max(1, batchSize)
    }

    func startIndex(in ids: [String]) -> Int {
        if let firstVisibleID, let index = ids.firstIndex(of: firstVisibleID) {
            return index
        }
        return max(0, ids.count - batchSize)
    }

    mutating func synchronize(with ids: [String]) {
        guard !ids.isEmpty else { return }
        firstVisibleID = ids[startIndex(in: ids)]
    }

    mutating func reveal(_ messageID: String, in ids: [String]) -> Bool {
        guard let index = ids.firstIndex(of: messageID) else { return false }
        firstVisibleID = ids[min(index, startIndex(in: ids))]
        return true
    }

    mutating func revealEarlier(in ids: [String]) {
        guard !ids.isEmpty else { return }
        firstVisibleID = ids[max(0, startIndex(in: ids) - batchSize)]
    }
}
