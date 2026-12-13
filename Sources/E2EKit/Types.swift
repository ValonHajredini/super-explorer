import CoreGraphics
import Foundation

public enum E2EError: Error, CustomStringConvertible {
    case noSlot
    case appNotBuilt(String)
    case launchFailed(String)
    case timeout(String)
    case notFound(String)
    case appDied(String)

    public var description: String {
        switch self {
        case .noSlot: return "no e2e slot became free (two instances already run on this machine)"
        case .appNotBuilt(let path): return "the app is not built at \(path) — run `make app` (or `make e2e`)"
        case .launchFailed(let why): return "the app did not start: \(why)"
        case .timeout(let what): return "timed out waiting for \(what)"
        case .notFound(let what): return "not found: \(what)"
        case .appDied(let why): return "the app died during the test: \(why)"
        }
    }
}

public enum Modifier: String, Sendable {
    case cmd, shift, opt, ctrl
}

public enum Appearance: String, Sendable {
    case light, dark
}

/// One accessibility element. `frame` is in window coordinates: origin top-left of the window frame, y down, points.
public struct UIElement: Sendable, Equatable {
    public let role: String
    public let identifier: String
    public let label: String
    public let value: String
    public let frame: CGRect
    public let enabled: Bool
    public let selected: Bool
    public let depth: Int

    init(_ json: JSONValue) {
        role = json["role"].string ?? ""
        identifier = json["identifier"].string ?? ""
        label = json["label"].string ?? ""
        value = json["value"].string ?? ""
        let f = json["frame"]
        frame = CGRect(x: f["x"].double ?? 0, y: f["y"].double ?? 0, width: f["width"].double ?? 0, height: f["height"].double ?? 0)
        enabled = json["enabled"].bool ?? true
        selected = json["selected"].bool ?? false
        depth = json["depth"].int ?? 0
    }

    /// What the element says: its value if it has one (a text field), else its label.
    public var text: String { value.isEmpty ? label : value }
}

public struct PaneSnapshot: Sendable {
    public let json: JSONValue
    public var id: String { json["id"].string ?? "" }
    public var path: String { json["path"].string ?? "" }
    public var viewMode: String { json["viewMode"].string ?? "" }
    /// Full paths of the selected entries, in selection order.
    public var selection: [String] { json["selection"].strings }
    public var selectedNames: [String] { selection.map { ($0 as NSString).lastPathComponent } }
    /// The entry a ⇧-click range starts from (nil when nothing is selected).
    public var anchor: String? { json["anchor"].string }
    public var anchorName: String? { anchor.map { ($0 as NSString).lastPathComponent } }
    public var sortKey: String { json["sort"]["key"].string ?? "" }
    public var sortAscending: Bool { json["sort"]["ascending"].bool ?? true }
    /// The names the list shows, in order.
    public var visibleNames: [String] { json["visibleNames"].strings }
    /// How many rows the pane lists / entries are selected (also in a `light` state, which leaves the names out).
    public var visibleCount: Int { json["visibleCount"].int ?? 0 }
    public var selectionCount: Int { json["selectionCount"].int ?? 0 }
    public var showHidden: Bool { json["showHidden"].bool ?? false }
    public var canGoBack: Bool { json["canGoBack"].bool ?? false }
    public var canGoForward: Bool { json["canGoForward"].bool ?? false }
    public var canGoUp: Bool { json["canGoUp"].bool ?? false }
    public var loadState: String { json["loadState"].string ?? "" }
    /// The folders the pane has visited, oldest first, and where it is in them.
    public var history: [String] { json["history"].strings }
    public var historyIndex: Int { json["historyIndex"].int ?? 0 }
    public var folderName: String { (path as NSString).lastPathComponent }
}

