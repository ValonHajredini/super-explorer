import AppKit
import SuperExplorerCore

/// Progress and Cancel for every copy, move and duplicate (TR1; Hap's E2.10). The work is `TransferCenter` (it runs the copies, takes
/// turns between transfers that touch the same folders, and keeps the list); this file only plugs it into the app:
///
/// - the toolbar's ring button (`TransferToolbarButton`) and the popover it opens (`TransferPopover`), there while a transfer is shown;
/// - Window ▸ Show Transfers;
/// - test seams: `transfers.test.cancel-1…3` (registered only under `SE_E2E=1`) press the Cancel of the n-th transfer (the driver cannot click a popover), and the
///   `transfers` entry of the driver's state lists every transfer.
final class TransfersFeature: Feature {
    override class func register(in app: AppRegistry) {
        let id = "transfers.progress"
        app.toolbarItems.add(
            ToolbarItemContribution(
                id: id, order: 900, placement: .trailing, label: String(localized: "Transfers"),
                make: { _ in
                    let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(id))
                    let button = TransferToolbarButton()
                    button.toolbarItem = item
                    item.view = button
                    item.label = String(localized: "Transfers")
                    item.paletteLabel = String(localized: "Transfers")
                    item.toolTip = String(localized: "Transfers")
                    item.isHidden = TransferCenter.shared.visible.isEmpty && TransferCenter.shared.questions.isEmpty
                    return item
                }))

        app.commands.add(
            Command(
                id: "transfers.show", order: 300, title: String(localized: "Show Transfers"), menu: .window(50, order: 10),
                symbol: "progress.indicator", when: { _ in !TransferCenter.shared.visible.isEmpty || !TransferCenter.shared.questions.isEmpty },
                run: { ctx in
                    guard let button = TransferToolbarButton.button(for: ctx.window.window) else { return }
                    TransferPopover.shared.toggle(from: button)
                }))

        // test seams only under e2e (no palette line, no menu line for the user to find)
        for index in 0..<3 where AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(
                    id: "transfers.test.cancel-\(index + 1)", order: 910 + index, title: "Cancel transfer \(index + 1)",
                    when: { _ in index < TransferCenter.shared.transfers.count },
                    run: { _ in
                        let all = TransferCenter.shared.transfers
                        if index < all.count { all[index].cancel() }
                    }))
        }

        app.testState.add(
            TestStateContribution(id: "transfers") {
                let center = TransferCenter.shared
                return [
                    "transfers": center.transfers.map(\.testState),
                    "visible": center.visible.count, "questions": center.questions.map(\.questionID),
                    "ring": center.overallFraction.map { $0 as Any } ?? NSNull(),
                    "popoverShown": TransferPopover.existing?.isShown ?? false,
                    "buttons": TransferToolbarButton.testState,
                ] as [String: Any]
            })

        MainActor.assumeIsolated { TransferUIController.shared.start() }
    }
}
