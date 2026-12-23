import Testing

@testable import SuperExplorerCore

/// How the "Open here" bar gives way in a narrow pane (LB1 in a split tab): origin text, then the names, then a » menu.
@Suite("Launcher bar fit")
struct LauncherBarFitTests {
    /// Three apps: names 90 pt each, icons 28; "Add app" 80 / 28; » 28; title 60; origin 260.
    static func pieces(chips: Int = 3, origin: Double = 260) -> LauncherBarFit.Pieces {
        .init(
            title: 60, chipsFull: Array(repeating: 90, count: chips), chipsIcon: Array(repeating: 28, count: chips), addFull: 80, addIcon: 28,
            overflow: 28, origin: origin)
    }

    typealias Plan = LauncherBarFit.Plan

    @Test("a wide bar shows everything: names, Add app and the whole origin text")
    func wide() {
        // 60 + 8 + (3 × 90 + 80 + 3 × 6) = 436, + 8 + 260 = 704
        let plan = LauncherBarFit.plan(available: 704, pieces: Self.pieces())
        #expect(plan == Plan(style: .full, showsTitle: true, visibleChips: 3, showsAdd: true, showsOverflow: false, originWidth: 260))
        #expect(LauncherBarFit.plan(available: 2000, pieces: Self.pieces()).originWidth == 260, "never wider than the text")
    }

    @Test("the origin text is the first to give way: cut down to its minimum, then gone — the names stay")
    func originGoesFirst() {
        let cut = LauncherBarFit.plan(available: 600, pieces: Self.pieces())
        #expect(cut.style == .full && cut.originWidth == 600 - 436 - 8)
        let least = LauncherBarFit.plan(available: 436 + 8 + 96, pieces: Self.pieces())
        #expect(least.style == .full && least.originWidth == 96)
        let gone = LauncherBarFit.plan(available: 436 + 8 + 95, pieces: Self.pieces())
        #expect(gone == Plan(style: .full, showsTitle: true, visibleChips: 3, showsAdd: true, showsOverflow: false, originWidth: 0))
        #expect(LauncherBarFit.plan(available: 436, pieces: Self.pieces()).style == .full, "the names fit exactly")
    }

    @Test("a short origin text shows whole even when it is shorter than the minimum; no origin, no room kept for it")
    func shortOrigin() {
        #expect(LauncherBarFit.plan(available: 436 + 8 + 40, pieces: Self.pieces(origin: 40)).originWidth == 40)
        #expect(LauncherBarFit.plan(available: 436 + 8 + 39, pieces: Self.pieces(origin: 40)).originWidth == 0)
        #expect(LauncherBarFit.plan(available: 900, pieces: Self.pieces(origin: 0)).originWidth == 0)
    }

    @Test("when the names do not fit, the buttons become icons — all of them, Add app too")
    func iconsOnly() {
        // icons: 60 + 8 + (4 × 28 + 3 × 6) = 198
        let plan = LauncherBarFit.plan(available: 435, pieces: Self.pieces())
        #expect(plan == Plan(style: .icons, showsTitle: true, visibleChips: 3, showsAdd: true, showsOverflow: false, originWidth: 0))
        #expect(LauncherBarFit.plan(available: 198, pieces: Self.pieces()).showsOverflow == false)
    }

