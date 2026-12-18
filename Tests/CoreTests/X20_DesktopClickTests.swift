import Foundation
import Testing

@testable import SuperExplorerCore

/// X20 — a folder double-clicked on the Desktop opens here and Finder never gets the second click.
@Suite("X20 · double-click on a Desktop folder")
struct DesktopClickTests {
    private let icon = DesktopPoint(x: 100, y: 100)

    /// The first click at (100, 100) — on the icon — with its look-up answered.
    private func afterFirstClick(_ folder: String?) -> DesktopClickPlanner {
        var planner = DesktopClickPlanner()
        guard case .passAndLookUp(let token) = planner.mouseDown(clickCount: 1, x: 100, y: 100, plain: true) else { return planner }
        planner.found(folder.map { DesktopFolderHit(path: $0, icon: icon, firstClickOnIcon: true) }, token: token)
        return planner
    }

    @Test func theFirstClickIsFindersAndTheSecondOneIsOurs() {
        var planner = DesktopClickPlanner()
        #expect(planner.mouseDown(clickCount: 1, x: 100, y: 100, plain: true) == .passAndLookUp(token: 1))
        #expect(planner.mouseUp() == .pass, "Finder gets the whole first click: it selects the folder")
        planner.found(DesktopFolderHit(path: "/Users/me/Desktop/Work", icon: icon, firstClickOnIcon: true), token: 1)
        // on the icon: Finder gets nothing of the second click (a click there would be its double-click)
        #expect(planner.mouseDown(clickCount: 2, x: 103, y: 98, plain: true) == .take(path: "/Users/me/Desktop/Work", clickIcon: nil))
        #expect(planner.mouseUp() == .swallow, "a mouse-up without its mouse-down is not given to Finder")
        #expect(planner.mouseUp() == .pass, "only that one")
    }

    @Test func afterAClickOnTheNameFinderGetsAClickOnTheIconSoItDoesNotRenameTheFolder() {
        var planner = DesktopClickPlanner()
        _ = planner.mouseDown(clickCount: 1, x: 100, y: 145, plain: true)
        planner.found(DesktopFolderHit(path: "/d/Work", icon: icon, firstClickOnIcon: false), token: 1)
        #expect(planner.mouseDown(clickCount: 2, x: 100, y: 145, plain: true) == .take(path: "/d/Work", clickIcon: icon))
        #expect(planner.mouseUp() == .endOnIcon(icon), "down and up at the same place: no drag")
        #expect(planner.mouseUp() == .pass)
    }

    @Test func whereTheClickWasComesFromTheIconsFrame() {
        let frame = (x: -232.0, y: 768.0, width: 64.0, height: 64.0)   // as Finder reported a 64-point icon whose middle is (-200, 800)
        func hit(_ x: Double, _ y: Double) -> DesktopFolderHit? { DesktopFolderHit.make(path: "/d/Work", iconFrame: frame, click: DesktopPoint(x: x, y: y)) }
        #expect(hit(-200, 800) == DesktopFolderHit(path: "/d/Work", icon: DesktopPoint(x: -200, y: 800), firstClickOnIcon: true))
        #expect(hit(-230, 770)?.firstClickOnIcon == true)
        #expect(hit(-200, 845) == DesktopFolderHit(path: "/d/Work", icon: DesktopPoint(x: -200, y: 800), firstClickOnIcon: false), "the name, below")
        #expect(hit(-120, 800)?.firstClickOnIcon == false, "the name, to the right")
        #expect(hit(900, 800) == nil, "not this item's frame")
        #expect(DesktopFolderHit.make(path: "/d/Work", iconFrame: (0, 0, 0, 0), click: DesktopPoint(x: 0, y: 0)) == nil, "no frame")
        // a tiny icon: a click on the name right under it is too near its middle to send a click there
        #expect(DesktopFolderHit.make(path: "/d/Work", iconFrame: (0, 0, 16, 16), click: DesktopPoint(x: 8, y: 18)) == nil)
        #expect(DesktopFolderHit.make(path: "/d/Work", iconFrame: (0, 0, 16, 16), click: DesktopPoint(x: 8, y: 24))?.firstClickOnIcon == false)
    }

