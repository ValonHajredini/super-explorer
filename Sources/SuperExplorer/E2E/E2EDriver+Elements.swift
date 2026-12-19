import AppKit

/// One accessibility element as the driver reports it. Frames are in WINDOW coordinates: origin at the top-left of the
/// window frame (title bar included), y down, in points — the same space `click {x, y}` and screenshots use.
struct E2EElement {
    var role: String
    var identifier: String
    var label: String
    var value: String
    var frame: CGRect
    var enabled: Bool
    var selected: Bool
    var depth: Int
    /// Every accessibility attribute the node answers (only with `elements {verbose: true}`; for debugging a missing label).
    var attributes: [String: String]?

    var json: [String: Any] {
        var out: [String: Any] = [
            "role": role, "identifier": identifier, "label": label, "value": value,
            "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
            "enabled": enabled, "selected": selected, "depth": depth,
        ]
        if let attributes { out["attributes"] = attributes }
        return out
    }
}

/// A browser delegate that names its rows for the test driver: `entry:<path>` and the file name. An `NSBrowser` draws its rows
/// itself, so without this the driver would see columns and no rows.
protocol E2EBrowserRows: AnyObject {
    func e2eRowCount(inColumn column: Int) -> Int
    func e2eName(ofRow row: Int, inColumn column: Int) -> (identifier: String, label: String)?
}

extension E2EDriver {
    /// The windows drawn over `window` that belong to it: its attached sheet, then its visible child windows (a suggestions dropdown).
    static func overlayWindows(of window: NSWindow) -> [NSWindow] {
        var result: [NSWindow] = []
        if let sheet = window.attachedSheet { result.append(sheet) }
        result += window.childWindows?.filter { $0.isVisible && $0 !== window.attachedSheet } ?? []
        return result
    }

    /// `elements`: the window's accessibility tree, flattened depth-first (`depth` says where each one sits).
    func elementsJSON(window: NSWindow, verbose: Bool = false) throws -> [[String: Any]] {
        try collectElements(window: window, verbose: verbose).map(\.json)
    }

    func collectElements(window: NSWindow, verbose: Bool = false) throws -> [E2EElement] {
        guard let frameView = window.contentView?.superview else { throw DriverError("window has no content") }
        var walker = AccessibilityWalker(window: window)
        walker.verbose = verbose
        walker.walk(frameView, depth: 0)
        walker.appendBrowserRows(in: frameView)
        walker.nameToolbarButtons()
        var elements = walker.elements
        // a sheet, and a panel that floats over the window (the path bar's suggestions), is a window of its own: its elements follow,
        // with their frames moved into THIS window's coordinates (the same space `click {x, y}` uses; `route` sends the click on)
        for other in Self.overlayWindows(of: window) {
            guard let otherFrameView = other.contentView?.superview else { continue }
            var inner = AccessibilityWalker(window: other)
            inner.verbose = verbose
            inner.walk(otherFrameView, depth: 1)
            let dx = other.frame.minX - window.frame.minX
            let dy = window.frame.maxY - other.frame.maxY
            for var element in inner.elements {
                element.frame = element.frame.offsetBy(dx: dx, dy: dy)
                elements.append(element)
            }
        }
        // a node that has no place yet (SwiftUI lists a row's texts before it lays them out: `CGRect.null`, an infinite origin)
        // is left out, so a test that waits for it waits until it can be clicked
        return elements.filter { element in
            let f = element.frame
            return [f.origin.x, f.origin.y, f.size.width, f.size.height].allSatisfy(\.isFinite)
        }
    }
}

/// Walks `NSAccessibility` in-process. Most nodes are real `NSView`s (typed protocol); the ones AppKit and SwiftUI make
/// up (table rows, SwiftUI nodes) answer only the legacy attribute API, so both readers are here.
struct AccessibilityWalker {
    let window: NSWindow
    var elements: [E2EElement] = []
    var verbose = false
    private let limit = 4000

    init(window: NSWindow) {
        self.window = window
    }

    mutating func walk(_ node: Any, depth: Int) {
        guard depth < 40, elements.count < limit else { return }

        // a table: report the rows that exist (the visible ones) straight from their row views — the system's row proxies
        // carry neither identifiers nor frames
        if let table = node as? NSTableView {
            append(node, depth: depth)
            walkRows(of: table, depth: depth + 1)
            return
        }
        append(node, depth: depth)
        for child in children(of: node) { walk(child, depth: depth + 1) }
    }

    private mutating func walkRows(of table: NSTableView, depth: Int) {
        // the column headers (the system keeps them out of the table's children)
        if let header = table.headerView {
            // (a hidden column and the list's blank filler column are not headers anyone sees)
            for (index, column) in table.tableColumns.enumerated() where !column.isHidden && !column.title.isEmpty {
                let rect = header.convert(header.headerRect(ofColumn: index), to: nil)
                elements.append(
                    E2EElement(
                        role: "AXColumnHeader", identifier: "column:\(column.identifier.rawValue)", label: column.title, value: "",
                        frame: CGRect(x: rect.minX, y: window.frame.height - rect.maxY, width: rect.width, height: rect.height),
                        enabled: true, selected: false, depth: depth))
            }
        }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for row in visible.location..<(visible.location + visible.length) {
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { continue }
            elements.append(
                E2EElement(
                    role: "AXRow", identifier: rowView.accessibilityIdentifier(),
                    label: rowView.accessibilityLabel() ?? "", value: "",
                    frame: windowFrame(of: rowView), enabled: true, selected: rowView.isSelected, depth: depth))
            for cell in rowView.subviews { walk(cell, depth: depth + 1) }
        }
    }

