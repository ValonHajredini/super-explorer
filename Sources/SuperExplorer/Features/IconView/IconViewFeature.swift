import AppKit
import SuperExplorerCore
import SwiftUI

/// View ▸ as Icons (⌘1) and the icon grid: `views` contribution `icon` (it replaces the view switch's placeholder), the
/// icon-size slider in the status bar, Bigger / Smaller Icons, and the test state.
final class IconViewFeature: Feature {
    static func sortCommandID(_ key: SortKey) -> String { "icon-view.sort.\(key.rawValue)" }
    static let sortAscendingID = "icon-view.sort.ascending"
    static let sortDescendingID = "icon-view.sort.descending"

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

        // the header's sort pull-down: the pane's own sort, so the list agrees (no menu line and no key — View ▸ Sort By is the list's)
        for key in GridSort.keys {
            app.commands.add(
                Command(
                    id: sortCommandID(key), order: 30, title: String(localized: "Sort Icons by \(GridSort.label(key))"),
                    when: { $0.pane.viewMode == "icon" },
                    checked: { $0.pane.sort.key == key },
                    run: { $0.model.setSort($0.paneID, SortSpec(key, ascending: $0.pane.sort.ascending)) }))
        }
        for (id, title, ascending) in [(sortAscendingID, String(localized: "Sort Icons Ascending"), true), (sortDescendingID, String(localized: "Sort Icons Descending"), false)] {
            app.commands.add(
                Command(
                    id: id, order: 31, title: title,
                    when: { $0.pane.viewMode == "icon" },
                    checked: { $0.pane.sort.ascending == ascending },
                    run: { $0.model.setSort($0.paneID, SortSpec($0.pane.sort.key, ascending: ascending)) }))
        }

        app.statusItems.add(
            StatusItemContribution(id: "status.icon-size", order: 5, region: .right) { ctx in
                AnyView(IconSizeSlider(context: ctx))
            })

        app.testState.add(
            TestStateContribution(id: "icon-view") {
                (IconViewProbe.current?.snapshot() ?? [:]).merging(["parkedNames": IconViewProbe.parkedNames]) { own, _ in own }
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
            // the tile with the name that is being typed goes out of sight, and in the same turn the user goes on
            for next in ["go.enclosing", "go.back", "view.as-list", "file.rename", "tag"] {
                app.commands.add(
                    Command(
                        id: "icon-view.e2e-scrolled-away-then.\(next)", order: 902, title: "Scroll the Name Away, Then \(next)",
                        when: { $0.pane.viewMode == "icon" },
                        run: { ctx in
                            let parked = IconViewProbe.current?.scrollAway {
                                if next == "tag" { return ctx.model.setTaggedFiles(ctx.paneID, "Red") }
                                CommandDispatcher.shared.run(commandID: next, in: ctx.window.commandContext(paneID: ctx.paneID))
                            }
                            if parked == true { IconViewProbe.parkedNames += 1 }
                        }))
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
