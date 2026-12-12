import AppKit

extension E2EDriver {
    /// `press`: `{identifier | label | role, index?, window?}` — performs the element's own accessibility **press** action,
    /// what VoiceOver's "activate" does. For controls a mouse click cannot reach: a hover-only button (a sidebar section's
    /// Hide / Show), or one SwiftUI draws with no frame of its own. Answers `{pressed, role, label}`.
    func press(_ p: [String: Any]) async throws -> Any {
        let window = try window(p)
        guard let root = window.contentView?.superview else { throw DriverError("no window") }
        let id = p["identifier"] as? String
        let label = p["label"] as? String
        let role = p["role"] as? String
        guard id != nil || label != nil || role != nil else { throw DriverError("press needs identifier, label or role") }
        let index = (p["index"] as? Int) ?? 0
        let timeout = Double((p["timeout"] as? Int) ?? 3000) / 1000
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while true {
            var matches: [(node: Any, role: String, label: String)] = []
            Self.collectNodes(root, depth: 0, into: &matches) { reader in
                (id == nil || reader.identifier() == id) && (label == nil || reader.label() == label) && (role == nil || reader.role() == role)
            }
            if index < matches.count {
                let match = matches[index]
                guard Self.perform(press: match.node) else { throw DriverError("\(Self.describe(p)) does not answer press") }
                await settle(120)
                return ["pressed": true, "role": match.role, "label": match.label]
            }
            if ProcessInfo.processInfo.systemUptime > deadline {
                throw DriverError("no element matches \(Self.describe(p)) (index \(index), \(matches.count) found)")
            }
            await settle(40)
        }
    }

    private static func collectNodes(_ node: Any, depth: Int, into out: inout [(node: Any, role: String, label: String)], matching: (AXReader) -> Bool) {
        guard depth < 40 else { return }
        let reader = AXReader(node)
        if matching(reader) { out.append((node, reader.role(), reader.label())) }
        // a table's rows are reached through their row views, like `elements` does (the system's row proxies hide their cells)
        if let table = node as? NSTableView {
            let visible = table.rows(in: table.visibleRect)
            for row in visible.location..<(visible.location + visible.length) {
                guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { continue }
                for cell in rowView.subviews { collectNodes(cell, depth: depth + 1, into: &out, matching: matching) }
            }
            return
        }
        for child in reader.children() { collectNodes(child, depth: depth + 1, into: &out, matching: matching) }
    }

    /// Typed accessibility objects answer `accessibilityPerformPress`; AppKit's and SwiftUI's proxies only the legacy
    /// `accessibilityPerformAction:`.
    private static func perform(press node: Any) -> Bool {
        if let typed = node as? NSAccessibilityProtocol, typed.accessibilityPerformPress() { return true }
        guard let object = node as? NSObject else { return false }
        let selector = NSSelectorFromString("accessibilityPerformAction:")
        guard object.responds(to: selector) else { return false }
        _ = object.perform(selector, with: pressAction(of: object))
        return true
    }

    /// The name the element itself gives its press: "AXPress" — except PDFKit's link elements, which list (and only answer)
    /// "AXPressAction".
    private static func pressAction(of object: NSObject) -> String {
        let press = NSAccessibility.Action.press.rawValue
        let selector = NSSelectorFromString("accessibilityActionNames")
        guard object.responds(to: selector), let names = object.perform(selector)?.takeUnretainedValue() as? [String], !names.contains(press)
        else { return press }
        return names.first { $0.hasPrefix(press) } ?? press
    }
}
