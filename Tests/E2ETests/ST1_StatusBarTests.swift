import AppKit
import E2EKit
import Foundation
import Testing

/// ST1 — A status bar that tells you everything. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it with
/// real mouse and key events; the bar is read through the accessibility tree (what a screen reader sees) and the `status-bar` test state.
/// SwiftUI buttons (the crumbs) have no frame the driver can read, so the app reports where they are (e2e only) and the test clicks the point.
@Suite("ST1 · A status bar that tells you everything", .serialized)
struct ST1_StatusBarTests {
    // MARK: fixtures and helpers

    /// 7 items: three folders and four files, one of them 3.2 GB (sparse: it takes no disk).
    static let tree: [String: Fixture.Node] = [
        "Alpha/inner.txt": "inside", "Beta": .folder, "Gamma": .folder, "movie.mov": "x", "report.pdf": .sized(184_000), "notes.md": .sized(2_000),
        "data.csv": "a,b",
    ]

    static func makeFixture() throws -> Fixture {
        let fx = try Fixture.make(tree)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fx.path("movie.mov")))
        try handle.truncate(atOffset: 3_200_000_000)
        try handle.close()
        return fx
    }

    static func row(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    static func matches(_ text: String?, _ pattern: String) -> Bool { text?.range(of: pattern, options: .regularExpression) != nil }

    /// The size in brackets, as the region draws it ("(3.2 GB)" — "(3,2 GB)" on a Mac set to a comma region).
    static func size(_ number: String, _ unit: String) -> String { "^\\(\(number.replacingOccurrences(of: ".", with: "[.,]")) \(unit)\\)$" }

    /// What the selection's size region DRAWS (the test state reports the text the view was given).
    static func drawnSize(_ app: SuperExplorerApp) async throws -> String? { try await status(app)["selection"]["text"].string }

    /// Wait until the bar draws "(<number> <unit>)", then check a screen reader hears the same thing without the brackets.
    static func expectSize(_ app: SuperExplorerApp, _ number: String, _ unit: String, timeout: TimeInterval = 8) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: String?
        while true {
            last = try await drawnSize(app)
            if matches(last, size(number, unit)) { break }
            if Date() > deadline { throw E2EError.timeout("the selection to be drawn as (\(number) \(unit)); it says \(last ?? "nothing")") }
            try await Task.sleep(for: .milliseconds(50))
        }
        let spoken = try await app.element(identifier: "status.selection-size")?.text
        // the same size, and — when folders that are not measured yet are left out — the reason, which the drawn text has no room for
        let inner = last.map { String($0.dropFirst().dropLast()) } ?? ""
        #expect(spoken == inner || spoken?.hasPrefix(inner + ", ") == true, "VoiceOver says '\(spoken ?? "nothing")' for the drawn '\(last ?? "")'")
    }

    /// Wait until the bar draws exactly `text` as the selection's size ("(—)").
    static func expectSizeText(_ app: SuperExplorerApp, _ text: String, spoken: String, timeout: TimeInterval = 8) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while try await drawnSize(app) != text {
            if Date() > deadline { throw E2EError.timeout("the selection to be drawn as \(text); it says \(try await drawnSize(app) ?? "nothing")") }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try await app.element(identifier: "status.selection-size")?.text == spoken)
    }

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ names: [String]) async throws {
        for (i, name) in names.enumerated() { try await app.click(identifier: row(fx, name), modifiers: i == 0 ? [] : [.cmd]) }
        let expected = Set(names)
        try await app.waitUntil("\(names) selected") { Set($0.pane.selectedNames) == expected }
    }

    static func status(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("status-bar") }

    /// Wait until the bar says `text` for `identifier`.
    static func expectText(_ app: SuperExplorerApp, _ identifier: String, _ text: String) async throws {
        try await app.waitForText(identifier: identifier, equals: text)
    }

    /// Whether any of these identifiers is on the bar right now.
    static func hasAny(_ app: SuperExplorerApp, _ identifiers: String...) async throws -> Bool {
        let els = try await app.elements()
        return identifiers.contains { els.with(identifier: $0) != nil }
    }

    static func expectGone(_ app: SuperExplorerApp, _ identifier: String) async throws {
        let deadline = Date().addingTimeInterval(5)
        while try await app.element(identifier: identifier) != nil {
            if Date() > deadline { throw E2EError.timeout("\(identifier) to go away") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Make the window `width` points wide and wait until the bar has been laid out for it.
    static func resize(_ app: SuperExplorerApp, to width: Int) async throws {
        // the bar sits under the list, with the preview pane full height beside it: these width tests are about the bar and the
        // window's whole width, so the pane (P1) is put away first (⇧⌘P)
        if try await app.state().feature("preview")["shown"].bool == true {
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the preview pane is away") { $0.feature("preview")["shown"].bool != true }
        }
        let window = try #require(try await app.state().focusedWindow)
        let frame = try await app.setFrame(CGRect(x: window.x, y: window.y, width: Double(width), height: window.height))
        #expect(abs(frame.width - Double(width)) < 1, "the window cannot be \(width) wide: \(frame)")
        try await app.waitUntil("the window is \(width) wide") { abs(($0.focusedWindow?.width ?? 0) - Double(width)) < 1 }
        // the bar's own width follows the window's; wait until it stops moving
        var last = -1.0
        var steady = 0
        let deadline = Date().addingTimeInterval(5)
        while steady < 3 {
            let now = try await status(app)["barWidth"].double ?? 0
            steady = now == last && now > 0 ? steady + 1 : 0
            last = now
            if Date() > deadline { throw E2EError.timeout("the bar to settle at window width \(width)") }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    struct Wording: Equatable, CustomStringConvertible {
        var left: String
        var right: String
        var description: String { "\(left)/\(right)" }
        static let full = Wording(left: "full", right: "full")
        var rank: Int { (left == "full" ? 0 : 3) + ["full": 0, "short": 1, "hidden": 2][right, default: 9] }
    }

    static func wording(_ app: SuperExplorerApp) async throws -> Wording {
        let w = try await status(app)["wording"]
        return Wording(left: w["left"].string ?? "?", right: w["right"].string ?? "?")
    }

    /// Frames of what the bar paints, by what it is (window coordinates).
    static func leaves(_ els: [UIElement]) -> [(name: String, frame: CGRect)] {
        ["status.item-count", "status.selection", "status.selection-size", "status.crumbs.collapsed", "status.crumbs.name", "status.volume"]
            .compactMap { id in els.with(identifier: id).map { (id, $0.frame) } }
    }

    static func intersections(_ boxes: [(name: String, frame: CGRect)]) -> [String] {
        var bad: [String] = []
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let overlap = boxes[i].frame.intersection(boxes[j].frame)
                if overlap.width > 1 && overlap.height > 1 { bad.append("\(boxes[i].name) over \(boxes[j].name): \(overlap)") }
            }
        }
        return bad
    }

    /// Where the crumb button for folder `path` is, in window coordinates (the app reports it relative to the crumbs row).
    static func crumbCentre(_ app: SuperExplorerApp, folder path: String) async throws -> (x: Double, y: Double) {
        let els = try await app.elements()
        let group = try #require(els.with(identifier: "status.crumbs"), "no crumbs on the bar")
        let f = try await status(app)["crumbFrames"][path].array.map { $0.double ?? 0 }
        try #require(f.count == 4, "no frame for the crumb \(path)")
        return (group.frame.minX + f[0] + f[2] / 2, group.frame.minY + f[1] + f[3] / 2)
    }

    /// `docs/screenshots/<name>.png`, as the compositor draws the window (Liquid Glass, the sidebar's material, the toolbar's
    /// symbols). The in-process fallback is flat — an empty white sidebar, blank toolbar glyphs — and must never be what the
    /// story is judged by: a capture that fell back is taken again, and a third fallback fails the test.
    static func shot(_ app: SuperExplorerApp, _ name: String) async throws {
        for attempt in 1...3 {
            try await app.screenshot(name)
            if await app.lastScreenshotMethod == .compositor || Display.flatScreenshotsAllowed { return }
            if attempt < 3 { try await Task.sleep(for: .milliseconds(500)) }
        }
        Issue.record("\(name): the compositor could not capture the window (\(await app.lastScreenshotNote ?? "no reason given")); the file is the flat fallback")
    }

    /// Every state answer while a selection changes: the size the bar draws belongs to the selection it draws — never the old
    /// total next to the new count (a big folder sums in the background, 40 ms after the last change).
    static func expectSizeBelongsToSelection(_ app: SuperExplorerApp, _ moment: String) async throws {
        let selection = try await status(app)["selection"]
        if let text = selection["text"].string, !text.isEmpty {
            #expect(selection["current"].bool == true, "\(moment): the bar draws \(text) for another selection than the one it counts")
        }
    }

    // MARK: the bar reads like the artboards

    @Test("7 items · 1 selected (3.2 GB) · the selection's path · Macintosh HD · 412 GB of 994 GB free")
    func theBarReadsLikeTheArtboards() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // nothing selected: the count and the disk, no selection, no path
            try await Self.expectText(app, "status.item-count", "7 items")
            let els = try await app.elements()
            #expect(els.with(identifier: "status.selection") == nil && els.with(identifier: "status.crumbs") == nil)
            let volume = try #require(els.with(identifier: "status.volume"))
            #expect(
                Self.matches(volume.text, "^Macintosh HD · [\\d.,]+ (MB|GB|TB) of [\\d.,]+ (GB|TB) free$"),
                "the volume reads 'Macintosh HD · 412 GB of 994 GB free': \(volume.text)")
            let status = try await Self.status(app)
            #expect(status["volume"]["full"].string == volume.text, "the bar says what the volume's numbers say")
            #expect((status["volume"]["available"].double ?? 0) > 0 && (status["volume"]["total"].double ?? 0) > (status["volume"]["available"].double ?? 0))

            // one file: "1 selected (3.2 GB)" and where it lives
            try await Self.select(app, fx, ["movie.mov"])
            try await Self.expectText(app, "status.selection", "1 selected")
            try await Self.expectSize(app, "3.2", "GB")
            try await Self.expectText(app, "status.crumbs.name", "movie.mov")
            #expect(try await app.element(identifier: "status.crumb:\(fx.path)") != nil, "the folder the file is in is a button")
            #expect(try await Self.hasAny(app, "status.crumb:/private/tmp", "status.crumbs.collapsed"), "the rest of the path is a crumb or behind the '…'")

            // two: both counted, the path is for one item only
            try await Self.select(app, fx, ["movie.mov", "report.pdf"])
            try await Self.expectText(app, "status.selection", "2 selected")
            try await Self.expectSize(app, "3.2", "GB")
            try await Self.expectGone(app, "status.crumbs")

            // files add up at once
            try await Self.select(app, fx, ["report.pdf", "notes.md", "data.csv"])
            try await Self.expectSize(app, "186", "KB")

            // folders that FS1 has not measured yet have no size to add: a selection of folders says so, a mixed one counts its files.
            // (FS1 measures a selected folder a moment after it is selected: its walks are held while this looks at the dash.)
            #expect(try await app.command("folder-size.test.hold-walks"))
            try await Self.select(app, fx, ["Alpha", "Beta"])
            try await Self.expectSizeText(app, "(—)", spoken: "Folder sizes are not counted")
            try await Self.select(app, fx, ["Alpha", "report.pdf"])
            try await Self.expectSize(app, "184", "KB")
            // and once they are measured they count: Alpha holds 6 bytes, Beta nothing
            try await Self.select(app, fx, ["Alpha", "Beta"])
            #expect(try await app.command("folder-size.test.release-walks"))
            try await Self.expectSize(app, "6", "bytes")
            try await Self.select(app, fx, ["Alpha", "report.pdf"])
            try await Self.expectSize(app, "184", "KB")

            // everything
            try await app.key("cmd+a")
            try await Self.expectText(app, "status.selection", "7 selected")
            try await Self.expectSize(app, "3.2", "GB")

            // the pictures the story is judged by: a wide window with nothing selected ("7 items" · the disk), then one file
            // selected in a window with room for the whole path
            try await Self.resize(app, to: 1400)
            let list = try #require(try await app.element(identifier: "list"))
            try await app.click(x: list.frame.midX, y: list.frame.maxY - 40)
            try await app.waitUntil("nothing selected") { $0.pane.selection.isEmpty }
            try await Self.expectGone(app, "status.crumbs")
            try await Self.shot(app, "ST1-status-bar-wide")
            try await Self.resize(app, to: 1200)
            try await Self.select(app, fx, ["movie.mov"])
            try await Self.expectSize(app, "3.2", "GB")
            try await Self.expectText(app, "status.crumbs.name", "movie.mov")
            try await Self.shot(app, "ST1-status-bar")
        }
    }

    @Test("the same bar in the dark")
    func darkAppearance() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .dark) { app in
            try await Self.resize(app, to: 1200)
            try await Self.select(app, fx, ["movie.mov"])
            try await Self.expectSize(app, "3.2", "GB")
            try await Self.expectText(app, "status.crumbs.name", "movie.mov")
            try await Self.shot(app, "ST1-status-bar-dark")
        }
    }

    @Test("the regions are groups a screen reader can step into, and the crumbs are buttons")
    func accessibility() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await Self.expectText(app, "status.crumbs.name", "report.pdf")
            let els = try await app.elements()
            let bar = try #require(els.with(identifier: "statusbar"))
            // every region says what it is (VoiceOver: "Status bar, group" → "Items and selection, group" …)
            #expect(bar.label == "Status bar" && bar.role == "AXGroup")
            #expect(els.with(identifier: "status.left")?.label == "Items and selection")
            #expect(els.with(identifier: "status.crumbs")?.label == "Path of the selected item")
            #expect(els.with(identifier: "status.right")?.label == "Disk space")
            for id in ["status.left", "status.crumbs", "status.right"] {
                let region = try #require(els.with(identifier: id))
                #expect(region.role == "AXGroup" && region.frame.width > 0 && bar.frame.insetBy(dx: -1, dy: -1).contains(region.frame), "\(id): \(region)")
            }
            // a crumb is a button with a name and a place, the "…" a menu button
            let crumb = try #require(els.with(identifier: "status.crumb:\(fx.path)"))
            #expect(crumb.role == "AXButton" && crumb.label == (fx.path as NSString).lastPathComponent && crumb.frame.width > 10, "\(crumb)")
            let children = els.subtree(of: "statusbar").map(\.identifier)
            #expect(["status.left", "status.crumbs", "status.right"].allSatisfy(children.contains), "regions: \(children)")
            #expect(els.subtree(of: "status.left").map(\.identifier).contains("status.item-count"))
            #expect(els.subtree(of: "status.right").map(\.identifier).contains("status.volume"))
            // nothing is measured twice for a screen reader: one item count, one volume text
            #expect(els.filter { $0.identifier == "status.item-count" }.count == 1 && els.filter { $0.identifier == "status.volume" }.count == 1)
            #expect(bar.frame.height < 60, "the bar is one line high, nothing hidden below it: \(bar.frame)")
            // a crumb answers a screen reader's press like a button and opens its folder
            #expect(try await app.element(identifier: "status.crumb:\(fx.path)") != nil)
            try await app.press(identifier: "status.crumb:\(fx.path)")
            try await app.waitUntil("the press opened the folder") { $0.pane.path == fx.path && $0.pane.selectedNames == ["report.pdf"] }
        }
    }

    // MARK: live, per window, hidden

    @Test("a selected file that grows on disk: the size follows by itself")
    func aSelectedFileGrows() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, ["notes.md", "report.pdf"])
            try await Self.expectSize(app, "186", "KB")
            try fx.create("notes.md", .sized(5_000_000))  // another program writes 5 MB into it
            try await Self.expectSize(app, "5.2", "MB")
            try fx.remove("report.pdf")  // …and one of the two goes away: it leaves the selection and the sum
            try await Self.expectText(app, "status.selection", "1 selected")
            try await Self.expectSize(app, "5", "MB")
            try await Self.expectText(app, "status.item-count", "6 items")
        }
    }

    @Test("two windows and a tab: each bar tells about its own window, and a tab that comes back is up to date")
    func eachWindowHasItsOwnBar() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, ["movie.mov"])
            try await Self.expectSize(app, "3.2", "GB")
            #expect(try await app.key("cmd+n") == "menu")
            try await app.waitUntil("a second window") { $0.windows.count == 2 && $0.windows[1].isFocused }
            try await app.doubleClick(identifier: Self.row(fx, "Alpha"))
            try await app.waitUntil("window 1 is in Alpha") { $0.windows[1].activeTab?.activePane?.path == fx.path("Alpha") }
            try await app.click(identifier: Self.row(fx, "Alpha/inner.txt"))
            try await app.waitForElement("window 1 says inner.txt") { $0.identifier == "status.crumbs.name" && $0.text == "inner.txt" }

            let front = try await app.elements(window: 1)
            #expect(front.text(identifier: "status.item-count") == "1 item")
            #expect(front.text(identifier: "status.selection-size") == "6 bytes")
            // the window behind still tells about ITS folder and ITS selection
            let back = try await app.elements(window: 0)
            #expect(back.text(identifier: "status.item-count") == "7 items")
            #expect(back.text(identifier: "status.selection") == "1 selected")
            #expect(Self.matches(back.text(identifier: "status.selection-size"), "^3[.,]2 GB$"))
            #expect(back.text(identifier: "status.crumbs.name") == "movie.mov")

            // a tab that was in the background follows its pane again the moment it shows
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab in window 1") { $0.focusedWindow?.tabs.count == 2 && $0.focusedWindow?.activeTab?.index == 1 }
            try await app.key("cmd+shift+[")
            try await app.waitUntil("the first tab shows again") { $0.focusedWindow?.activeTab?.index == 0 && $0.pane.path == fx.path("Alpha") }
            try await app.key("cmd+up")
            try await app.waitUntil("up, Alpha selected") { $0.pane.path == fx.path && $0.pane.selectedNames == ["Alpha"] }
            try await Self.expectText(app, "status.item-count", "7 items")
            try await Self.expectText(app, "status.crumbs.name", "Alpha")
            try await Self.select(app, fx, ["notes.md"])
            try await Self.expectSize(app, "2", "KB")
        }
    }

    @Test("View ▸ Hide Status Bar (⌘/): the bar goes, the list takes its room, nothing follows the pane; ⌘/ brings it back; remembered")
    func hideAndShow() async throws {
        let fx = try Self.makeFixture()
        let userData = try Fixture.make([:], prefix: "se-fixture-userdata")
        defer { fx.delete(); userData.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await Self.select(app, fx, ["report.pdf"])
            try await Self.expectSize(app, "184", "KB")
            let state = try await app.state()
            #expect(state.menu("View")?.item("Hide Status Bar")?.key == "cmd+/", "Finder's shortcut")
            let listBefore = try #require(try await app.element(identifier: "list")).frame

            #expect(try await app.menu(["View", "Hide Status Bar"]).performed)
            try await Self.expectGone(app, "status.item-count")
            try await app.waitUntil("the bar follows nothing while hidden") {
                $0.feature("status-bar")["hidden"].bool == true && $0.feature("status-bar")["following"].bool == false
            }
            let els = try await app.elements()
            #expect(els.identifiers(withPrefix: "status.").isEmpty, "nothing of the bar is left for a screen reader: \(els.identifiers(withPrefix: "status."))")
            #expect(try await app.menu(["View", "Show Status Bar"], perform: false).found, "the line now reads Show Status Bar")
            // a selection change while hidden: no sum is made, no free space read
            let refreshes = try await Self.status(app)["volumeRefreshes"].int ?? 0
            try await Self.select(app, fx, ["movie.mov"])
            #expect(try await Self.status(app)["selection"]["fileBytes"].int == 184_000, "nothing was added up while the bar was hidden")
            #expect(try await Self.status(app)["volumeRefreshes"].int == refreshes)
            let listHidden = try #require(try await app.element(identifier: "list")).frame
            #expect(listHidden.height >= listBefore.height, "the list never loses room to a hidden bar: \(listBefore) → \(listHidden)")
            try await Self.shot(app, "ST1-status-bar-hidden")

            #expect(try await app.key("cmd+/") == "menu")
            try await Self.expectText(app, "status.item-count", "7 items")
            try await Self.expectSize(app, "3.2", "GB")  // back, and up to date with the selection made meanwhile
            #expect(try await Self.status(app)["following"].bool == true)
            try await app.key("cmd+/")
            try await Self.expectGone(app, "status.item-count")
        }
        // the choice is remembered, as Finder's is
        try? FileManager.default.removeItem(atPath: userData.path("settings/session.json"))
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await app.waitUntil("still hidden after a relaunch") { $0.feature("status-bar")["hidden"].bool == true }
            #expect(try await app.element(identifier: "status.item-count") == nil)
            try await app.key("cmd+/")
            try await Self.expectText(app, "status.item-count", "7 items")
        }
    }

    // MARK: the path

    static let deepTree: [String: Fixture.Node] = [
        "Projects/acme-corporation-website/source/components/navigation/mobile-menu/notes-final-v2.txt": "n",
        "Projects/acme-corporation-website/source/components/navigation/mobile-menu/another-rather-long-file-name.txt": "a",
        "Projects/acme-corporation-website/source/components/navigation/mobile-menu/Sub": .folder,
    ]
    static let deepFolder = "Projects/acme-corporation-website/source/components/navigation/mobile-menu"

    @Test("clicking a crumb opens that folder with the one you came from selected; the path shortens from the left")
    func crumbsOpenFolders() async throws {
        let fx = try Fixture.make(Self.deepTree)
        defer { fx.delete() }
        let deep = fx.path(Self.deepFolder)
        try await SuperExplorerApp.withApp(startPath: deep) { app in
            try await app.click(identifier: "entry:\(deep)/notes-final-v2.txt")
            try await Self.expectText(app, "status.crumbs.name", "notes-final-v2.txt")
            // room for the whole path? then every folder is a button; otherwise the front is behind a "…"
            let navigation = fx.path("Projects/acme-corporation-website/source/components/navigation")
            let components = fx.path("Projects/acme-corporation-website/source/components")
            #expect(try await app.element(identifier: "status.crumb:\(deep)") != nil, "the folder the file is in is always there")

            // click "navigation" (the file's grandparent): its path opens, and the folder we came from — mobile-menu — is selected
            if try await app.element(identifier: "status.crumb:\(navigation)") == nil {
                try await Self.resize(app, to: 1400)
                try await app.waitForElement("navigation in the bar") { $0.identifier == "status.crumb:\(navigation)" }
            }
            let point = try await Self.crumbCentre(app, folder: navigation)
            try await app.click(x: point.x, y: point.y)
            try await app.waitUntil("navigation is open, mobile-menu selected") { $0.pane.path == navigation && $0.pane.selectedNames == ["mobile-menu"] }
            // the bar follows: now it is the path of mobile-menu
            try await Self.expectText(app, "status.crumbs.name", "mobile-menu")
            #expect(try await Self.hasAny(app, "status.crumb:\(components)", "status.crumbs.collapsed"))
            #expect(try await app.element(identifier: "status.crumb:\(deep)") == nil, "the folder itself is the name now, not a crumb")
        }
    }

    // MARK: narrow windows

    @Test("a narrow window shortens the wording by what fits, never overlaps, and keeps the path's last two crumbs")
    func narrowWindowsNeverOverlap() async throws {
        let tree = Self.deepTree.merging(["Projects/Extra": .folder]) { a, _ in a }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        let deep = fx.path(Self.deepFolder)
        try await SuperExplorerApp.withApp(startPath: deep) { app in
            try await app.click(identifier: "entry:\(deep)/notes-final-v2.txt")
            try await Self.expectText(app, "status.crumbs.name", "notes-final-v2.txt")

            var seen: [(width: Int, wording: Wording)] = []
            for width in [1200, 1000, 900, 820, 760, 700, 640] {
                try await Self.resize(app, to: width)
                let wording = try await Self.wording(app)
                seen.append((width, wording))
                let els = try await app.elements()
                // the bar runs to the window's right edge (the AX frame of a group is the union of what it holds, so the window is the honest bound)
                let right = Double(width)

                // what is painted fits the bar and never lies on something else
                let boxes = Self.leaves(els)
                for box in boxes { #expect(box.frame.maxX <= right, "\(width): \(box.name) leaves the window: \(box.frame)") }
                var all = boxes
                let group = try #require(els.with(identifier: "status.crumbs"))
                for (path, f) in try await Self.status(app)["crumbFrames"].object.map({ ($0.key, $0.value.array.map { $0.double ?? 0 }) }) where f.count == 4 {
                    all.append(("crumb \((path as NSString).lastPathComponent)", CGRect(x: group.frame.minX + f[0], y: group.frame.minY + f[1], width: f[2], height: f[3])))
                }
                #expect(Self.intersections(all).isEmpty, "\(width) (\(wording)): \(Self.intersections(all))")

                // the wording on the bar is the wording the layout chose
                let item = els.text(identifier: "status.item-count")
                let selection = els.text(identifier: "status.selection")
                #expect(item == "0 items" || item?.hasSuffix(" items") == true || item?.hasSuffix(" item") == true)
                if wording.left == "full" {
                    #expect(selection == "1 selected", "\(width): \(selection ?? "nil")")
                    #expect(els.with(identifier: "status.selection-size") != nil)
                } else {
                    #expect(selection == "1 sel.", "\(width): the short wording: \(selection ?? "nil")")
                    #expect(els.with(identifier: "status.selection-size") == nil, "the short wording leaves the size out")
                }
                let volume = els.text(identifier: "status.volume")
                switch wording.right {
                case "full": #expect(Self.matches(volume, "^Macintosh HD · .* free$"), "\(width): \(volume ?? "nil")")
                case "short": #expect(Self.matches(volume, "^[\\d.,]+ (MB|GB|TB) free$"), "\(width): \(volume ?? "nil")")
                default: #expect(volume == nil)
                }
                // the path keeps the folder the file is in and the file, whatever else it gives up
                #expect(els.text(identifier: "status.crumbs.name") == "notes-final-v2.txt")
                #expect(els.with(identifier: "status.crumb:\(deep)") != nil, "\(width): the file's folder stays")
            }
            // as the window narrows the wording only gets shorter, and it does get shorter
            let ranks = seen.map(\.wording.rank)
            #expect(ranks == ranks.sorted(), "wider → narrower must only shorten: \(seen)")
            #expect(seen.first?.wording == .full, "a wide bar says everything: \(seen)")
            #expect(seen.last?.wording.left == "short" && seen.last?.wording.right != "full", "the narrowest window uses the short wordings: \(seen)")
            #expect(try await app.element(identifier: "status.crumbs.collapsed") != nil, "at 640 the front of the path is behind a '…'")

            try await Self.shot(app, "ST1-status-bar-narrow")
        }
    }

    @Test("the wording follows what is in the bar, not the window's width")
    func fitIsMeasuredNotGuessed() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.resize(app, to: 760)
            // nothing selected: no path to make room for, so everything is long
            try await Self.expectText(app, "status.item-count", "7 items")
            #expect(try await Self.wording(app) == .full)
            // the same window with a selection: the path wants its room, so the sides shorten
            try await Self.select(app, fx, ["movie.mov"])
            try await Self.expectText(app, "status.crumbs.name", "movie.mov")
            let with = try await Self.wording(app)
            #expect(with.rank > Wording.full.rank, "the same 760 pt window now says \(with)")
            // …and back: click the empty part of the list, the selection (and its path) goes and the long wording returns
            let list = try #require(try await app.element(identifier: "list"))
            try await app.click(x: list.frame.midX, y: list.frame.maxY - 40)
            try await app.waitUntil("nothing selected") { $0.pane.selection.isEmpty }
            try await Self.expectGone(app, "status.crumbs")
            var back = try await Self.wording(app)
            let deadline = Date().addingTimeInterval(5)
            while back != .full, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                back = try await Self.wording(app)
            }
            #expect(back == .full, "without a path the same window says \(back)")
        }
    }

    // MARK: next to V1's slider

    @Test("in the icon view V1's size slider keeps the far-right place, and nothing overlaps at any width")
    func theSliderKeepsTheFarRight() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("cmd+1")  // View ▸ as Icons: the slider appears in the status bar
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
            try await app.waitForElement("the slider") { $0.identifier == "status.icon-size" }
            try await app.click(identifier: Self.row(fx, "movie.mov"))
            try await Self.expectText(app, "status.crumbs.name", "movie.mov")

            for width in [1200, 900, 760, 700, 640] {
                try await Self.resize(app, to: width)
                let els = try await app.elements()
                let right = Double(width)
                let slider = try #require(els.with(identifier: "status.icon-size"), "\(width): the slider is gone").frame
                // the bar's padding and the slider's end icon: the slider, its end icon and the bar padding end at the window edge, and nothing is further right
                #expect(slider.maxX <= right && slider.maxX > right - 60, "\(width): the slider is the far-right item: \(slider)")
                var boxes = Self.leaves(els)
                boxes.append(("status.icon-size", slider))
                #expect(Self.intersections(boxes).isEmpty, "\(width): \(Self.intersections(boxes))")
                if let volume = els.with(identifier: "status.volume") {
                    #expect(volume.frame.maxX <= slider.minX + 1, "\(width): the disk text is left of the slider")
                }
                for box in boxes { #expect(box.frame.maxX <= slider.maxX + 1, "\(width): \(box.name) is right of the slider") }
            }
            try await Self.resize(app, to: 1200)
            try await Self.shot(app, "ST1-status-bar-icons")
        }
    }

    // MARK: seams

    @Test("G1 and FS1 plug in: '7 items, 3 groups' and folders that have been measured")
    func seams() async throws {
        let fx = try Self.makeFixture()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.expectText(app, "status.item-count", "7 items")
            #expect(try await app.command("status.e2e.groups-3"))
            try await Self.expectText(app, "status.item-count", "7 items, 3 groups")
            #expect(try await app.command("status.e2e.groups-off"))
            try await Self.expectText(app, "status.item-count", "7 items")

            // FS1 is real now: stand in for it, so that the test decides what has been measured (the stand-in is what the bar asks)
            #expect(try await app.command("status.e2e.fs1-install"))
            try await Self.select(app, fx, ["Alpha", "report.pdf"])
            try await Self.expectSize(app, "184", "KB")
            // the bar asks it to measure the folder and keeps saying 184 KB until it has an answer
            try await app.waitUntil("FS1 was asked about Alpha") { $0.feature("status-bar")["fs1Requests"].strings == [fx.path("Alpha")] }
            #expect(Self.matches(try await Self.drawnSize(app), Self.size("184", "KB")))
            // it answers (2 MB per folder): the total counts the folder
            #expect(try await app.command("status.e2e.fs1-answer"))
            try await Self.expectSize(app, "2.2", "MB")
            // two folders, only one asked about so far… and a selection of folders alone is a sum, not a dash
            try await Self.select(app, fx, ["Alpha"])
            try await Self.expectSize(app, "2", "MB")
            try await Self.select(app, fx, ["Alpha", "Beta"])
            // Beta has not been measured: the dash is gone because Alpha counts, Beta is asked about
            try await app.waitUntil("FS1 was asked about Beta") { $0.feature("status-bar")["fs1Requests"].strings.contains(fx.path("Beta")) }
        }
    }

    // MARK: the volume

    @Test("the volume follows the folder you are in and is read again after a file operation")
    func volumeFollowsNavigationAndFileOperations() async throws {
        let fx = try Self.makeFixture()
        let drives = try Fixture.make(["Samsung T7/Photos": .folder], prefix: "se-fixture-volumes")
        let trash = try Fixture.make([:], prefix: "se-fixture-trash")
        let pasteboard = "se.test.\(UUID().uuidString.prefix(8))"
        defer { fx.delete(); drives.delete(); trash.delete() }
        try await SuperExplorerApp.withApp(
            startPath: fx.path, env: ["SE_VOLUMES_DIR": drives.path, "SE_TRASH_DIR": trash.path, "SE_PASTEBOARD": pasteboard]
        ) { app in
            try await app.waitForElement("the boot volume's text") { $0.identifier == "status.volume" && $0.text.hasPrefix("Macintosh HD · ") }

            // another drive: its name, its numbers
            try await app.click(identifier: "sidebar:\(drives.path("Samsung T7"))")
            try await app.waitUntil("the drive is open") { $0.pane.path == drives.path("Samsung T7") }
            try await app.waitForElement("the drive's text") { $0.identifier == "status.volume" && $0.text.hasPrefix("Samsung T7 · ") }
            try await app.key("cmd+[")
            try await app.waitUntil("back") { $0.pane.path == fx.path }
            try await app.waitForElement("the boot volume again") { $0.identifier == "status.volume" && $0.text.hasPrefix("Macintosh HD · ") }

            // a file operation: the free space is asked for again (the number itself moves with the whole machine's disk)
            let before = try await Self.status(app)["volumeRefreshes"].int ?? 0
            try await Self.select(app, fx, ["report.pdf"])
            try await app.key("cmd+c")
            try await app.key("cmd+v")
            try await app.waitUntil("the copy is there") { $0.pane.visibleNames.contains("report 2.pdf") }
            try await app.waitUntil("the free space was read again after the copy") { ($0.feature("status-bar")["volumeRefreshes"].int ?? 0) > before }
        }
    }

    // MARK: a big selection

    /// A folder of `count` empty files (every tenth holds 10 bytes), made with plain system calls: `Fixture` is for small trees.
    static func makeBigFolder(count: Int) throws -> Fixture {
        let fx = try Fixture.make([:], prefix: "se-fixture-big")
        let ten = Array("0123456789".utf8)
        for i in 0..<count {
            let fd = open(fx.path(String(format: "file-%06d.dat", i)), O_CREAT | O_WRONLY, 0o644)
            guard fd >= 0 else { throw E2EError.launchFailed("could not create file \(i): errno \(errno)") }
            if i % 10 == 0 { _ = write(fd, ten, 10) }
            close(fd)
        }
        return fx
    }

    @Test("FS1 with a big selection: the folders are looked up off the main thread, and nothing trips")
    func folderSizesAreReadInTheBackground() async throws {
        let fx = try Self.makeBigFolder(count: 6_000)
        defer { fx.delete() }
        try fx.mkdir("aaa-folder")
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitForElement(timeout: 60, "6,001 items") { $0.identifier == "status.item-count" && $0.text.filter(\.isNumber) == "6001" }
            #expect(try await app.command("status.e2e.fs1-install"))
            try await app.click(identifier: "entry:\(fx.path("aaa-folder"))")
            try await app.key("cmd+a")
            // 600 files of 10 bytes; the folder is not measured yet, so FS1 is asked — from the background sum
            try await Self.expectSize(app, "6", "KB")
            try await app.waitUntil("FS1 was asked about the folder") { $0.feature("status-bar")["fs1Requests"].strings == [fx.path("aaa-folder")] }
            #expect(try await Self.status(app)["backgroundSums"].int ?? 0 >= 1, "6,001 selected items are summed off the main thread")
            #expect(try await app.command("status.e2e.fs1-answer"))
            try await Self.expectSize(app, "2", "MB")  // 2 MB for the folder + 6 KB: `measuredSize` answered on a background thread
        }
    }

    @Test("⌘A on 100,000 items: the count is at once, the size comes from a background sum and the window never stalls")
    func aHundredThousandItems() async throws {
        let count = 100_000
        let fx = try Self.makeBigFolder(count: count)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.waitForElement(timeout: 90, "100,000 items") { $0.identifier == "status.item-count" && $0.text.filter(\.isNumber) == "100000" }
            try await app.click(identifier: "entry:\(fx.path("file-000000.dat"))")
            try await Self.expectText(app, "status.selection", "1 selected")

            try await app.key("cmd+a")
            // the window answers while the sum runs: ask for something small repeatedly and time each answer
            var slowest = 0.0
            var polls = 0
            let deadline = Date().addingTimeInterval(60)
            var sized = false
            while !sized, Date() < deadline {
                try await Self.expectSizeBelongsToSelection(app, "⌘A on 100,000")
                let start = Date()
                _ = try await app.tokens()  // the cheapest question the main thread can answer: its round trip is how long it was busy
                slowest = max(slowest, Date().timeIntervalSince(start))
                polls += 1
                let els = try await app.elements()
                if Self.matches(try await Self.drawnSize(app), Self.size("100", "KB")),
                    els.text(identifier: "status.selection")?.filter(\.isNumber) == "\(count)"
                {
                    sized = true
                }
            }
            #expect(sized, "100,000 selected with their size, 100 KB, within a minute")
            #expect(try await Self.status(app)["backgroundSums"].int ?? 0 >= 1, "a selection this big is summed off the main thread")
            // each `elements` answer is the main thread answering; list work for 100,000 rows is not ours, the bar adds nothing noticeable
            print("ST1 big selection: \(polls) polls, slowest \(slowest) s")
            #expect(slowest < 2.0, "the window stalled for \(slowest) s while selecting 100,000 items")

            // one item again: the sum shrinks back, the count follows — and the 100 KB of the old selection is never drawn
            // next to "1 selected" while the new sum waits for its turn
            try await app.click(identifier: "entry:\(fx.path("file-000010.dat"))")
            let oneDeadline = Date().addingTimeInterval(20)
            while try await Self.drawnSize(app) != "(10 bytes)", Date() < oneDeadline {
                try await Self.expectSizeBelongsToSelection(app, "one item after 100,000")
            }
            try await Self.expectText(app, "status.selection", "1 selected")
            try await Self.expectSizeText(app, "(10 bytes)", spoken: "10 bytes")
            // another single file: the same count, the same size even — and still the size must be THIS file's
            try await app.click(identifier: "entry:\(fx.path("file-000000.dat"))")
            try await Self.expectSizeBelongsToSelection(app, "another single item")
            try await app.waitUntil("file-000000 is selected") { $0.pane.selectedNames == ["file-000000.dat"] }
            try await Self.expectSizeText(app, "(10 bytes)", spoken: "10 bytes")
        }
    }
}