/// One tab of a window = one native window tab (a window controller with its own model). `isActive` = the tab that shows.
public struct TabSnapshot: Sendable {
    public let json: JSONValue
    public var id: String { json["id"].string ?? "" }
    public var isActive: Bool { json["active"].bool ?? false }
    /// Position in the tab bar, left to right.
    public var index: Int { json["index"].int ?? 0 }
    /// The tab's title: the name of the folder its active pane shows.
    public var title: String { json["title"].string ?? "" }
    public var panes: [PaneSnapshot] { json["panes"].array.map(PaneSnapshot.init(json:)) }
    public var activePane: PaneSnapshot? { panes.first { $0.json["active"].bool == true } ?? panes.first }
}

/// One visible window = a native tab group (a window with no other tab is a group of one). `tabs` are its tabs in tab-bar order.
public struct WindowSnapshot: Sendable {
    public let json: JSONValue
    public var index: Int { json["index"].int ?? 0 }
    public var title: String { json["title"].string ?? "" }
    public var isFocused: Bool { json["isFocused"].bool ?? false }
    public var appearance: String { json["appearance"].string ?? "" }
    public var tabs: [TabSnapshot] { json["tabs"].array.map(TabSnapshot.init(json:)) }
    public var activeTab: TabSnapshot? { tabs.first(where: \.isActive) ?? tabs.first }
    public var width: Double { json["frame"]["width"].double ?? 0 }
    public var height: Double { json["frame"]["height"].double ?? 0 }
    public var x: Double { json["frame"]["x"].double ?? 0 }
    public var y: Double { json["frame"]["y"].double ?? 0 }
    public var sidebarCollapsed: Bool { json["sidebarCollapsed"].bool ?? false }
    /// Does AppKit save this window's state for the next launch? (Never: Super Explorer restores from its own session file.)
    public var isRestorable: Bool { json["isRestorable"].bool ?? false }
    public var tabbingIdentifier: String { json["tabbingIdentifier"].string ?? "" }
    public var frameAutosaveName: String { json["frameAutosaveName"].string ?? "" }
    public var toolbarCustomizable: Bool { json["toolbarCustomizable"].bool ?? false }
    /// Screen coordinates, origin bottom-left of the primary display (AppKit's).
    public var frame: CGRect {
        let f = json["frame"]
        return CGRect(x: f["x"].double ?? 0, y: f["y"].double ?? 0, width: f["width"].double ?? 0, height: f["height"].double ?? 0)
    }
    public var isFullScreen: Bool { json["isFullScreen"].bool ?? false }
    /// Entering or leaving full screen is still animating (another toggle would be ignored).
    public var isChangingFullScreen: Bool { json["fullScreenTransition"].bool ?? false }
    /// Does the window lie (at least partly) on a connected display?
    public var onScreen: Bool { json["onScreen"].bool ?? true }
    public var tabBarVisible: Bool { json["tabBarVisible"].bool ?? false }
    /// AppKit's own tab bar, which the app keeps hidden (TB1).
    public var systemTabBarVisible: Bool { json["systemTabBarVisible"].bool ?? false }
    /// The titles of the tabs, left to right.
    public var tabTitles: [String] { tabs.map(\.title) }
}

/// One menu of the menu bar, with its item titles and shortcuts (`"cmd+shift+h"`; "" = none).
public struct MenuOutline: Sendable {
    public struct Item: Sendable {
        public let title: String
        public let key: String
        public let isSeparator: Bool
    }
    public let title: String
    public let items: [Item]
    public func item(_ title: String) -> Item? { items.first { $0.title == title } }
}

