import AppKit
import SuperExplorerCore
import SwiftUI

/// View ▸ as Icons (⌘1) and the icon grid: `views` contribution `icon` (it replaces the view switch's placeholder), the
/// icon-size slider in the status bar, Bigger / Smaller Icons, and the test state.
final class IconViewFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.addView(
            ViewContribution(
                id: "icon", order: 10, label: String(localized: "Icons"), symbol: "square.grid.2x2",
                factory: { IconViewController(context: $0) }))

        app.commands.add(
            Command(
                id: "view.as-icons", order: 10, title: String(localized: "as Icons"), keys: KeyChord("cmd+1"), menu: .view(10, order: 1),
                symbol: "square.grid.2x2",
                checked: { $0.pane.viewMode == "icon" },
                run: { $0.model.setViewMode($0.paneID, "icon") }))
        app.commands.add(
            Command(
                id: "view.icons-bigger", order: 20, title: String(localized: "Make Icons Bigger"), menu: .view(20, order: 10),
                when: { $0.pane.viewMode == "icon" },
                run: { _ in IconViewPreferences.shared.stepIconSize(by: 16) }))
        app.commands.add(
            Command(
                id: "view.icons-smaller", order: 21, title: String(localized: "Make Icons Smaller"), menu: .view(20, order: 11),
                when: { $0.pane.viewMode == "icon" },
                run: { _ in IconViewPreferences.shared.stepIconSize(by: -16) }))

        app.statusItems.add(
            StatusItemContribution(id: "status.icon-size", order: 5, region: .right) { ctx in
                AnyView(IconSizeSlider(context: ctx))
            })

        app.testState.add(
            TestStateContribution(id: "icon-view") {
                IconViewProbe.current?.snapshot() ?? [:]
            })

        // a scripted scroll to measure how evenly the frames come (never offered to a user)
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "icon-view.bench-scroll", order: 900, title: "Benchmark Icon Scrolling",
                    when: { $0.pane.viewMode == "icon" },
                    run: { _ in
                        // points per second; `SE_ICON_BENCH_SPEED` overrides the default (a firm trackpad flick)
                        let speed = ProcessInfo.processInfo.environment["SE_ICON_BENCH_SPEED"].flatMap(Double.init) ?? 4000
                        IconViewProbe.current?.startScrollBench(speed: CGFloat(speed))
                    }))
            for (id, title, toEnd) in [("icon-view.scroll-to-end", "Scroll Icons to the End", true), ("icon-view.scroll-to-start", "Scroll Icons to the Start", false)] {
                app.commands.add(
                    Command(
                        id: id, order: 901, title: title, when: { $0.pane.viewMode == "icon" },
                        run: { _ in IconViewProbe.current?.scroll(toEnd: toEnd) }))
            }
        }
    }
}

extension IconViewPreferences {
    /// One step of Make Icons Bigger / Smaller.
    func stepIconSize(by delta: CGFloat) {
        setIconSize(iconSize + delta)
        saveNow()
    }
}