    @Test func inDoubtTheClickIsFinders() {
        var notAFolder = afterFirstClick(nil)
        #expect(notAFolder.mouseDown(clickCount: 2, x: 100, y: 100, plain: true) == .pass)
        #expect(notAFolder.mouseUp() == .pass)

        var tooLate = DesktopClickPlanner()   // the look-up has not answered yet
        _ = tooLate.mouseDown(clickCount: 1, x: 100, y: 100, plain: true)
        #expect(tooLate.mouseDown(clickCount: 2, x: 100, y: 100, plain: true) == .pass)

        var elsewhere = afterFirstClick("/d/Work")
        #expect(elsewhere.mouseDown(clickCount: 2, x: 120, y: 100, plain: true) == .pass)

        var nothing = DesktopClickPlanner()   // switched on between the two clicks
        #expect(nothing.mouseDown(clickCount: 2, x: 100, y: 100, plain: true) == .pass)
    }

    @Test func aHeldKeyLeavesTheFolderInFinder() {
        var second = afterFirstClick("/d/Work")
        #expect(second.mouseDown(clickCount: 2, x: 100, y: 100, plain: false) == .pass)
        var first = DesktopClickPlanner()
        #expect(first.mouseDown(clickCount: 1, x: 100, y: 100, plain: false) == .pass, "not even looked up")
    }

    @Test func anAnswerToAnOlderClickIsIgnored() {
        var planner = DesktopClickPlanner()
        _ = planner.mouseDown(clickCount: 1, x: 100, y: 100, plain: true)
        _ = planner.mouseDown(clickCount: 1, x: 500, y: 500, plain: true)
        planner.found(DesktopFolderHit(path: "/d/Old", icon: icon, firstClickOnIcon: true), token: 1)
        #expect(planner.mouseDown(clickCount: 2, x: 500, y: 500, plain: true) == .pass)
    }

    @Test func anAnswerFromBeforeARestartIsIgnored() {
        var planner = DesktopClickPlanner()
        guard case .passAndLookUp(let old) = planner.mouseDown(clickCount: 1, x: 100, y: 100, plain: true) else { Issue.record("no look-up"); return }
        planner.reset()   // the tap was stopped and started again while that look-up was on its way
        guard case .passAndLookUp(let new) = planner.mouseDown(clickCount: 1, x: 500, y: 500, plain: true) else { Issue.record("no look-up"); return }
        #expect(new != old)
        planner.found(DesktopFolderHit(path: "/d/Old", icon: icon, firstClickOnIcon: true), token: old)
        #expect(planner.mouseDown(clickCount: 2, x: 500, y: 500, plain: true) == .pass)
    }

    @Test func aThirdClickOpensNothingMore() {
        var planner = afterFirstClick("/d/Work")
        _ = planner.mouseDown(clickCount: 2, x: 100, y: 100, plain: true)
        _ = planner.mouseUp()
        #expect(planner.mouseDown(clickCount: 3, x: 100, y: 100, plain: true) == .swallow)
        #expect(planner.mouseUp() == .swallow)
        #expect(planner.mouseDown(clickCount: 1, x: 100, y: 100, plain: true) == .passAndLookUp(token: 2), "the next click is a new one")
    }

    @Test func onlyPlainFoldersOpenHere() {
        func opens(_ path: String, dir: Bool = true, package: Bool = false, installer: Bool = false) -> Bool {
            DesktopClickPlanner.opensHere(path: path, isDirectory: dir, isPackage: package, isInstallerDisk: installer)
        }
        #expect(opens("/Users/me/Desktop/Work"))
        #expect(!opens("/Users/me/Desktop/notes.txt", dir: false))
        #expect(!opens("/Users/me/Desktop/Tool.app", package: true))
        #expect(!opens("/Volumes/Installer", installer: true))
        #expect(!opens("/Users/me/.Trash/Old"))
        #expect(!opens(""))
    }

    @Test func theWindowOpensOnTheClickedDisplay() {
        let main = SessionFrame(x: 0, y: 96, width: 3200, height: 1674), left = SessionFrame(x: -1728, y: -397, width: 1728, height: 1085)
        let ours = SessionFrame(x: 400, y: 500, width: 1000, height: 700)
        // our window is on the clicked display: beside it, as any new window
        #expect(WindowPlacement.forDesktopClick(source: ours, clicked: main, preferred: (1400, 700)) == SessionFrame(x: 422, y: 478, width: 1000, height: 700))
        // it is on another one: its size, centred on the display that was clicked
        #expect(WindowPlacement.forDesktopClick(source: ours, clicked: left, preferred: (1400, 700)) == SessionFrame(x: -1364, y: -204.5, width: 1000, height: 700))
        // no window open: a new window's size
        #expect(WindowPlacement.forDesktopClick(source: nil, clicked: left, preferred: (1400, 700)) == SessionFrame(x: -1564, y: -204.5, width: 1400, height: 700))
    }
}
