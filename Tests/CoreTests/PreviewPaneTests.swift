import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Preview pane — width, visibility, scoring, words")
struct PreviewPaneTests {
    // MARK: width (Hap's Q2.2)

    @Test func hasOneDefaultThatDoesNotDependOnTheSelection() {
        #expect(PreviewWidth.defaultWidth(windowWidth: 1440) == PreviewWidth.standard)
        #expect(PreviewWidth.defaultWidth(windowWidth: 1100) == PreviewWidth.standard)
        #expect(PreviewWidth.defaultWidth(windowWidth: 1099) == PreviewWidth.compact)
        #expect(PreviewWidth.defaultWidth(windowWidth: 1440, paneCount: 2) == PreviewWidth.standard)
        #expect(PreviewWidth.defaultWidth(windowWidth: 1440, paneCount: 4) == PreviewWidth.compact)
        #expect(PreviewWidth.compact < PreviewWidth.standard)
    }

    @Test func aDraggedOrSavedWidthStaysBetweenTheMinimumAndMaximum() {
        #expect(PreviewWidth.clamp(100, windowWidth: 1400) == PreviewWidth.minimum)
        #expect(PreviewWidth.clamp(5000, windowWidth: 1400) == 1050)  // 75 % of the window
        #expect(PreviewWidth.clamp(401.4, windowWidth: 1400) == 401)
        // the window may leave less than the maximum, never less than the minimum
        #expect(PreviewWidth.clamp(600, windowWidth: 1400, available: 500) == 500)
        #expect(PreviewWidth.clamp(600, windowWidth: 1400, available: 100) == PreviewWidth.minimum)
    }

    @Test func theMaximumIsThreeQuartersOfTheWindow() {
        #expect(PreviewWidth.maximum(windowWidth: 1400) == 1050)
        #expect(PreviewWidth.maximum(windowWidth: 2000) == 1500)
        #expect(PreviewWidth.maximum(windowWidth: 801) == 600)  // rounded down
        #expect(PreviewWidth.maximum(windowWidth: 200) == PreviewWidth.minimum)  // a tiny window still gets the minimum
    }

    @Test func theUsersWidthBeatsTheDefault() {
        #expect(PreviewWidth.resolved(saved: nil, windowWidth: 1440) == PreviewWidth.standard)
        #expect(PreviewWidth.resolved(saved: nil, windowWidth: 900) == PreviewWidth.compact)
        #expect(PreviewWidth.resolved(saved: 500, windowWidth: 900) == 500)
        #expect(PreviewWidth.resolved(saved: 500, windowWidth: 1440, available: 420) == 420)
        #expect(PreviewWidth.resolved(saved: 1000, windowWidth: 1440) == 1000)
        #expect(PreviewWidth.resolved(saved: 50, windowWidth: 1440) == PreviewWidth.minimum)
    }

    // MARK: a window too narrow for the pane

    @Test func theWindowNeedsRoomForSidebarColumnAndPane() {
        let needed = PreviewWidth.roomNeeded(sidebar: 180, contentMinimum: 320)
        #expect(needed == 180 + 320 + PreviewWidth.minimum)
        #expect(PreviewWidth.roomNeeded(sidebar: 0, contentMinimum: 320) == 320 + PreviewWidth.minimum)  // sidebar hidden: more room
        // shown: fits up to and including the line; out: comes back only with the hysteresis to spare
        #expect(PreviewWidth.windowHasRoom(windowWidth: needed, needed: needed, paneIsOut: false))
        #expect(!PreviewWidth.windowHasRoom(windowWidth: needed - 1, needed: needed, paneIsOut: false))
        #expect(!PreviewWidth.windowHasRoom(windowWidth: needed, needed: needed, paneIsOut: true))
        #expect(PreviewWidth.windowHasRoom(windowWidth: needed + PreviewWidth.roomHysteresis, needed: needed, paneIsOut: true))
    }

    @Test func aDragThatReachesTheLineTakesThePaneAway() {
        // AppKit holds the window at its content's minimum, so the proposed width stops AT the line: that is already "no room"
        #expect(PreviewWidth.dragLeavesNoRoom(proposed: 740, current: 800, needed: 740))
        #expect(PreviewWidth.dragLeavesNoRoom(proposed: 700, current: 800, needed: 740))
        #expect(!PreviewWidth.dragLeavesNoRoom(proposed: 741, current: 800, needed: 740))
        // dragging wider, or not moving, never takes it away
        #expect(!PreviewWidth.dragLeavesNoRoom(proposed: 740, current: 740, needed: 740))
        #expect(!PreviewWidth.dragLeavesNoRoom(proposed: 900, current: 740, needed: 740))
    }

    @Test func noRoomHidesThePaneWithoutChangingTheUsersWish() {
        #expect(!PreviewPaneRules.isShown(userWants: true, viewHidesPreview: false, overridden: false, windowHasRoom: false))
        #expect(PreviewPaneRules.isShown(userWants: true, viewHidesPreview: false, overridden: false, windowHasRoom: true))
        #expect(PreviewPaneRules.isShown(userWants: true, viewHidesPreview: false, overridden: false))
        #expect(!PreviewPaneRules.isShown(userWants: false, viewHidesPreview: false, overridden: false, windowHasRoom: true))
    }

