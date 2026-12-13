import AppKit
import SwiftUI

/// The stock `NSPopUpButton`, as Finder's settings have it (a SwiftUI menu picker draws its own). A line that only asks for something
/// ("Other…") has a value nobody selects: the button shows the selection again as soon as a line was chosen.
struct SettingsPopUp: NSViewRepresentable {
    struct Line: Equatable {
        var title: String
        /// What `pick` is told; `nil` = a separator.
        var value: String?
        /// The file whose icon stands before the title.
        var iconPath: String?

        static let separator = Line(title: "", value: nil)
    }

    var lines: [Line]
    var selection: String
    var identifier: String
    var label: String
    var pick: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.chosen(_:))
        button.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityIdentifier(identifier)
        button.setAccessibilityLabel(label)
        button.cell?.setAccessibilityLabel(label)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = selection
        coordinator.pick = pick
        if coordinator.lines != lines {
            coordinator.lines = lines
            button.removeAllItems()
            // items are added to the menu itself: `addItem(withTitle:)` drops an earlier line with the same title (a folder named "Other…")
            for line in lines {
                guard let value = line.value else {
                    button.menu?.addItem(.separator())
                    continue
                }
                let item = NSMenuItem(title: line.title, action: nil, keyEquivalent: "")
                item.representedObject = value
                item.image = line.iconPath.map { AppServices.shared.icons.pathIcon($0, size: 16) }
                button.menu?.addItem(item)
            }
        }
        coordinator.select(in: button)
    }

    final class Coordinator: NSObject {
        var lines: [Line] = []
        var selection = ""
        var pick: (String) -> Void = { _ in }

        func select(in button: NSPopUpButton) {
            let index = button.indexOfItem(withRepresentedObject: selection)
            if index >= 0 { button.selectItem(at: index) }
        }

        @objc func chosen(_ button: NSPopUpButton) {
            let value = button.selectedItem?.representedObject as? String
            select(in: button)  // the choice moves when the settings do, not before
            if let value { pick(value) }
        }
    }
}
