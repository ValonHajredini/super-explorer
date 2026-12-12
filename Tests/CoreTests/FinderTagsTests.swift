import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Finder tags — codec, names, colours, dots, edits (T1)")
struct FinderTagsTests {
    @Test func parsesTheAttributeStrings() {
        #expect(TagCodec.parse("Red\n6") == FinderTag(name: "Red", color: .red))
        #expect(TagCodec.parse("Urgent\n0") == FinderTag(name: "Urgent", color: .none))
        #expect(TagCodec.parse("Clients") == FinderTag(name: "Clients", color: .none))
        // only a single digit 0…7 after the last newline is a colour
        #expect(TagCodec.parse("Odd\n9") == FinderTag(name: "Odd\n9", color: .none))
        #expect(TagCodec.parse("Odd\n12") == FinderTag(name: "Odd\n12", color: .none))
        #expect(TagCodec.parse("Q3 plan\n4") == FinderTag(name: "Q3 plan", color: .blue))
        #expect(TagCodec.raw(FinderTag(name: "Urgent", color: .red)) == "Urgent\n6")
        #expect(TagCodec.raw(FinderTag(name: "Clients")) == "Clients\n0")
    }

    @Test func standardTagsFollowFindersOrderAndTheUsersLanguage() {
        #expect(StandardTags.english.tags.map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray"])
        #expect(StandardTags.english.tags.map(\.color.rawValue) == [6, 7, 5, 2, 4, 3, 1])
        let german = StandardTags(names: ["Kein", "Grau", "Grün", "Violett", "Blau", "Gelb", "Rot", "Orange"])
        #expect(german.tags.first == FinderTag(name: "Rot", color: .red))
        #expect(german.color(named: "rot") == .red)
        // an English name written by another app still means its colour
        #expect(german.color(named: "Red") == .red)
        #expect(german.color(named: "Urgent") == .none)
        // eight names or English
        #expect(StandardTags(names: ["a"]) == .english)
    }

    @Test func namesCompareWithoutCaseOrUnicodeForm() {
        #expect(TagNames.same("Red", "red"))
        #expect(TagNames.same("Caf\u{00E9}", "Cafe\u{0301}"))
        #expect(!TagNames.same("Red", "Reds"))
    }

    @Test func cleansWhatWasTyped() {
        #expect(TagNames.clean("  Urgent  ") == "Urgent")
        #expect(TagNames.clean("a\nb") == "a b")  // a newline would corrupt "name\ncolour"
        #expect(TagNames.clean("a\u{0}b\tc") == "a b c")
        #expect(TagNames.clean("   ") == nil)
        #expect(TagNames.clean("") == nil)
        #expect(TagNames.clean(String(repeating: "x", count: 150))?.count == TagNames.maxLength)
    }

    @Test func colourBookLearnsCustomTagColours() {
        var book = TagColorBook()
        let std = StandardTags.english
        // the system's setter wrote "\n0": the name alone says nothing
        #expect(book.resolved(FinderTag(name: "Urgent"), standard: std).color == .none)
        let learnedSomething = book.learn([FinderTag(name: "Urgent", color: .red), FinderTag(name: "Clients", color: .none)])
        #expect(learnedSomething)
        #expect(book.resolved(FinderTag(name: "urgent"), standard: std).color == .red)
        #expect(book.resolved(FinderTag(name: "Clients"), standard: std).color == .none)
        // a file's own colour wins over what was learned
        #expect(book.resolved(FinderTag(name: "Urgent", color: .blue), standard: std).color == .blue)
        // the standard names have their colour without learning anything
        #expect(book.resolved(FinderTag(name: "Green"), standard: std).color == .green)
        // learning the same thing twice changes nothing
        let again = book.learn([FinderTag(name: "Urgent", color: .red)])
        #expect(!again)
    }

    @Test func colourBookIsBounded() {
        var book = TagColorBook()
        for i in 0..<(TagColorBook.capacity + 50) { book.learn([FinderTag(name: "tag\(i)", color: .blue)]) }
        #expect(book.learned.count == TagColorBook.capacity)
        // a known tag can still change colour when the book is full
        let recoloured = book.learn([FinderTag(name: "tag0", color: .red)])
        #expect(recoloured)
    }