    @Test("icons that do not fit move into the » menu: Add app first, then the apps from the end")
    func overflow() {
        // one point short of all four icons (198): » takes a button's room, so two apps stay (60 + 8 + 2 × 34 + 28 = 164) and the
        // third goes into the menu with Add app
        #expect(
            LauncherBarFit.plan(available: 197, pieces: Self.pieces())
                == Plan(style: .icons, showsTitle: true, visibleChips: 2, showsAdd: false, showsOverflow: true, originWidth: 0))
        // a 240 pt pane (208 of bar) with six apps: 60 + 8 + k × 34 + 28 ≤ 208 → three in the bar, three in the menu
        let six = LauncherBarFit.plan(available: 208, pieces: Self.pieces(chips: 6))
        #expect(six == Plan(style: .icons, showsTitle: true, visibleChips: 3, showsAdd: false, showsOverflow: true, originWidth: 0))
        // room for the title and » only
        #expect(LauncherBarFit.plan(available: 96, pieces: Self.pieces()).visibleChips == 0)
        #expect(LauncherBarFit.plan(available: 96, pieces: Self.pieces()).showsTitle)
    }

    @Test("with no room for the title beside », the title leaves; » is always there")
    func titleGoesLast() {
        // 95 pt: the title and » need 96; without the title one icon fits beside » (28 + 6 + 28)
        let plan = LauncherBarFit.plan(available: 95, pieces: Self.pieces())
        #expect(plan == Plan(style: .icons, showsTitle: false, visibleChips: 1, showsAdd: false, showsOverflow: true, originWidth: 0))
        let nothing = LauncherBarFit.plan(available: 10, pieces: Self.pieces())
        #expect(nothing == Plan(style: .icons, showsTitle: false, visibleChips: 0, showsAdd: false, showsOverflow: true, originWidth: 0))
    }

    @Test("no apps at all: the bar is its title and Add app; the plan never shows more buttons than there are")
    func noApps() {
        let none = LauncherBarFit.Pieces(title: 60, chipsFull: [], chipsIcon: [], addFull: 80, addIcon: 28, overflow: 28, origin: 100)
        #expect(LauncherBarFit.plan(available: 400, pieces: none) == Plan(style: .full, showsTitle: true, visibleChips: 0, showsAdd: true, showsOverflow: false, originWidth: 100))
        #expect(LauncherBarFit.plan(available: 100, pieces: none) == Plan(style: .icons, showsTitle: true, visibleChips: 0, showsAdd: true, showsOverflow: false, originWidth: 0))
        for width in stride(from: 0.0, through: 800, by: 7) {
            let plan = LauncherBarFit.plan(available: width, pieces: Self.pieces(chips: 5))
            #expect((0...5).contains(plan.visibleChips))
            #expect(plan.showsOverflow == !(plan.visibleChips == 5 && plan.showsAdd), "nothing is lost: what is not in the bar is in the menu (\(width))")
        }
    }

    @Test("an app is its icon, a command carries its name while there is room (X26)")
    func appsAreIcons() {
        #expect(LauncherBarFit.showsName(.app(path: "/Applications/Claude.app", bundleID: "com.anthropic.claudefordesktop")) == false)
        #expect(LauncherBarFit.showsName(.command(label: "Dev server", "npm run dev")))
        #expect(LauncherBarFit.showsName(.command("make test")))
    }

    @Test("five apps as icons beside a named command and Add app: the bar the owner showed now has room for the origin text (X26)")
    func iconsLeaveRoom() {
        // the view measures an app as its icon in both lists: five apps of 34 pt, a command "npm run dev" 100 / 28, Add app 80 / 28
        let p = LauncherBarFit.Pieces(
            title: 60, chipsFull: [34, 34, 34, 34, 34, 100], chipsIcon: [34, 34, 34, 34, 34, 28], addFull: 80, addIcon: 28, overflow: 28,
            origin: 260)
        // 60 + 8 + (5 × 34 + 100 + 80 + 6 × 6) = 454, + 8 + 260 = 722: everything, the origin whole
        #expect(LauncherBarFit.plan(available: 722, pieces: p) == Plan(style: .full, showsTitle: true, visibleChips: 6, showsAdd: true, showsOverflow: false, originWidth: 260))
        // with the old named buttons (90 pt each) the same six did not even keep their names at that width
        let named = LauncherBarFit.Pieces(
            title: 60, chipsFull: Array(repeating: 90, count: 6), chipsIcon: Array(repeating: 28, count: 6), addFull: 80, addIcon: 28, overflow: 28,
            origin: 260)
        #expect(LauncherBarFit.plan(available: 722, pieces: named).style == .icons)
        // narrower: the origin goes first, then the command and Add app lose their names; the apps were icons all along
        #expect(LauncherBarFit.plan(available: 454, pieces: p) == Plan(style: .full, showsTitle: true, visibleChips: 6, showsAdd: true, showsOverflow: false, originWidth: 0))
        #expect(LauncherBarFit.plan(available: 453, pieces: p).style == .icons)
    }

    @Test("whatever the plan shows fits the width it was given (down to the bare » button)")
    func alwaysFits() {
        let p = Self.pieces(chips: 7)
        for width in stride(from: 28.0, through: 1200, by: 3) {
            let plan = LauncherBarFit.plan(available: width, pieces: p)
            let chips = Array((plan.style == .full ? p.chipsFull : p.chipsIcon).prefix(plan.visibleChips))
            var buttons = chips
            if plan.showsAdd { buttons.append(plan.style == .full ? p.addFull : p.addIcon) }
            if plan.showsOverflow { buttons.append(p.overflow) }
            var used = LauncherBarFit.run(buttons, spacing: p.spacing)
            if plan.showsTitle { used += p.title + p.gap }
            if plan.originWidth > 0 { used += p.gap + plan.originWidth }
            #expect(used <= width, "\(plan) needs \(used) of \(width)")
        }
    }
}