/// The driver's `state` answer, typed where the shape is fixed and open (`feature(_:)`) where a feature decides.
public struct AppState: Sendable {
    public let json: JSONValue
    public var windows: [WindowSnapshot] { json["windows"].array.map(WindowSnapshot.init(json:)) }
    public var focusedWindow: WindowSnapshot? { windows.first(where: \.isFocused) ?? windows.first }
    /// The active pane of the focused window's active tab — what most tests mean by "the list".
    public var pane: PaneSnapshot { focusedWindow?.activeTab?.activePane ?? PaneSnapshot(json: .null) }
    public func feature(_ id: String) -> JSONValue { json["features"][id] }
    /// Paths `NSWorkspace.open` was asked for (nothing is launched under e2e).
    public var opened: [String] { json["app"]["opened"].strings }
    public var featureClasses: [String] { json["app"]["featureClasses"].strings }
    public var commandIDs: [String] { json["app"]["commands"].strings }
    public var watchedFolders: Int { json["app"]["watchedFolders"].int ?? 0 }
    public var pid: Int { json["app"]["pid"].int ?? 0 }
    /// Titles of the visible windows that are not browser windows (Settings).
    public var otherWindows: [String] { json["app"]["otherWindows"].strings }
    /// The menu bar, top-level menu by menu.
    public var mainMenu: [MenuOutline] {
        json["app"]["mainMenu"].array.map { top in
            MenuOutline(
                title: top["title"].string ?? "",
                items: top["items"].array.map {
                    MenuOutline.Item(title: $0["title"].string ?? "", key: $0["key"].string ?? "", isSeparator: $0["separator"].bool ?? false)
                })
        }
    }
    public func menu(_ title: String) -> MenuOutline? { mainMenu.first { $0.title == title } }
    public var windowsMenuIsSystemOne: Bool { json["app"]["windowsMenuIsSystemOne"].bool ?? false }
    public var helpMenuIsSystemOne: Bool { json["app"]["helpMenuIsSystemOne"].bool ?? false }
    public var servicesMenuIsSet: Bool { json["app"]["servicesMenuIsSet"].bool ?? false }
    /// The visible frames of the connected displays (menu bar and Dock excluded), primary first, AppKit coordinates.
    public var screens: [CGRect] {
        json["app"]["screens"].array.map { CGRect(x: $0["x"].double ?? 0, y: $0["y"].double ?? 0, width: $0["width"].double ?? 0, height: $0["height"].double ?? 0) }
    }
    /// How many native tabs exist in the whole app (every window's tabs together).
    public var tabCount: Int { json["app"]["tabCount"].int ?? 0 }
    /// The whole session file's location (`features.session.file`) — where a test reads or pre-writes `session.json`.
    public var sessionFile: String { json["features"]["session"]["file"].string ?? "" }
}

public struct MenuResult: Sendable {
    public let found: Bool
    public let enabled: Bool
    public let performed: Bool
    public let title: String
    public let checked: Bool
    /// The menu line is hidden (`NSMenuItem.isHidden`): a command with `menuHidden` that has nothing to offer right now.
    public let hidden: Bool
}

extension Collection where Element == UIElement {
    /// The element with this identifier.
    public func with(identifier: String) -> UIElement? { first { $0.identifier == identifier } }

    /// What the element with this identifier says (`status.item-count` → "12 items").
    public func text(identifier: String) -> String? { with(identifier: identifier)?.text }

    /// Everything nested inside the element with this identifier (its descendants, depth-first).
    public func subtree(of identifier: String) -> [UIElement] {
        let all = Array(self)
        guard let start = all.firstIndex(where: { $0.identifier == identifier }) else { return [] }
        let depth = all[start].depth
        var result: [UIElement] = []
        for e in all[(start + 1)...] {
            if e.depth <= depth { break }
            result.append(e)
        }
        return result
    }

    /// The texts of a list row's cells, left to right (Name, Date Modified, Kind, Size).
    public func cells(ofRow identifier: String) -> [String] {
        subtree(of: identifier).filter { $0.role == "AXStaticText" }.map(\.text)
    }

    /// Identifiers of every element that starts with `prefix`, in tree order (`"sidebar:"`, `"entry:"`).
    public func identifiers(withPrefix prefix: String) -> [String] {
        compactMap { $0.identifier.hasPrefix(prefix) ? $0.identifier : nil }
    }
}