    @Test func dotsAreDistinctColoursAtMostThree() {
        let tags = [
            FinderTag(name: "Red", color: .red), FinderTag(name: "Urgent", color: .red), FinderTag(name: "Plain"),
            FinderTag(name: "Blue", color: .blue), FinderTag(name: "Green", color: .green), FinderTag(name: "Gray", color: .gray),
        ]
        #expect(TagDots.colors(of: tags) == [.red, .blue, .green])
        #expect(TagDots.colors(of: [FinderTag(name: "Plain")]).isEmpty)
        #expect(TagDots.colors(of: []).isEmpty)
        #expect(TagDots.colors(of: [FinderTag(name: "Red", color: .red), FinderTag(name: "Blue", color: .blue)]) == [.red, .blue])
    }

    @Test func editsKeepEveryOtherEntryVerbatim() {
        let raws = ["Urgent\n6", "Clients\n3"]
        #expect(TagEdit.adding(FinderTag(name: "Green", color: .green), to: raws) == ["Urgent\n6", "Clients\n3", "Green\n2"])
        // already there (any spelling): unchanged
        #expect(TagEdit.adding(FinderTag(name: "urgent", color: .blue), to: raws) == raws)
        #expect(TagEdit.removing("clients", from: raws) == ["Urgent\n6"])
        #expect(TagEdit.removing("Nope", from: raws) == raws)
        #expect(TagEdit.contains("URGENT", in: raws))
        // "make it hold exactly": existing entries stay as they are, in place
        let made = TagEdit.making(raws, hold: ["Clients", "New"]) { $0 == "New" ? .orange : .none }
        #expect(made == ["Clients\n3", "New\n7"])
    }

    @Test func coverageIsAllSomeOrNone() {
        let red = [FinderTag(name: "Red", color: .red)]
        let blue = [FinderTag(name: "Blue", color: .blue)]
        #expect(TagCoverage.of("Red", in: [red, red]) == .all)
        #expect(TagCoverage.of("red", in: [red, blue]) == .some)
        #expect(TagCoverage.of("Red", in: [blue, blue]) == .none)
        #expect(TagCoverage.of("Red", in: []) == .none)
        // choosing adds unless everything has it
        #expect(TagCoverage.all.choosing == false)
        #expect(TagCoverage.some.choosing == true)
        #expect(TagCoverage.none.choosing == true)
    }

    @Test func coverageWithItemsNotReadNeverTakesATagOff() {
        let red = [FinderTag(name: "Red", color: .red)]
        #expect(TagCoverage.of("Red", inPartlyKnown: [red, red]) == .all)  // everything known: the usual answer
        #expect(TagCoverage.of("Red", inPartlyKnown: [red, nil]) == .some)  // might all have it — but adding is the safe choice
        #expect(TagCoverage.of("Red", inPartlyKnown: [red, nil]).choosing)
        #expect(TagCoverage.of("Red", inPartlyKnown: [[], nil]) == .none)
        #expect(TagCoverage.of("Red", inPartlyKnown: [nil, nil]) == .none)
        #expect(TagCoverage.of("Red", inPartlyKnown: []) == .none)
    }

    @Test func aFailedWriteSaysWhyInPlainWords() {
        let ro = TagWriteFailure.message(names: ["a.txt"], reasons: [.readOnlyVolume(volume: "Backup")])
        #expect(ro.title == "The tags of “a.txt” can’t be changed.")
        #expect(ro.detail == "“a.txt” is on “Backup”, a disk that can’t be written to.")
        #expect(TagWriteFailure.message(names: ["a.txt"], reasons: [.locked]).detail == "“a.txt” is locked. Unlock it in Get Info to change its tags.")
        let two = TagWriteFailure.message(names: ["a", "b"], reasons: [.readOnlyVolume(volume: "Backup"), .readOnlyVolume(volume: "Backup")])
        #expect(two.title == "The tags of 2 items can’t be changed." && two.detail == "They are on “Backup”, a disk that can’t be written to.")
        // reasons that differ say the general thing
        #expect(TagWriteFailure.message(names: ["a", "b"], reasons: [.locked, .other]).detail.hasPrefix("You may not have permission"))
    }

