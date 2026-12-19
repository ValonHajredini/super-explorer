import Foundation

/// How the "Open here" bar fits the width it has (LB1; a pane of a split tab can be 240 pt wide). It gives way the way a toolbar
/// does, one step at a time, and never clips or overlaps:
///
/// 1. everything: the buttons, "Add app" with its name, and where the set comes from ("Set on Projects · used by all subfolders");
/// 2. the origin text is cut in the middle, down to `originMinimum`, then leaves (it stays the bar's tooltip);
/// 3. the buttons that still carry a name lose it: icons only (each keeps its tooltip and its VoiceOver label);
/// 4. the buttons that still do not fit — "Add app" first, then the apps from the end — move into a » menu;
/// 5. with no room even for the title and », the title leaves.
///
/// **An app is its icon at every width** (X26: the owner's call — the app's own icon says which app it is, and a row of names
/// filled the bar after four apps); its name and ⌥N are its tooltip and its VoiceOver label. Only a button whose icon says
/// nothing by itself carries a name while there is room (`showsName`): a custom command (a generic terminal glyph) and "Add app".
/// The view measures an app's button as its icon in both `chipsFull` and `chipsIcon`.
///
/// Pure: the view measures its pieces and lays out what this says.
public enum LauncherBarFit {
    public enum Style: String, Sendable, Equatable {
        /// The buttons that carry a name show it with their shortcut hint (a command, "Add app"); an app is its icon either way.
        case full
        /// Every button is its icon.
        case icons
    }

    /// What the view measured, in points.
    public struct Pieces: Sendable, Equatable {
        /// "Open here".
        public var title: Double
        /// Each app button as `.full` shows it (an app: its icon, see `showsName`; a command: with its name), and as an icon alone — in order.
        public var chipsFull: [Double]
        public var chipsIcon: [Double]
        public var addFull: Double
        public var addIcon: Double
        /// The » button.
        public var overflow: Double
        /// The origin text at its full length (0 = there is none), and the least of it worth showing.
        public var origin: Double
        public var originMinimum: Double
        /// Between two buttons, and between the bar's groups (title | buttons | origin).
        public var spacing: Double
        public var gap: Double

        public init(
            title: Double, chipsFull: [Double], chipsIcon: [Double], addFull: Double, addIcon: Double, overflow: Double, origin: Double,
            originMinimum: Double = 96, spacing: Double = 6, gap: Double = 8
        ) {
            self.title = title
            self.chipsFull = chipsFull
            self.chipsIcon = chipsIcon
            self.addFull = addFull
            self.addIcon = addIcon
            self.overflow = overflow
            self.origin = origin
            self.originMinimum = originMinimum
            self.spacing = spacing
            self.gap = gap
        }
    }

    public struct Plan: Sendable, Equatable {
        public var style: Style
        public var showsTitle: Bool
        /// The first `visibleChips` app buttons are in the bar; the rest are lines of the » menu.
        public var visibleChips: Int
        /// "Add app" is a button of the bar (else the last line of the » menu).
        public var showsAdd: Bool
        public var showsOverflow: Bool
        /// The width the origin text gets; 0 = not shown.
        public var originWidth: Double

        public init(style: Style, showsTitle: Bool, visibleChips: Int, showsAdd: Bool, showsOverflow: Bool, originWidth: Double) {
            self.style = style
            self.showsTitle = showsTitle
            self.visibleChips = visibleChips
            self.showsAdd = showsAdd
            self.showsOverflow = showsOverflow
            self.originWidth = originWidth
        }
    }

    /// Whether `item`'s button shows its name while there is room: a command does (its icon is a generic terminal glyph),
    /// an app never does — its own icon names it, and its name and ⌥N are the button's tooltip and VoiceOver label (X26).
    public static func showsName(_ item: LauncherItem) -> Bool { item.isCommand }

    /// The buttons side by side: their widths plus the spacing between them.
    static func run(_ widths: [Double], spacing: Double) -> Double {
        widths.reduce(0, +) + spacing * Double(max(0, widths.count - 1))
    }

    public static func plan(available: Double, pieces p: Pieces) -> Plan {
        let count = min(p.chipsFull.count, p.chipsIcon.count)
        let lead = p.title + p.gap
        // 1–2: names, and as much of the origin as there is room for
        let full = lead + run(Array(p.chipsFull.prefix(count)) + [p.addFull], spacing: p.spacing)
        if full <= available {
            let rest = available - full - p.gap
            let origin = p.origin <= 0 ? 0 : (rest >= p.origin ? p.origin : (rest >= min(p.origin, p.originMinimum) ? rest : 0))
            return Plan(style: .full, showsTitle: true, visibleChips: count, showsAdd: true, showsOverflow: false, originWidth: origin)
        }
        // 3: icons only
        let icons = Array(p.chipsIcon.prefix(count))
        if lead + run(icons + [p.addIcon], spacing: p.spacing) <= available {
            return Plan(style: .icons, showsTitle: true, visibleChips: count, showsAdd: true, showsOverflow: false, originWidth: 0)
        }
        // 4–5: as many icons as fit beside the » button; the title goes when not even » fits beside it
        func fitting(lead: Double) -> Int? {
            guard lead + p.overflow <= available else { return nil }
            var shown = 0
            while shown < count, lead + run(Array(icons.prefix(shown + 1)) + [p.overflow], spacing: p.spacing) <= available { shown += 1 }
            return shown
        }
        if let shown = fitting(lead: lead) {
            return Plan(style: .icons, showsTitle: true, visibleChips: shown, showsAdd: false, showsOverflow: true, originWidth: 0)
        }
        return Plan(style: .icons, showsTitle: false, visibleChips: fitting(lead: 0) ?? 0, showsAdd: false, showsOverflow: true, originWidth: 0)
    }
}