    /// A column browser's rows are drawn by the browser itself (no row views, and the accessibility tree reaches it through a
    /// proxy), so every `NSBrowser` in the window whose delegate names its rows (`E2EBrowserRows`) reports them here.
    mutating func appendBrowserRows(in root: NSView) {
        if let browser = root as? NSBrowser, let naming = browser.delegate as? E2EBrowserRows {
            walkRows(of: browser, naming: naming, depth: 4)
        }
        for sub in root.subviews { appendBrowserRows(in: sub) }
    }

    /// The visible rows of every column of a browser, framed in window coordinates (clipped to what shows, so a click at
    /// the centre lands on the row).
    private mutating func walkRows(of browser: NSBrowser, naming: E2EBrowserRows, depth: Int) {
        guard browser.isLoaded, browser.lastColumn >= 0 else { return }
        for column in 0...browser.lastColumn {
            let inside = browser.frame(ofInsideOfColumn: column).intersection(browser.visibleRect)
            guard !inside.isNull, inside.width > 0, inside.height > 0 else { continue }
            let count = naming.e2eRowCount(inColumn: column)
            let selectedRows = browser.selectedRowIndexes(inColumn: column) ?? IndexSet()
            for row in 0..<min(count, 20_000) {
                let rowFrame = browser.frame(ofRow: row, inColumn: column).intersection(inside)
                guard !rowFrame.isNull, rowFrame.width > 0, rowFrame.height > 0,
                    let name = naming.e2eName(ofRow: row, inColumn: column)
                else { continue }
                let r = browser.convert(rowFrame, to: nil)
                elements.append(
                    E2EElement(
                        role: "AXRow", identifier: name.identifier, label: name.label, value: "",
                        frame: CGRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height),
                        enabled: true, selected: selectedRows.contains(row), depth: depth))
            }
        }
    }

    private func windowRelative(cocoaScreenRect r: CGRect) -> CGRect {
        CGRect(x: r.minX - window.frame.minX, y: window.frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    private func windowFrame(of view: NSView) -> CGRect {
        let r = view.convert(view.bounds, to: nil)
        return CGRect(x: r.minX, y: window.frame.height - r.maxY, width: r.width, height: r.height)
    }

    private mutating func append(_ node: Any, depth: Int) {
        let reader = AXReader(node)
        let frame: CGRect
        if let view = node as? NSView {
            frame = windowFrame(of: view)
        } else if node is NSAccessibilityProtocol || reader.isOpaque {
            // typed accessibility objects answer in Cocoa screen coordinates (origin bottom-left of the main display)
            frame = windowRelative(cocoaScreenRect: reader.frame())
        } else {
            // the legacy `AXFrame` attribute answers in accessibility coordinates (origin TOP-left of the main display)
            let r = reader.frame()
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let windowTop = primaryHeight - window.frame.maxY
            frame = CGRect(x: r.minX - window.frame.minX, y: r.minY - windowTop, width: r.width, height: r.height)
        }
        elements.append(
            E2EElement(
                role: reader.role(), identifier: reader.identifier(), label: reader.label(), value: reader.value(), frame: frame,
                enabled: reader.enabled(), selected: reader.selected(), depth: depth,
                attributes: verbose ? reader.allAttributes() : nil))
    }

    private func children(of node: Any) -> [Any] { AXReader(node).children() }

    /// The toolbar's buttons carry no identifier from AppKit; match them to the toolbar's items by label and name them
    /// `toolbar.<itemIdentifier>` (group sub-items included), so tests click `toolbar.go.back`, not a guess.
    mutating func nameToolbarButtons() {
        guard let toolbar = window.toolbar else { return }
        var byLabel: [String: (id: String, enabled: Bool)] = [:]
        func visit(_ item: NSToolbarItem) {
            if let group = item as? NSToolbarItemGroup {
                for sub in group.subitems { visit(sub) }
                return
            }
            if !item.label.isEmpty { byLabel[item.label] = (item.itemIdentifier.rawValue, item.isEnabled) }
        }
        for item in toolbar.items { visit(item) }
        for i in elements.indices where elements[i].role == "AXButton" && elements[i].identifier.isEmpty {
            if let found = byLabel[elements[i].label] {
                elements[i].identifier = "toolbar.\(found.id)"
                // the buttons of a segmented group stay "enabled" to accessibility; the item knows
                elements[i].enabled = found.enabled
            }
        }
    }
}

/// Reads accessibility attributes from either a typed `NSAccessibilityProtocol` object or a legacy proxy.
struct AXReader {
    let node: Any
    init(_ node: Any) { self.node = node }

    private var typed: NSAccessibilityProtocol? { node as? NSAccessibilityProtocol }
    private var legacy: NSObject? { typed == nil ? (node as? NSObject) : nil }

    /// SwiftUI's `AccessibilityNode` declares neither the protocol nor the legacy attributes, but implements the getters:
    /// ask the object for them by name (only if it responds, so this never raises).
    private func dynamic(_ getter: String) -> Any? {
        guard let object = node as? NSObject, object.responds(to: Selector(getter)) else { return nil }
        return object.value(forKey: getter)
    }

    var isOpaque: Bool { isOpaqueNode }

    private var isOpaqueNode: Bool {
        guard typed == nil, let object = node as? NSObject else { return false }
        // a SwiftUI Button's node lists one stray legacy attribute (`AXAttributedDescription`) yet answers role, frame and the rest only
        // through its getters: it is still an opaque node
        let names = Set(LegacyAX.attributeNames(of: object).map(\.rawValue))
        return names.isSubset(of: ["AXAttributedDescription"])
    }

    func role() -> String {
        if isOpaqueNode, let r = dynamic("accessibilityRole") as? String { return r }
        if let t = typed { return t.accessibilityRole()?.rawValue ?? "AXUnknown" }
        return (legacy.flatMap { LegacyAX.value(of: $0, .role) } as? String) ?? "AXUnknown"
    }

    func identifier() -> String {
        // a view answers directly; other objects by selector (the protocol's identifier requirement is optional and
        // imports awkwardly, and the legacy attribute API does not return identifiers set with setAccessibilityIdentifier)
        if let view = node as? NSView { return view.accessibilityIdentifier() }
        return (dynamic("accessibilityIdentifier") as? String)
            ?? ((node as? NSObject).flatMap { LegacyAX.value(of: $0, .identifier) } as? String) ?? ""
    }

    func label() -> String {
        if isOpaqueNode {
            return (dynamic("accessibilityLabel") as? String) ?? (dynamic("accessibilityTitle") as? String) ?? ""
        }
        if let t = typed {
            // X25: with a menu toolbar item in the window AppKit answers an empty label for the title-only pull-downs of the file area
            // (the icon view's sort menu), whose title is their name — a pull-down's own title wins, as it does for VoiceOver. (Never test
            // the label's text here: SwiftUI hands back an attributed string through the `String?` and a string method on it raises.)
            if let button = t as? NSPopUpButton, !button.title.isEmpty { return button.title }
            if let cell = t as? NSPopUpButtonCell, !cell.title.isEmpty { return cell.title }
            return t.accessibilityLabel() ?? t.accessibilityTitle() ?? ""
        }
        guard let l = legacy else { return "" }
        return (LegacyAX.value(of: l, .description) as? String) ?? (LegacyAX.value(of: l, .title) as? String) ?? ""
    }

    func value() -> String {
        let raw: Any? = isOpaqueNode ? dynamic("accessibilityValue") : (typed?.accessibilityValue() ?? legacy.flatMap { LegacyAX.value(of: $0, .value) })
        guard let raw else { return "" }
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return ""
    }

    func frame() -> CGRect {
        if isOpaqueNode, let v = dynamic("accessibilityFrame") as? NSValue { return v.rectValue }
        if let t = typed { return t.accessibilityFrame() }
        if let l = legacy, let v = LegacyAX.value(of: l, named: "AXFrame") as? NSValue { return v.rectValue }
        return .zero
    }

    func enabled() -> Bool {
        if isOpaqueNode { return (dynamic("accessibilityEnabled") as? Bool) ?? true }
        if let t = typed { return t.isAccessibilityEnabled() }
        return (legacy.flatMap { LegacyAX.value(of: $0, .enabled) } as? Bool) ?? true
    }

    func selected() -> Bool {
        if isOpaqueNode { return (dynamic("accessibilitySelected") as? Bool) ?? false }
        if let t = typed { return t.isAccessibilitySelected() }
        return (legacy.flatMap { LegacyAX.value(of: $0, .selected) } as? Bool) ?? false
    }

    /// Every attribute the node answers, as text (debugging aid).
    func allAttributes() -> [String: String] {
        guard let object = node as? NSObject else { return [:] }
        var out: [String: String] = [:]
        for name in LegacyAX.attributeNames(of: object) {
            if name == .children || name == .parent || name == .topLevelUIElement || name == .window { continue }
            out[name.rawValue] = String(describing: LegacyAX.value(of: object, name) ?? "nil")
        }
        return out
    }

    func children() -> [Any] {
        var result: [Any] = []
        if isOpaqueNode {
            if let kids = dynamic("accessibilityChildren") as? [Any] { return kids }
            return []
        }
        if let t = typed {
            result = t.accessibilityChildren() ?? []
        } else {
            result = (legacy.flatMap { LegacyAX.value(of: $0, .children) } as? [Any]) ?? []
        }
        // SwiftUI's wrapper nodes list their content only under this attribute
        if result.isEmpty, let object = node as? NSObject,
            let more = LegacyAX.value(of: object, named: "AXChildrenInNavigationOrder") as? [Any]
        {
            result = more
        }
        return result
    }
}