    @Test func suggestsByPrefixThenContains() {
        let list = [FinderTag(name: "Urgent"), FinderTag(name: "Clients", color: .green), FinderTag(name: "Client work"), FinderTag(name: "Surgent")]
        #expect(TagSuggestions.matching("cli", in: list).map(\.name) == ["Clients", "Client work"])
        #expect(TagSuggestions.matching("urg", in: list).map(\.name) == ["Urgent", "Surgent"])
        #expect(TagSuggestions.matching("  ", in: list).count == 4)
        #expect(TagSuggestions.matching("zzz", in: list).isEmpty)
        // Return adds the listed tag (and its colour) or a new colourless one
        #expect(TagSuggestions.tagToAdd("clients", in: list) == FinderTag(name: "Clients", color: .green))
        #expect(TagSuggestions.tagToAdd(" Fresh ", in: list) == FinderTag(name: "Fresh", color: .none))
        #expect(TagSuggestions.tagToAdd("", in: list) == nil)
    }

    @Test func sidebarRowsListTheColoursThenNamedTags() {
        let std = StandardTags.english
        // no favourites readable: Finder's default colour order, then named tags (most files first)
        let rows = TagSidebar.rows(
            standard: std, favouriteNames: [], inUse: [("Clients", 2), ("Urgent", 9), ("Red", 40), ("", 3)],
            color: { $0 == "Urgent" ? .red : .none })
        #expect(rows.map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Purple", "Gray", "Urgent", "Clients"])
        #expect(rows[7].color == .red)
        // Finder's favourites set the order of the colours and add their custom tags
        let favourites = TagSidebar.rows(
            standard: std, favouriteNames: ["", "Blue", "Work", "Red"], inUse: [("Work", 1), ("Later", 5)], color: { _ in .none })
        #expect(favourites.map(\.name) == ["Blue", "Red", "Orange", "Yellow", "Green", "Purple", "Gray", "Work", "Later"])
    }

    @Test func sidebarCapsTheNamedTags() {
        let inUse = (0..<40).map { (name: "tag \($0)", count: 40 - $0) }
        let rows = TagSidebar.rows(standard: .english, favouriteNames: [], inUse: inUse, color: { _ in .none })
        #expect(rows.count == 7 + TagSidebar.maxNamed)
        #expect(rows[7].name == "tag 0")
    }
}

@Suite("Finder tags on real files (T1)")
struct TagStorageTests {
    private func fixture(_ names: [String] = ["a.txt"]) throws -> (dir: URL, files: [URL]) {
        let dir = URL(fileURLWithPath: "/private/tmp/se-T1-unit-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = names.map { dir.appendingPathComponent($0) }
        for file in files { try "x".write(to: file, atomically: true, encoding: .utf8) }
        return (dir, files)
    }

    @Test func anUntaggedFileHasNoTags() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(TagStorage.readRaw(files[0]) == .tags([]))
        #expect(TagStorage.read(files[0]).isEmpty)
        #expect(TagStorage.readRaw(dir.appendingPathComponent("missing")) == .unreadable)
    }

