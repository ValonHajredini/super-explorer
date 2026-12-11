import AppKit

extension E2EDriver {
    /// `setFrame`: `{x, y, width, height [, window, tab]}` — put the window at this frame (screen coordinates, origin bottom-left,
    /// like `state`'s `frame`), exactly as a user's drag or resize would: the delegate callbacks fire, so the session notices.
    /// Without animation. Answers the frame the window actually has afterwards (AppKit may clamp it to the minimum size).
    func setFrame(_ p: [String: Any]) throws -> Any {
        func number(_ key: String) throws -> Double {
            guard let value = (p[key] as? NSNumber)?.doubleValue else { throw DriverError("setFrame needs '\(key)'") }
            return value
        }
        let window = try window(p)
        window.setFrame(NSRect(x: try number("x"), y: try number("y"), width: try number("width"), height: try number("height")), display: true)
        let f = window.frame
        return ["x": f.minX, "y": f.minY, "width": f.width, "height": f.height]
    }

    /// `moveTab`: `{to [, tab, window]}` — the tab (default: the showing one) goes to this position of its window's tab bar, the
    /// way dragging it within the bar does (`NSWindowTabGroup` remove + insert). Answers the tab titles in their new order.
    func moveTab(_ p: [String: Any]) throws -> Any {
        guard let to = p["to"] as? Int else { throw DriverError("moveTab needs 'to'") }
        let window = try window(p)
        guard let group = window.tabGroup, group.windows.count > 1 else { throw DriverError("the window has no other tab") }
        guard to >= 0, to < group.windows.count else { throw DriverError("no position \(to) in a tab bar of \(group.windows.count)") }
        group.removeWindow(window)
        group.insertWindow(window, at: to)
        return group.windows.map(\.title)
    }
}
