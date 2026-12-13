import AppKit

extension E2EDriver {
    /// `popUp`: `{identifier | label | x,y, pick?, window? | windowNumber?}` — the `NSPopUpButton` there (a SwiftUI menu picker is not
    /// one: it is drawn by the hosting view). Its menu is not popped up (tracking is modal): the lines are read from the button's menu
    /// and `pick` (a line's title) is performed as choosing it would. Answers `{titles, selected}` (`titles`: a separator is "-";
    /// `selected`: what the button showed before).
    func popUp(_ p: [String: Any]) async throws -> Any {
        let window = try window(p)
        let point = try await resolvePointWaiting(p, window: window)
        let (target, spot) = Self.route(point, from: window)
        var view = target.contentView?.superview?.hitTest(spot)
        while let candidate = view, !(candidate is NSPopUpButton) { view = candidate.superview }
        guard let button = view as? NSPopUpButton, let menu = button.menu else { throw DriverError("\(Self.describe(p)) is not a pop-up button") }
        guard button.isEnabled else { throw DriverError("\(Self.describe(p)) is dimmed") }
        menu.delegate?.menuNeedsUpdate?(menu)
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        let selected = button.titleOfSelectedItem ?? ""
        if let pick = p["pick"] as? String {
            guard let index = menu.items.firstIndex(where: { !$0.isSeparatorItem && $0.title == pick }) else {
                throw DriverError("no line '\(pick)' in \(Self.describe(p)) (has \(titles))")
            }
            menu.performActionForItem(at: index)
            await settle(120)
        }
        return ["titles": titles, "selected": selected]
    }
}