    @Test func writesTagsTheSystemReadsBack() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Red", color: .red), to: $0) }
        #expect(result == .done(["Red\n6"]))
        // what Foundation reads through its own API agrees
        var url = files[0]
        url.removeAllCachedResourceValues()
        #expect(try url.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Red"])
        #expect(TagStorage.read(files[0]) == [FinderTag(name: "Red", color: .red)])
    }

    @Test func anUndoPutsBackWhatTheEditFoundAndLeavesAFileChangedSinceAlone() throws {
        let (dir, files) = try fixture(["a.txt", "b.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(TagStorage.write(["Urgent\n6"], to: files[0]))
        let (before, change) = TagStorage.changeKeepingBefore(files[0]) { TagEdit.adding(FinderTag(name: "Red", color: .red), to: $0) }
        #expect(before == ["Urgent\n6"] && change == .done(["Urgent\n6", "Red\n6"]))
        // undo: back to exactly what it held (the custom colour too) ...
        #expect(TagStorage.restore(files[0], expected: ["Urgent\n6", "Red\n6"], wanted: ["Urgent\n6"]) == .done)
        #expect(TagStorage.readRaw(files[0]) == .tags(["Urgent\n6"]))
        // ... redo, and an undo that takes the last tag off leaves no attribute
        #expect(TagStorage.restore(files[0], expected: ["Urgent\n6"], wanted: ["Urgent\n6", "Red\n6"]) == .done)
        let (_, added) = TagStorage.changeKeepingBefore(files[1]) { TagEdit.adding(FinderTag(name: "Blue", color: .blue), to: $0) }
        #expect(added == .done(["Blue\n4"]))
        #expect(TagStorage.restore(files[1], expected: ["Blue\n4"], wanted: []) == .done)
        #expect(getxattr(files[1].path, TagStorage.attribute, nil, 0, 0, 0) < 0 && errno == ENOATTR)
        // the user tagged it again in the meantime: the undo leaves it alone
        #expect(TagStorage.write(["Green\n2"], to: files[1]))
        #expect(TagStorage.restore(files[1], expected: [], wanted: ["Blue\n4"]) == .changedSince)
        #expect(TagStorage.readRaw(files[1]) == .tags(["Green\n2"]))
        // already as wanted: nothing to do, counts as done; a file that is gone is left alone too
        #expect(TagStorage.restore(files[1], expected: ["X\n0"], wanted: ["Green\n2"]) == .done)
        #expect(TagStorage.restore(dir.appendingPathComponent("gone.txt"), expected: [], wanted: ["Red\n6"]) == .changedSince)
    }

    @Test func aCustomTagKeepsItsColourWhenAnotherTagIsToggled() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Finder wrote "Urgent" with its colour; the system's setter alone would turn it into "Urgent\n0" (measured)
        let seeded = try PropertyListSerialization.data(fromPropertyList: ["Urgent\n6", "Clients\n3"], format: .binary, options: 0)
        _ = seeded.withUnsafeBytes { setxattr(files[0].path, TagStorage.attribute, $0.baseAddress, $0.count, 0, 0) }
        #expect(TagStorage.read(files[0]).map(\.color) == [.red, .purple])

        _ = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Green", color: .green), to: $0) }
        #expect(TagStorage.readRaw(files[0]) == .tags(["Urgent\n6", "Clients\n3", "Green\n2"]))
        _ = TagStorage.change(files[0]) { TagEdit.removing("Green", from: $0) }
        #expect(TagStorage.readRaw(files[0]) == .tags(["Urgent\n6", "Clients\n3"]))
        // the legacy colour label moved with the tags (the system's setter did it)
        var url = files[0]
        url.removeAllCachedResourceValues()
        #expect(try url.resourceValues(forKeys: [.labelNumberKey]).labelNumber != nil)
    }

    @Test func removingTheLastTagLeavesAnUntaggedFile() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Blue", color: .blue), to: $0) }
        _ = TagStorage.change(files[0]) { TagEdit.removing("Blue", from: $0) }
        #expect(TagStorage.read(files[0]).isEmpty)
        // the attribute is gone, not left behind as an empty list (the system's setter leaves one — measured)
        #expect(getxattr(files[0].path, TagStorage.attribute, nil, 0, 0, 0) == -1 && errno == ENOATTR)
        // and the legacy colour label with it: the FinderInfo the setter had written is cleared too
        var url = files[0]
        url.removeAllCachedResourceValues()
        #expect((try url.resourceValues(forKeys: [.labelNumberKey]).labelNumber ?? 0) == 0)
    }

    @Test func aWriteKeepsEveryOtherAttributeAndTheRestOfFinderInfo() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = files[0].path
        _ = "keep me".withCString { setxattr(path, "com.example.keep", $0, 7, 0, 0) }
        // FinderInfo with a type / creator, a Finder flag and an extended flag — everything but the label must survive
        var info = [UInt8](repeating: 0, count: 32)
        info.replaceSubrange(0..<8, with: Array("TEXTttxt".utf8))
        info[8] = 0x04
        info[25] = 0x10
        _ = info.withUnsafeBytes { setxattr(path, "com.apple.FinderInfo", $0.baseAddress, 32, 0, 0) }
        func finderInfo() -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = getxattr(path, "com.apple.FinderInfo", &bytes, 32, 0, 0)
            return bytes
        }
        func value(_ name: String) -> String? {
            var bytes = [UInt8](repeating: 0, count: 64)
            let n = getxattr(path, name, &bytes, 64, 0, 0)
            return n < 0 ? nil : String(decoding: bytes.prefix(n), as: UTF8.self)
        }
        _ = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Red", color: .red), to: $0) }
        _ = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Urgent", color: .orange), to: $0) }
        #expect(value("com.example.keep") == "keep me")
        var withoutLabel = finderInfo()
        withoutLabel[9] &= ~0x0E  // the label bits (fdFlags 0x000E) are the setter's to change
        #expect(withoutLabel == info)
        _ = TagStorage.change(files[0]) { _ in [] }
        #expect(value("com.example.keep") == "keep me")
        #expect(finderInfo() == info, "removing every tag gives FinderInfo back as it was")
    }

    @Test func aLockedFileIsReportedAndLeftAlone() throws {
        let (dir, files) = try fixture()
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: files[0].path)
            try? FileManager.default.removeItem(at: dir)
        }
        _ = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Blue", color: .blue), to: $0) }
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: files[0].path)
        #expect(TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Red", color: .red), to: $0) } == .failed)
        #expect(TagStorage.change(files[0]) { _ in [] } == .failed)
        #expect(TagStorage.readRaw(files[0]) == .tags(["Blue\n4"]))
    }

    @Test func anUnreadableAttributeIsNeverRewritten() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        // a plist that is not a list of strings
        let odd = try PropertyListSerialization.data(fromPropertyList: ["not": "a list"], format: .binary, options: 0)
        _ = odd.withUnsafeBytes { setxattr(files[0].path, TagStorage.attribute, $0.baseAddress, $0.count, 0, 0) }
        #expect(TagStorage.readRaw(files[0]) == .unreadable)
        #expect(TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Red", color: .red), to: $0) } == .failed)
        #expect(TagStorage.readRaw(files[0]) == .unreadable)
    }

    @Test func aChangeThatChangesNothingWritesNothing() throws {
        let (dir, files) = try fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "Red", color: .red), to: $0) }
        #expect(TagStorage.change(files[0]) { TagEdit.adding(FinderTag(name: "red", color: .red), to: $0) } == .done(["Red\n6"]))
    }

    @Test func readManyKeepsOnlyTaggedFiles() throws {
        let (dir, files) = try fixture(["a.txt", "b.txt", "c.txt"])
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = TagStorage.change(files[1]) { TagEdit.adding(FinderTag(name: "Green", color: .green), to: $0) }
        let found = TagStorage.readMany(files)
        #expect(Array(found.keys) == [files[1]])
    }
}

