import AppKit
import SuperExplorerCore

/// The helper's one piece of interface: a menu bar icon and its menu. Stock `NSStatusItem` with a template SF Symbol (the system tints it for
/// light, dark and the wallpaper), the system's menu, nothing drawn by hand except the dot that says a question waits.
@MainActor
final class HelperMenu: NSObject, NSMenuDelegate {
    weak var owner: HelperController?
    private var item: NSStatusItem?
    private let menu = NSMenu()
    private(set) var lastTitles: [String] = []

    static let symbol = "dot.radiowaves.left.and.right"

    func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.behavior = []
        item.button?.setAccessibilityIdentifier("helper.status-item")
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
        refresh()
    }

    func remove() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) { rebuild() }

    var openQuestions: [HelperIncoming] { owner?.receiver.open ?? [] }

    /// Re-draw the icon (a dot while a question waits) and the menu behind it.
    func refresh() {
        guard let button = item?.button else { return }
        let waiting = openQuestions.count
        let base = NSImage(systemSymbolName: Self.symbol, accessibilityDescription: nil)
        button.image = waiting > 0 ? Self.withDot(base) : base
        button.image?.isTemplate = true
        let label = waiting > 0 ? String(localized: "Super Drop, \(waiting) waiting for an answer") : String(localized: "Super Drop")
        button.setAccessibilityLabel(label)
        button.toolTip = label
        rebuild()
    }

    private func rebuild() {
        menu.removeAllItems()
        func add(_ title: String, id: String, action: Selector? = #selector(pressed(_:)), enabled: Bool = true, indent: Int = 0) {
            let line = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
            line.target = self
            line.identifier = NSUserInterfaceItemIdentifier(id)
            line.isEnabled = enabled
            line.indentationLevel = indent
            menu.addItem(line)
        }
        guard let owner else { return }
        let status: String =
            switch owner.role {
            case .idle: String(localized: "Super Explorer is open")
            case .quit: String(localized: "Turning off…")
            case .active:
                owner.network == .announcing ? String(localized: "Ready to receive files") : String(localized: "Getting ready…")
            }
        add(status, id: "helper.status", enabled: false)
        let questions = openQuestions
        if !questions.isEmpty { menu.addItem(.separator()) }
        for question in questions {
            let info = question.info
            add(String(localized: "“\(info.sender)” wants to send you a file"), id: "helper.question:\(info.transferID)", enabled: false)
            add(SuperDropNotificationText.detail(name: info.fileName, size: info.size), id: "helper.detail:\(info.transferID)", enabled: false, indent: 1)
            add(String(localized: "Accept"), id: "helper.accept:\(info.transferID)", indent: 1)
            add(String(localized: "Decline"), id: "helper.decline:\(info.transferID)", indent: 1)
        }
        menu.addItem(.separator())
        add(String(localized: "Open Super Explorer"), id: "helper.open-app")
        add(String(localized: "Super Drop Settings…"), id: "helper.open-settings")
        menu.addItem(.separator())
        add(String(localized: "Turn Off"), id: "helper.turn-off")
        lastTitles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
    }

    @objc private func pressed(_ sender: NSMenuItem) { perform(sender.identifier?.rawValue ?? "") }

    @discardableResult
    func perform(_ identifier: String) -> Bool {
        guard let owner else { return false }
        let parts = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "helper.accept": return parts.count == 2 && owner.receiver.answer(transferID: parts[1], peer: nil, .accept, via: .menu)
        case "helper.decline": return parts.count == 2 && owner.receiver.answer(transferID: parts[1], peer: nil, .decline, via: .menu)
        case "helper.open-app": owner.openSuperExplorer()
        case "helper.open-settings": owner.openSettings()
        case "helper.turn-off": owner.turnOff()
        default: return false
        }
        return true
    }

    /// The seam: what a click on that line does (only when the line is in the menu right now and enabled).
    func press(identifier: String) -> Bool {
        rebuild()
        guard let line = menu.items.first(where: { $0.identifier?.rawValue == identifier }), line.isEnabled else { return false }
        return perform(identifier)
    }

    func state() -> [String: Any] {
        rebuild()
        let button = item?.button
        return [
            "visible": item != nil, "label": button?.accessibilityLabel() ?? "", "toolTip": button?.toolTip ?? "",
            "symbol": Self.symbol, "template": button?.image?.isTemplate ?? false, "badge": openQuestions.count,
            "titles": lastTitles,
            "lines": menu.items.map { line -> [String: Any] in
                ["id": line.identifier?.rawValue ?? "", "title": line.title, "enabled": line.isEnabled, "separator": line.isSeparatorItem]
            },
        ]
    }

    /// The symbol with a dot at its top right corner (a template image: the system draws it in the menu bar's colour).
    private static func withDot(_ symbol: NSImage?) -> NSImage? {
        guard let symbol else { return nil }
        let size = NSSize(width: symbol.size.width + 4, height: symbol.size.height + 2)
        let image = NSImage(size: size, flipped: false) { rect in
            symbol.draw(in: NSRect(x: 0, y: 0, width: symbol.size.width, height: symbol.size.height))
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}
