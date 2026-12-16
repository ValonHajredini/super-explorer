import AppKit

/// A keyboard shortcut as menus and the test driver spell it: `"cmd+["`, `"cmd+up"`, `"cmd+shift+."`, `"return"`.
struct KeyChord: Equatable {
    /// What `NSMenuItem.keyEquivalent` / `NSEvent.charactersIgnoringModifiers` carry (`"["`, `"\u{F700}"` for ↑…).
    var key: String
    var modifiers: NSEvent.ModifierFlags

    init(key: String, modifiers: NSEvent.ModifierFlags = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// `"cmd+shift+n"` → command + shift + N. Modifier names: cmd/command, shift, opt/alt/option, ctrl/control.
    /// Key names: letters, digits, punctuation as is, `up down left right return enter escape tab space delete backspace`.
    init?(_ spec: String) {
        let lower = spec.lowercased()
        let tokens = lower.split(separator: "+", omittingEmptySubsequences: true).map(String.init)
        // "cmd++" is command and the plus key: the spec ends with "+"
        let keyName: String
        let modNames: [String]
        if lower.hasSuffix("+") {
            keyName = "+"
            modNames = tokens
        } else {
            guard let last = tokens.last else { return nil }
            keyName = last
            modNames = Array(tokens.dropLast())
        }
        var mods: NSEvent.ModifierFlags = []
        for name in modNames {
            switch name {
            case "cmd", "command", "mod": mods.insert(.command)
            case "shift": mods.insert(.shift)
            case "opt", "alt", "option": mods.insert(.option)
            case "ctrl", "control": mods.insert(.control)
            default: return nil
            }
        }
        guard let chars = KeyChord.character(forName: keyName) else { return nil }
        self.key = chars
        self.modifiers = mods
    }

    static func character(forName name: String) -> String? {
        switch name {
        case "up": return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case "down": return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case "left": return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case "right": return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        case "return", "enter": return "\r"
        case "escape", "esc": return "\u{1B}"
        case "tab": return "\t"
        case "space": return " "
        case "delete", "backspace": return "\u{8}"
        case "forwarddelete": return String(UnicodeScalar(NSDeleteFunctionKey)!)
        case "home": return String(UnicodeScalar(NSHomeFunctionKey)!)
        case "end": return String(UnicodeScalar(NSEndFunctionKey)!)
        case "pageup": return String(UnicodeScalar(NSPageUpFunctionKey)!)
        case "pagedown": return String(UnicodeScalar(NSPageDownFunctionKey)!)
        default: return name.count == 1 ? name : nil
        }
    }

    static let relevantModifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
}

/// Where a command appears in the menu bar (the bar is built from the commands — see `MenuBuilder`).
struct MenuPlacement {
    enum Menu: String, CaseIterable {
        case file = "File", edit = "Edit", view = "View", go = "Go", window = "Window", help = "Help"

        /// The menu's title as the user reads it.
        var title: String {
            switch self {
            case .file: String(localized: "File")
            case .edit: String(localized: "Edit")
            case .view: String(localized: "View")
            case .go: String(localized: "Go")
            case .window: String(localized: "Window")
            case .help: String(localized: "Help")
            }
        }
    }
    var menu: Menu
    /// Items of one group sit together; groups are separated by a divider. Lower first.
    var group: Int
    /// Within the group, lower first.
    var order: Int = 100
    /// An ⌥ alternate: shown instead of the item before it while Option is held (Edit ▸ Copy → Copy as Pathname). The Edit menu
    /// puts it right behind the standard Copy line; its key equivalent must differ from that line's by a modifier.
    var isAlternate = false
    /// The line sits in a submenu of this name (View ▸ Split ▸ …) instead of in the menu itself; the submenu takes the place of its first
    /// command, and the `group`s of its commands separate the lines inside it.
    var submenu: String?

    static func file(_ group: Int = 50, order: Int = 100) -> MenuPlacement { .init(menu: .file, group: group, order: order) }
    static func edit(_ group: Int = 50, order: Int = 100) -> MenuPlacement { .init(menu: .edit, group: group, order: order) }
    static func view(_ group: Int = 50, order: Int = 100, submenu: String? = nil) -> MenuPlacement {
        .init(menu: .view, group: group, order: order, submenu: submenu)
    }
    static func go(_ group: Int = 50, order: Int = 100) -> MenuPlacement { .init(menu: .go, group: group, order: order) }
    static func window(_ group: Int = 50, order: Int = 100) -> MenuPlacement { .init(menu: .window, group: group, order: order) }
    static func help(_ group: Int = 50, order: Int = 100) -> MenuPlacement { .init(menu: .help, group: group, order: order) }
}

/// A user-visible action: it has an id, can have a shortcut and a menu line, runs against a `CommandContext`, and
/// dims itself through `when`. The menu bar, toolbar buttons, the test driver (`command {id}`) and later the palette
/// all run commands — features add behaviour by registering one, not by editing a menu.
struct Command: Contribution {
    let id: String
    var order: Int = 100
    /// The menu line / palette text. For a checkable command this is the same text on and off.
    var title: String
    /// The shortcut. With a `menu` placement it becomes the menu item's key equivalent; without one the key router runs it.
    var keys: KeyChord?
    /// More shortcuts that run the same command and show nowhere (⌘↓ and Return also "Open"). Run by the key router.
    var extraKeys: [KeyChord] = []
    var menu: MenuPlacement?
    /// SF Symbol name for toolbar buttons.
    var symbol: String?
    /// Enabled? (default: always). Read inside an `@Observable` access, so a toolbar button / menu item re-validates itself.
    var when: (@MainActor (CommandContext) -> Bool)?
    /// A checkmark in the menu while this returns true (the command's `run` still does the toggling).
    var checked: (@MainActor (CommandContext) -> Bool)?
    /// The menu line's text for the window the menu acts on, when it changes with it (⌘W reads "Close Tab" while the window
    /// has several tabs and "Close Window" otherwise). `title` stays the palette / default text.
    var menuTitle: (@MainActor (CommandContext) -> String)?
    /// Hide the menu line while this returns true (⇧⌘W "Close Window" is a line of its own only while the window has tabs;
    /// ⌘W already reads "Close Window" otherwise). A hidden line has no key equivalent: give the command `extraKeys`
    /// as well and the key router still runs it.
    var menuHidden: (@MainActor (CommandContext) -> Bool)?
    /// Set it and the command is enabled — and runs this — even when no window is open (File ▸ New Window after the last
    /// window was closed). Without it a command needs a window and is dimmed when there is none.
    var runWithoutWindow: (@MainActor () -> Void)?
    var run: @MainActor (CommandContext) -> Void
}