@Suite("The tag walk and its environment variable (T1)")
struct TagWalkTests {
    @Test func walksATreeAndAnswersLikeSpotlight() throws {
        let root = URL(fileURLWithPath: "/private/tmp/se-T1-walk-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("Sub/Deep"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let names = ["a.txt", "Sub/b.txt", "Sub/Deep/c.txt", ".hidden/d.txt", "plain.txt"]
        for name in names { try "x".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        func tag(_ name: String, _ tags: [FinderTag]) {
            _ = TagStorage.change(root.appendingPathComponent(name)) { raws in tags.reduce(raws) { TagEdit.adding($1, to: $0) } }
        }
        tag("a.txt", [FinderTag(name: "Red", color: .red), FinderTag(name: "Urgent", color: .red)])
        tag("Sub/b.txt", [FinderTag(name: "Urgent", color: .red)])
        tag("Sub/Deep/c.txt", [FinderTag(name: "Clients")])
        tag(".hidden/d.txt", [FinderTag(name: "Urgent", color: .red)])  // hidden: not found

        let files = TagWalk.taggedFiles(under: root)
        #expect(files.count == 3)
        let inUse = TagWalk.namesInUse(in: files)
        #expect(inUse.map(\.name) == ["Clients", "Red", "Urgent"])
        #expect(inUse.first { $0.name == "Urgent" }?.count == 2)
        #expect(Set(TagWalk.files(tagged: "urgent", in: files).map { $0.lastPathComponent }) == ["a.txt", "b.txt"])
        #expect(TagWalk.files(tagged: "Nope", in: files).isEmpty)
        // the visited limit stops a huge tree
        #expect(TagWalk.taggedFiles(under: root, visitedLimit: 1).count <= 1)
    }
}