    // MARK: settings

    @Test func settingsRoundTripAndTolerateMissingKeys() throws {
        let saved = PreviewSettings(visible: false, width: 412)
        let back = try JSONDecoder().decode(PreviewSettings.self, from: JSONEncoder().encode(saved))
        #expect(back == saved)

        let onlyWidth = try JSONDecoder().decode(PreviewSettings.self, from: Data(#"{"width": 300}"#.utf8))
        #expect(onlyWidth == PreviewSettings(visible: true, width: 300))
        let empty = try JSONDecoder().decode(PreviewSettings.self, from: Data("{}".utf8))
        #expect(empty == PreviewSettings(visible: true, width: nil))
        #expect(PreviewSettings().visible)  // shown until the user hides it
    }

    // MARK: visibility

    @Test func aViewThatPreviewsItselfHidesThePaneButASearchOverrideDoesNot() {
        #expect(PreviewPaneRules.isShown(userWants: true, viewHidesPreview: false, overridden: false))
        #expect(!PreviewPaneRules.isShown(userWants: true, viewHidesPreview: true, overridden: false))
        // search results are a list again, even on top of the column view
        #expect(PreviewPaneRules.isShown(userWants: true, viewHidesPreview: true, overridden: true))
        // the user's ⇧⌘P always wins
        #expect(!PreviewPaneRules.isShown(userWants: false, viewHidesPreview: false, overridden: false))
        #expect(!PreviewPaneRules.isShown(userWants: false, viewHidesPreview: true, overridden: true))
    }

    // MARK: renderer scoring

    @Test func theHighestScoreWinsAndZeroNeverDoes() {
        #expect(PreviewMatch.best([]) == nil)
        #expect(PreviewMatch.best([0, 0]) == nil)
        #expect(PreviewMatch.best([1, 20, 10]) == 1)
        #expect(PreviewMatch.best([0, 5, 0]) == 1)
        #expect(PreviewMatch.best([7, 7, 3]) == 0)  // a tie goes to the earlier (lower `order`) contribution
    }

    @Test func imagesAreToldBySystemTypeFirstAndExtensionSecond() {
        #expect(PreviewKinds.isImage(contentType: "public.png", ext: "png"))
        #expect(PreviewKinds.isImage(contentType: "public.heic", ext: "heic"))
        #expect(PreviewKinds.isImage(contentType: "public.svg-image", ext: "svg"))
        #expect(PreviewKinds.isImage(contentType: nil, ext: "JPG"))
        #expect(!PreviewKinds.isImage(contentType: "com.adobe.pdf", ext: "pdf"))
        #expect(!PreviewKinds.isImage(contentType: "public.plain-text", ext: "txt"))
        #expect(!PreviewKinds.isImage(contentType: nil, ext: "txt"))
        // a wrong extension does not turn a text file into an image when the system knows better
        #expect(!PreviewKinds.isImage(contentType: "public.plain-text", ext: "txt"))
    }

    // MARK: the words

    @Test func itemCountPluralisesAndGroupsThousands() {
        #expect(PreviewText.itemsLabel(0) == "0 items")
        #expect(PreviewText.itemsLabel(1) == "1 item")
        #expect(PreviewText.itemsLabel(3) == "3 items")
        #expect(PreviewText.itemsLabel(1284) == Formatting.itemCount(1284), "the same words and number format as the status bar")
        #expect(PreviewText.itemsLabel(1284).hasSuffix(" items"))
    }

    @Test func subtitles() {
        #expect(PreviewText.subtitle(kind: "Folder", isFolder: true, isPackage: false, size: nil, itemCount: 3) == "Folder · 3 items")
        #expect(PreviewText.subtitle(kind: "Folder", isFolder: true, isPackage: false, size: nil, itemCount: 1) == "Folder · 1 item")
        #expect(PreviewText.subtitle(kind: "Folder", isFolder: true, isPackage: false, size: nil, itemCount: nil) == "Folder")
        #expect(PreviewText.subtitle(kind: "PNG image", isFolder: false, isPackage: false, size: 2048, itemCount: nil) == "PNG image · 2 KB")
        #expect(PreviewText.subtitle(kind: "Plain text", isFolder: false, isPackage: false, size: 0, itemCount: nil) == "Plain text · Zero bytes")
        #expect(PreviewText.subtitle(kind: "Application", isFolder: false, isPackage: true, size: nil, itemCount: nil) == "Application")
        #expect(PreviewText.subtitle(kind: "Document", isFolder: false, isPackage: false, size: nil, itemCount: nil) == "Document")
    }

    @Test func severalItems() {
        let files = PreviewText.multiple(count: 3, filesSize: 3_200_000, hasFolders: false)
        #expect(files.title == "3 items")
        #expect(files.subtitle == Formatting.formatSize(3_200_000), "sizes follow the system's number format (3.2 MB / 3,2 MB)")
        let mixed = PreviewText.multiple(count: 2, filesSize: 184_000, hasFolders: true)
        #expect(mixed.title == "2 items")
        #expect(mixed.subtitle == "\(Formatting.formatSize(184_000)) · folder sizes not included")
    }

    // MARK: info rows

    @Test func rowsOfTheSameLabelCollapseToTheHighestPriorityThatHasAValue() {
        let rows: [InfoRowCandidate<String>] = [
            .init(label: "Modified", order: 20, value: "Today"),
            .init(label: "Created", order: 10, value: "Yesterday"),
            .init(label: "Size", order: 40, priority: 0, value: "—"),  // the pane's placeholder
            .init(label: "Size", order: 40, priority: 100, value: "3.2 GB"),  // FS1's real one
            .init(label: "Tags", order: 50, value: nil),  // a feature that has nothing for this entry adds no row
        ]
        let merged = InfoRowMerge.merge(rows)
        #expect(merged.map(\.label) == ["Created", "Modified", "Size"])
        #expect(merged.map(\.value) == ["Yesterday", "Today", "3.2 GB"])
    }

    @Test func aHigherPriorityRowWithoutAValueLetsThePlaceholderStay() {
        let rows: [InfoRowCandidate<String>] = [
            .init(label: "Size", order: 40, priority: 100, value: nil),  // FS1 has no size for this entry (a file)
            .init(label: "Size", order: 40, priority: 0, value: "—"),
        ]
        #expect(InfoRowMerge.merge(rows).map(\.value) == ["—"])
    }

    @Test func rowsKeepRegistrationOrderOnATie() {
        let rows: [InfoRowCandidate<Int>] = [
            .init(label: "B", order: 10, value: 1), .init(label: "A", order: 10, value: 2), .init(label: "C", order: 5, value: 3),
        ]
        #expect(InfoRowMerge.merge(rows).map(\.label) == ["C", "B", "A"])
    }

    @Test func theLauncherCardSaysWhoseAppsAFolderUses() {
        let own = PreviewLauncherText.summary(isInherited: false, sourceName: "Projects", appNames: ["Terminal", "Xcode"])
        #expect(own.text == "This folder has its own apps: Terminal, Xcode." && own.bold == nil)
        let inherited = PreviewLauncherText.summary(isInherited: true, sourceName: "home", appNames: ["Terminal"])
        #expect(inherited.text == "Uses the launcher from home: Terminal." && inherited.bold == "home")
        #expect(PreviewLauncherText.summary(isInherited: false, sourceName: "x", appNames: []).text == "This folder has its own apps: no apps.")
        #expect(PreviewLauncherText.setUp(folderName: "Projects") == "Set apps just for Projects…")
    }

    @Test func aSelectionOfSeveralSumsItsFilesAndNotesItsFolders() {
        let dir = URL(fileURLWithPath: "/tmp/x")
        func file(_ name: String, _ size: Int64) -> FileEntry {
            FileEntry(url: dir.appendingPathComponent(name), name: name, isDirectory: false, size: size, modified: nil)
        }
        let folder = FileEntry(url: dir.appendingPathComponent("F"), name: "F", isDirectory: true, size: nil, modified: nil)
        #expect(PreviewSelectionSize(of: [file("a", 1000), file("b", 24)]) == PreviewSelectionSize(filesSize: 1024, hasFolders: false))
        #expect(PreviewSelectionSize(of: [file("a", 1000), folder]) == PreviewSelectionSize(filesSize: 1000, hasFolders: true))
    }

    // MARK: how long a renderer lives

    @Test func aRendererIsKeptWhileItsFileIsUnchangedRefreshedWhenItChangesAndReplacedForAnotherFile() {
        let url = URL(fileURLWithPath: "/tmp/x/notes.txt")
        let then = Date(timeIntervalSince1970: 1_000), later = Date(timeIntervalSince1970: 2_000)
        func entry(size: Int64, modified: Date, lastOpened: Date? = nil) -> FileEntry {
            FileEntry(url: url, isDirectory: false, size: size, modified: modified, lastOpened: lastOpened)
        }
        let shown = entry(size: 10, modified: then)
        // the listing was read again, another file changed: the controller is left alone
        #expect(PreviewRendererLifetime.step(sameRendererAndFile: true, shown: shown, now: shown) == .keep)
        // reading the file for its preview may move its access time: that must never restart the renderer
        #expect(PreviewRendererLifetime.step(sameRendererAndFile: true, shown: shown, now: entry(size: 10, modified: then, lastOpened: later)) == .keep)
        // saved again: a new date, or a new size
        #expect(PreviewRendererLifetime.step(sameRendererAndFile: true, shown: shown, now: entry(size: 10, modified: later)) == .refresh)
        #expect(PreviewRendererLifetime.step(sameRendererAndFile: true, shown: shown, now: entry(size: 11, modified: then)) == .refresh)
        // another file or another renderer, or nothing on screen yet
        #expect(PreviewRendererLifetime.step(sameRendererAndFile: false, shown: shown, now: shown) == .replace)
        #expect(PreviewRendererLifetime.step(sameRendererAndFile: true, shown: nil, now: shown) == .replace)
    }
}
