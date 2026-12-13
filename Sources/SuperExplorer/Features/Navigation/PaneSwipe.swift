import AppKit
import SuperExplorerCore

/// Two-finger swipe between pages (and the three-finger swipe, when macOS is set to that): sideways on a pane goes Back /
/// Forward. AppKit does the tracking — `trackSwipeEvent` follows the gesture to the end, applies the user's trackpad settings
/// ("Swipe between pages" on or off, natural scrolling) and tells us whether the swipe was completed. A scroll view that can
/// still scroll sideways keeps its gesture; only what it cannot use reaches the pane.
enum PaneSwipe {
    @MainActor
    static var contribution: PaneGestureContribution {
        PaneGestureContribution(
            id: "navigation.swipe",
            wantsScrollEvents: { $0 == .horizontal },
            scrollWheel: { context, event in track(event, in: context) },
            // a swipe EVENT — the three-finger swipe, and what a mouse driver posts for its Back / Forward buttons. `MouseNavigation`
            // takes those before any view sees them (wherever the pointer is: sidebar, toolbar, path bar); this is the same answer
            // for one that reaches a pane through the responder chain after all
            swipe: { context, event in
                guard let direction = SwipeNavigation.direction(swipeDeltaX: Double(event.deltaX)) else { return false }
                return go(direction, in: context)
            })
    }

    /// A horizontal scroll gesture reached the pane: follow it as a swipe. Returns whether it was taken.
    @MainActor
    static func track(_ event: NSEvent, in context: PaneContext) -> Bool {
        // the user's "Swipe between pages" setting; only the start of a gesture decides, and it must be mostly sideways
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled, event.phase == .began,
            SwipeNavigation.isHorizontal(deltaX: Double(event.scrollingDeltaX), deltaY: Double(event.scrollingDeltaY))
        else { return false }
        let pane = context.pane
        guard pane.canGoBack || pane.canGoForward else { return false }
        let paneID = context.paneID
        event.trackSwipeEvent(
            options: [.lockDirection, .clampGestureAmount],
            dampenAmountThresholdMin: pane.canGoForward ? -1 : 0, max: pane.canGoBack ? 1 : 0
        ) { amount, _, isComplete, _ in
            guard isComplete, let direction = SwipeNavigation.direction(gestureAmount: Double(amount)) else { return }
            MainActor.assumeIsolated { _ = go(direction, in: PaneContext(window: context.window, paneID: paneID)) }
        }
        return true
    }

    /// Go Back / Forward in the pane. Another pane of a split tab becomes the active one, and takes the keyboard with it, like a
    /// click in it would (SP1: the two never part).
    @MainActor
    @discardableResult
    static func go(_ direction: SwipeNavigation.Direction, in context: PaneContext) -> Bool {
        // a sheet or a modal dialog owns the window: nothing behind it moves, not even which pane is the active one
        guard context.window.window?.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        if context.model.activeTab.activePaneID != context.paneID {
            SplitActions.finishEditing(in: context.window)  // a name being typed in the other pane is kept
            SplitActions.activate(context.paneID, in: context.window)
        }
        let ctx = context.window.commandContext(paneID: context.paneID)
        return CommandDispatcher.shared.run(commandID: direction == .back ? "go.back" : "go.forward", in: ctx)
    }
}
