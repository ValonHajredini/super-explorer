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

    /// Go Back / Forward in the pane (the pane becomes the active one, like a click in it would make it).
    @MainActor
    @discardableResult
    static func go(_ direction: SwipeNavigation.Direction, in context: PaneContext) -> Bool {
        let model = context.model
        model.activatePane(context.paneID)
        let ctx = context.window.commandContext(paneID: context.paneID)
        return CommandDispatcher.shared.run(commandID: direction == .back ? "go.back" : "go.forward", in: ctx)
    }
}

/// The mouse's extra buttons: button 3 (thumb, "back") and 4 ("forward") act on the window they were pressed in.
enum MouseButtonNavigation {
    @MainActor private static var monitor: Any?

    @MainActor
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseUp]) { event in
            guard let direction = SwipeNavigation.direction(mouseButton: event.buttonNumber) else { return event }
            // the window the button was pressed in; a press in another kind of window (Settings, a sheet, a panel) is not ours
            let controller =
                event.window.map { $0.windowController as? BrowserWindowController } ?? AppServices.shared.windows.focused
            guard let context = controller?.context else { return event }
            CommandDispatcher.shared.run(commandID: direction == .back ? "go.back" : "go.forward", in: context.commandContext())
            return nil
        }
    }
}
