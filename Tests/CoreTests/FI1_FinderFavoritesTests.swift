import Foundation
import Testing

@testable import SuperExplorerCore

/// FI1 — Import Favorites from Finder: what is offered, what starts ticked, when the app asks by itself.
@Suite("FI1 · Finder favorites")
struct FI1_FinderFavoritesTests {
    private let home = URL(fileURLWithPath: "/Users/demo")
    private var defaults: PinnedFolders { .defaults(home: home) }

    private func item(_ path: String, _ name: String? = nil) -> FinderFavorite {
        FinderFavorite(name: name ?? (path as NSString).lastPathComponent, path: path)
    }

    @Test func offersWhatTheSidebarDoesNotHaveInFindersOrder() {
        let found = [
            item("/Applications"), item("/Users/demo/Work"), item("/Users/demo/Documents/"), item("/Users/demo/Pictures"), item("/Users/demo/Work/"),
        ]
        #expect(FinderFavorites.offer(found, pinned: defaults).map(\.path) == ["/Users/demo/Work", "/Users/demo/Pictures"])
    }

    @Test func leavesOutWhatIsNoFolderOfTheUsers() {
        let found = [
            item("/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/myDocuments.cannedSearch", "Recents"),
            item("/Users/demo/Library/Saved Searches/Big.savedSearch"), item("/Applications/Safari.app"), item("/Users/demo/.Trash/Old"),
            item("relative/path"),
        ]
        #expect(FinderFavorites.offer(found, pinned: defaults).isEmpty)
    }

    @Test func iCloudDriveKeepsItsName() {
        let offer = FinderFavorites.offer(
            [item("/Users/demo/Library/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"), item("/Users/demo/Work", "Work (Finder)")],
            pinned: defaults)
        #expect(offer.map(\.title) == ["iCloud Drive", "Work"])
    }

    @Test func aDefaultFolderTheUserRemovedStartsUnticked() {
        var pinned = defaults
        pinned.remove("/Applications")
        let offer = FinderFavorites.offer([item("/Applications"), item("/Users/demo/Work")], pinned: pinned)
        #expect(offer.map { FinderFavorites.startsTicked($0, home: home) } == [false, true])
    }

    @Test func appendKeepsTheListAndSkipsWhatIsThere() {
        var pinned = defaults
        let added = pinned.append([
            PinnedFolder(path: "/Users/demo/Work"), PinnedFolder(path: "/Applications"), PinnedFolder(path: "/Users/demo/Work"),
            PinnedFolder(path: "/x", label: "iCloud Drive"),
        ])
        #expect(added.map(\.path) == ["/Users/demo/Work", "/x"])
        #expect(pinned.items.map(\.path) == defaults.items.map(\.path) + ["/Users/demo/Work", "/x"])
        #expect(pinned.items.last?.title == "iCloud Drive")
    }

    @Test func asksOnceAndOnlyWhenThereIsSomethingToAsk() {
        func decide(_ record: FinderImportRecord? = nil, read: Bool = true, offered: Int? = 3, up: Bool = true, welcome: Bool = false) -> FinderImportDecision {
            .decide(record: record, isRead: read, offered: offered, windowsAreUp: up, welcomeComesFirst: welcome)
        }
        #expect(decide() == .ask)
        #expect(decide(read: false, offered: nil) == .wait)
        #expect(decide(up: false) == .wait)
        #expect(decide(welcome: true) == .wait)
        #expect(decide(offered: 0) == .recordNothingNew)
        #expect(decide(offered: nil) == .nothing, "a list that cannot be read is tried again at the next launch")
        for answer in [FinderImportRecord.Answer.shown, .imported, .declined, .nothingNew] {
            #expect(decide(FinderImportRecord(answer: answer)) == .nothing)
        }
    }

    @Test func aRecordFromAnotherVersionIsStillAnAnswer() throws {
        let record = try JSONDecoder().decode(FinderImportRecord.self, from: Data(#"{"answer":"later-word"}"#.utf8))
        #expect(record.answer == .shown)
    }
}
