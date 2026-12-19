import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

/// The offer a sender would make for these entries (the raw paths, as sent).
private func offer(for entries: [SuperDropEntry]) -> SuperDropOffer {
    var files = 0, folders = 0, tops = 0
    var size: Int64 = 0
    var items: [SuperDropOfferItem] = []
    for entry in entries {
        if entry.isFolder { folders += 1 } else { files += 1; size += entry.size }
        if !entry.path.contains("/") {
            tops += 1
            if items.count < SuperDropOffer.maxItems { items.append(.init(name: entry.path, isFolder: entry.isFolder)) }
        }
    }
    return SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: files, folders: folders, size: size, top: tops, items: items)
}

private func entries(_ raw: [[String: Any]]) -> [SuperDropEntry] {
    raw.map { SuperDropEntry(path: $0["p"] as! String, size: ($0["s"] as? NSNumber)?.int64Value ?? 0, isFolder: ($0["d"] as? Bool) == true) }
}

@Suite("NB4 · paths of a list (the samples both apps run)")
struct NB4_SuperDropPathsTests {
    @Test func theGoodPathsAreAcceptedAndCleanedAsTheSamplesSay() throws {
        let doc = try FrameSamples.load("paths.json")
        for item in try #require(doc["ok"] as? [[String: Any]]) {
            let name = item["name"] as! String
            let list = entries(item["entries"] as! [[String: Any]])
            var accumulator = SuperDropList(offer: offer(for: list))
            let refusal = accumulator.add(part: 0, entries: list, last: true)
            #expect(refusal == nil, "\(name): \(String(describing: refusal))")
            #expect(accumulator.entries.map(\.path) == (item["cleaned"] as! [String]), "\(name)")
            #expect(accumulator.changedCount == (item["changed"] as! [Bool]).filter { $0 }.count, "\(name): the report counts what changed")
            #expect(accumulator.isComplete)
        }
    }

    @Test func theBadPathsRefuseTheWholeListBeforeAnythingIsWritten() throws {
        let doc = try FrameSamples.load("paths.json")
        for item in try #require(doc["refused"] as? [[String: Any]]) {
            let name = item["name"] as! String
            let list = entries(item["entries"] as! [[String: Any]])
            var accumulator = SuperDropList(offer: offer(for: list))
            let refusal = accumulator.add(part: 0, entries: list, last: true)
            #expect(refusal != nil, "\(name) was accepted")
            // refused for its path, not because the offer did not add up
            #expect(refusal != .notAsOffered, "\(name)")
        }
    }

    @Test func aListThatIsNotWhatWasOfferedIsRefused() {
        let list = [SuperDropEntry(path: "a", size: 5), SuperDropEntry(path: "b", size: 5)]
        var good = SuperDropList(offer: offer(for: list))
        #expect(good.add(part: 0, entries: list, last: true) == nil)
        var wrongSize = SuperDropList(offer: SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: 2, folders: 0, size: 11, top: 2, items: [.init(name: "a"), .init(name: "b")]))
        #expect(wrongSize.add(part: 0, entries: list, last: true) == .notAsOffered)
        var wrongNames = SuperDropList(offer: SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: 2, folders: 0, size: 10, top: 2, items: [.init(name: "a"), .init(name: "c")]))
        #expect(wrongNames.add(part: 0, entries: list, last: true) == .notAsOffered)
    }

    @Test func partsMustComeInOrderAndOnlyUntilTheLast() {
        let list = [SuperDropEntry(path: "a", size: 1), SuperDropEntry(path: "b", size: 1)]
        var accumulator = SuperDropList(offer: offer(for: list))
        #expect(accumulator.add(part: 0, entries: [list[0]], last: false) == nil)
        #expect(accumulator.add(part: 2, entries: [list[1]], last: true) == .outOfOrder)
        var again = SuperDropList(offer: offer(for: list))
        #expect(again.add(part: 0, entries: list, last: true) == nil)
        #expect(again.add(part: 1, entries: [], last: true) == .outOfOrder)
    }

    @Test func theCapsHold() {
        var many = SuperDropList(offer: SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: 1, folders: 0, size: 0, top: 1, items: [.init(name: "a")]))
        // 129 levels
        let deep = (0..<129).map { "d\($0)" }.joined(separator: "/")
        #expect(many.add(part: 0, entries: [.init(path: deep, size: 0)], last: true) == .tooDeep)
        // a path of exactly 128 levels is fine when its parents exist
        var parents: [SuperDropEntry] = []
        var path = ""
        for level in 0..<128 {
            path += (level == 0 ? "" : "/") + "d"
            parents.append(.init(path: path, isFolder: true))
        }
        var deepList = SuperDropList(offer: offer(for: parents))
        #expect(deepList.add(part: 0, entries: parents, last: true) == nil)
        // the entry cap
        #expect(SuperDropPaths.maxEntries == 1_000_000)
        #expect(SuperDropPaths.maxPathBytes == 1024)
        #expect(SuperDropPaths.maxDepth == 128)
    }

    @Test func aSecondListAfterCompleteIsRefused() {
        let list = [SuperDropEntry(path: "a", size: 1)]
        var accumulator = SuperDropList(offer: offer(for: list))
        #expect(accumulator.add(part: 0, entries: list, last: true) == nil)
        #expect(accumulator.add(part: 1, entries: list, last: true) != nil)
    }
}

/// A scratch folder per test.
private final class Scratch {
    let url: URL
    init() throws {
        url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nb4-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func dir(_ path: String) throws { try FileManager.default.createDirectory(at: url.appendingPathComponent(path), withIntermediateDirectories: true) }
    func file(_ path: String, _ bytes: Int = 3) throws {
        try Data(repeating: 0x61, count: bytes).write(to: url.appendingPathComponent(path))
    }
    func path(_ path: String) -> URL { url.appendingPathComponent(path) }
}

@Suite("NB4 · the walk of a selection")
struct NB4_SuperDropWalkerTests {
    @Test func aFolderIsWalkedWithFoldersBeforeWhatTheyHold() throws {
        let s = try Scratch()
        try s.dir("Photos/2026/jan")
        try s.file("Photos/2026/jan/a.jpg", 10)
        try s.file("Photos/b.jpg", 5)
        try s.file("Photos/.hidden", 1)
        let manifest = try SuperDropWalker.walk([s.path("Photos")])
        #expect(manifest.tops.map(\.wireName) == ["Photos"])
        #expect(manifest.folderCount == 3 && manifest.fileCount == 3 && manifest.size == 16)
        // a folder always appears before its children, and the order is the same every time
        var seen = Set<String>()
        for entry in manifest.entries {
            if let slash = entry.path.lastIndex(of: "/") { #expect(seen.contains(String(entry.path[..<slash])), "\(entry.path)") }
            seen.insert(entry.path)
        }
        let again = try SuperDropWalker.walk([s.path("Photos")])
        #expect(again.entries == manifest.entries)
        #expect(manifest.sourcePath(ofEntry: manifest.entries.firstIndex { $0.path == "Photos/2026/jan/a.jpg" }!) == s.path("Photos/2026/jan/a.jpg").standardizedFileURL.path)
    }

    @Test func linksAreNotFollowedNorSentButCounted() throws {
        let s = try Scratch()
        try s.dir("Docs")
        try s.file("Docs/real.txt", 4)
        try FileManager.default.createSymbolicLink(at: s.path("Docs/link.txt"), withDestinationURL: s.path("Docs/real.txt"))
        try FileManager.default.createSymbolicLink(at: s.path("Docs/loop"), withDestinationURL: s.path("Docs"))
        try FileManager.default.createSymbolicLink(at: s.path("top-link"), withDestinationURL: s.path("Docs"))
        let manifest = try SuperDropWalker.walk([s.path("Docs"), s.path("top-link")])
        #expect(manifest.links == 3)
        #expect(manifest.entries.map(\.path) == ["Docs", "Docs/real.txt"])
        #expect(manifest.offer().links == 3)
    }

    @Test func onlyLinksIsNothingToSend() throws {
        let s = try Scratch()
        try s.file("a.txt")
        try FileManager.default.createSymbolicLink(at: s.path("l"), withDestinationURL: s.path("a.txt"))
        #expect(throws: SuperDropWalkFailure.nothingToSend) { try SuperDropWalker.walk([s.path("l")]) }
        #expect(throws: SuperDropWalkFailure.nothingToSend) { try SuperDropWalker.walk([]) }
    }

    @Test func topLevelNamesAreNumberedWhenTwoItemsShareOne() throws {
        let s = try Scratch()
        try s.dir("one")
        try s.dir("two")
        try s.file("one/notes.txt")
        try s.file("two/notes.txt")
        try s.dir("one/Photos")
        try s.dir("two/Photos")
        let manifest = try SuperDropWalker.walk([s.path("one/notes.txt"), s.path("two/notes.txt"), s.path("one/Photos"), s.path("two/Photos")])
        #expect(manifest.tops.map(\.wireName) == ["notes.txt", "notes 2.txt", "Photos", "Photos 2"])
        let offer = manifest.offer()
        #expect(offer.top == 4 && offer.items.map(\.name) == ["notes.txt", "notes 2.txt", "Photos", "Photos 2"])
        #expect(offer.items.map(\.isFolder) == [false, false, true, true])
    }

    @Test func aPackageIsAFolderOfItsFiles() throws {
        let s = try Scratch()
        try s.dir("Thing.app/Contents/MacOS")
        try s.file("Thing.app/Contents/Info.plist", 7)
        try s.file("Thing.app/Contents/MacOS/Thing", 9)
        let manifest = try SuperDropWalker.walk([s.path("Thing.app")])
        #expect(manifest.fileCount == 2 && manifest.folderCount == 3 && manifest.size == 16)
    }

    @Test func aWalkCanBeCancelled() throws {
        let s = try Scratch()
        try s.dir("big")
        for i in 0..<50 { try s.file("big/f\(i)", 1) }
        #expect(throws: SuperDropWalkFailure.cancelled) { try SuperDropWalker.walk([s.path("big")], isCancelled: { true }) }
    }

    @Test func aNestedNameOf250BytesIsSentAsItIs() throws {
        let s = try Scratch()
        try s.dir("d")
        let long = String(repeating: "x", count: 250)
        try s.file("d/\(long)")
        let manifest = try SuperDropWalker.walk([s.path("d")])
        #expect(manifest.entries.map(\.path) == ["d", "d/\(long)"])
    }

    @Test func twoNamesThatAreOneOnTheOtherSideAreSentAsTheyAre() throws {
        let s = try Scratch()
        try s.dir("d")
        // two names a Mac holds apart and Windows makes one (`?` becomes `_`). (Straße / Strasse would not do here: this APFS already holds them as ONE file.)
        try s.file("d/a?b.txt")
        try s.file("d/a_b.txt")
        // the sender does not judge: both go, under their own names
        let manifest = try SuperDropWalker.walk([s.path("d")])
        #expect(manifest.fileCount == 2)
        #expect(Set(manifest.entries.map(\.path)) == ["d", "d/a?b.txt", "d/a_b.txt"])
        let all = manifest.entries.map { SuperDropEntry(path: $0.path, size: $0.size, isFolder: $0.isFolder) }
        // a Mac writes both as they are; a Windows computer numbers the second one and counts it as changed (the `?` too)
        var mac = SuperDropList(offer: manifest.offer(), rules: .mac)
        #expect(mac.add(part: 0, entries: all, last: true) == nil)
        #expect(Set(mac.entries.map(\.path)) == ["d", "d/a?b.txt", "d/a_b.txt"] && mac.changedCount == 0)
        var windows = SuperDropList(offer: manifest.offer(), rules: .windows)
        #expect(windows.add(part: 0, entries: all, last: true) == nil)
        #expect(Set(windows.entries.map(\.path)) == ["d", "d/a_b.txt", "d/a_b 2.txt"])
        #expect(windows.changedCount == 2)
    }

    @Test func theListTheWalkMakesIsExactlyWhatTheReceiverAccepts() throws {
        let s = try Scratch()
        try s.dir("A/b/c")
        try s.file("A/b/c/x.bin", 100)
        try s.file("A/y.txt", 0)
        try s.file("note.md", 5)
        let manifest = try SuperDropWalker.walk([s.path("A"), s.path("note.md")])
        let offer = manifest.offer()
        var list = SuperDropList(offer: offer)
        for message in manifest.parts(id: offer.id) {
            guard case .list(_, let part, let entries, let last) = message else { Issue.record("not a list"); return }
            #expect(list.add(part: part, entries: entries, last: last) == nil)
        }
        #expect(list.isComplete && list.fileCount == 3 && list.folderCount == 3 && list.totalSize == 105)
    }

    @Test func aBigListIsCutIntoPartsThatFitTheControlFrame() throws {
        let entries = (0..<5000).map { SuperDropEntry(path: String(repeating: "n", count: 200) + "\($0)", size: 1) }
        let parts = SuperDropManifest.parts(of: entries, id: "0123456789abcdef0123456789abcdef")
        #expect(parts.count > 1)
        var total = 0
        for (index, part) in parts.enumerated() {
            guard case .list(_, let number, let list, let last) = part else { Issue.record("not a list"); return }
            #expect(number == index && last == (index == parts.count - 1))
            total += list.count
            let frame = SuperDropMessages.frame(part)
            #expect(frame.count <= 4 + 1 + 65_536, "part \(index) is \(frame.count) bytes")
        }
        #expect(total == 5000)
    }
}

@Suite("NB4 · the tree the receiver writes")
struct NB4_SuperDropTreeWriterTests {
    @Test func writesFoldersAndFilesInsideTheRootOnly() throws {
        let s = try Scratch()
        try s.dir("root")
        let writer = try SuperDropTreeWriter(root: s.path("root"))
        try writer.makeFolder(["Photos"])
        try writer.makeFolder(["Photos", "2026"])
        try writer.beginFile(["Photos", "2026", "a.jpg"])
        try writer.write(Data("abc".utf8))
        try writer.write(Data("def".utf8))
        writer.finishFile()
        try writer.beginFile(["empty.txt"])
        writer.finishFile()
        writer.close()
        #expect(try String(contentsOf: s.path("root/Photos/2026/a.jpg"), encoding: .utf8) == "abcdef")
        #expect(try Data(contentsOf: s.path("root/empty.txt")).isEmpty)
        #expect(SuperDropQuarantine.attribute(of: s.path("root/Photos/2026/a.jpg"))?.hasPrefix("00") == true)
    }

    @Test func neverReplacesAndNeverFollowsALink() throws {
        let s = try Scratch()
        try s.dir("root")
        try s.dir("outside")
        try FileManager.default.createSymbolicLink(at: s.path("root/escape"), withDestinationURL: s.path("outside"))
        let writer = try SuperDropTreeWriter(root: s.path("root"))
        // a file under a link that points out of the tree
        #expect(throws: (any Error).self) { try writer.beginFile(["escape", "evil.txt"]) }
        #expect(!FileManager.default.fileExists(atPath: s.path("outside/evil.txt").path))
        // a name that is taken
        try writer.beginFile(["a.txt"])
        writer.finishFile()
        #expect(throws: (any Error).self) { try writer.beginFile(["a.txt"]) }
        #expect(throws: (any Error).self) { try writer.makeFolder(["a.txt"]) }
        writer.close()
    }
}

@Suite("NB4 · review: holes found by reading")
struct NB4_SuperDropReviewTests {
    /// Closing the writer twice (an explicit close, then `deinit`) must not close a descriptor number the system has handed out again.
    @Test func theWriterClosesItsRootOnce() throws {
        let s = try Scratch()
        try s.dir("root")
        let writer = try SuperDropTreeWriter(root: s.path("root"))
        writer.close()
        // the number the writer gave back is the lowest free one: the next open takes it
        let other = open(s.path("root").path, O_RDONLY)
        defer { Darwin.close(other) }
        writer.close()
        #expect(fcntl(other, F_GETFD) >= 0, "a second close() closed somebody else's descriptor")
        #expect(throws: (any Error).self) { try writer.makeFolder(["late"]) }
    }

    /// The person said yes and the sender then stands still before the end of the list: the 60 s clock ends it (it used to wait for ever).
    @Test func aListThatNeverEndsAfterAcceptIsEnded() {
        var m = SuperDropReceiveMachine(helloName: "Me", os: "mac", freeBytes: nil)
        let id = "0123456789abcdef0123456789abcdef"
        _ = m.handle(.start)
        _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        _ = m.handle(.received(.offer(SuperDropOffer(id: id, count: 2, folders: 0, size: 10, top: 2, items: [.init(name: "a"), .init(name: "b")]))))
        _ = m.handle(.userAccepted)
        #expect(m.isAcceptPending)
        _ = m.handle(.received(.list(id: id, part: 0, entries: [.init(path: "a", size: 4)], last: false)))
        #expect(m.handle(.idleTimeout) == [.send(.error(code: "internal", id: id)), .finish(.failed(.timedOut))])
    }

    @Test func aTreeDeeperThanTheWireAllowsIsRefusedByTheWalkNotRunOutOfStack() throws {
        let s = try Scratch()
        var path = "top"
        for _ in 0..<(SuperDropPaths.maxDepth + 5) { path += "/d" }
        try s.dir(path)
        #expect(throws: (any Error).self) { try SuperDropWalker.walk([s.path("top")]) }
    }

    @Test func aMemberNamedTwiceInsideAnEntryRefusesTheMessage() {
        let json = #"{"t":"list","id":"0123456789abcdef0123456789abcdef","part":0,"entries":[{"p":"a.txt","p":"../x","s":1}],"last":true}"#
        #expect(SuperDropMessages.decode(Data(json.utf8)) == .failure(.invalid("duplicate member")))
    }

    @Test func theComponentsOfAnEntryAreItsCleanedPath() throws {
        let list = [SuperDropEntry(path: "A", isFolder: true), SuperDropEntry(path: "A/b", isFolder: true), SuperDropEntry(path: "A/b/c d.txt", size: 1)]
        var accumulator = SuperDropList(offer: offer(for: list))
        #expect(accumulator.add(part: 0, entries: list, last: true) == nil)
        #expect(accumulator.entries.map(\.components) == [["A"], ["A", "b"], ["A", "b", "c d.txt"]])
        #expect(accumulator.entries.map(\.isTopLevel) == [true, false, false])
    }
}

@Suite("NB4 · one transfer of many items over the real line (loopback)", .serialized)
struct NB4_SuperDropSessionTests {
    /// A tree of `folders` folders with `files` small files in total, nested three deep. Returns the top folder.
    private func makeTree(_ h: SessionHarness, name: String, files: Int) throws -> URL {
        let root = h.source.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<files {
            let dir = root.appendingPathComponent("g\(i % 5)/s\(i % 7)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("file number \(i) of \(name)".utf8).write(to: dir.appendingPathComponent("f\(i).txt"))
        }
        // a few bigger ones
        for i in 0..<3 {
            var data = Data(count: 400_000 + i * 1000)
            for index in stride(from: 0, to: data.count, by: 997) { data[index] = UInt8(truncatingIfNeeded: index / 3 + i) }
            try data.write(to: root.appendingPathComponent("big\(i).bin"))
        }
        return root
    }

    private func digestTree(_ root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let base = root.standardizedFileURL.path
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])!
        for case let url as URL in enumerator {
            let relative = String(url.standardizedFileURL.path.dropFirst(base.count))
            if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                result[relative] = "dir"
            } else {
                result[relative] = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            }
        }
        return result
    }

    @Test func aNestedFolderOfManyFilesArrivesIdenticalAfterOneQuestion() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let tree = try makeTree(h, name: "Photos", files: 300)
        let (sender, log) = try h.sender(forAll: [tree])
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        let offer = h.questions.all[0].offer
        #expect(offer.count == 303 && offer.top == 1 && offer.itemCount == 303 + 1 + 5 + 35)
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.visibleNames.isEmpty)  // nothing under a real name before the answer
        h.sessions.all[0].accept()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 30))
        #expect(log.end.get == .done)
        #expect(h.receiverEnds.all == [.done])
        #expect(h.allNames == ["Photos"])
        #expect(try digestTree(h.downloads.appendingPathComponent("Photos")) == digestTree(tree))
        #expect(h.savedFiles.all.first?.map(\.lastPathComponent) == ["Photos"])
    }

    @Test func severalItemsEachLandUnderTheirOwnNameAndATakenNameIsNumbered() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let tree = try makeTree(h, name: "Photos", files: 10)
        let file = try h.makeFile("notes.txt", bytes: 2000)
        try FileManager.default.createDirectory(at: h.downloads.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: h.downloads.appendingPathComponent("notes.txt"))
        let (sender, log) = try h.sender(forAll: [tree, file])
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 30))
        #expect(log.end.get == .done)
        #expect(h.visibleNames == ["Photos", "Photos 2", "notes 2.txt", "notes.txt"])
        #expect(try String(contentsOf: h.downloads.appendingPathComponent("notes.txt"), encoding: .utf8) == "mine")
        #expect(try digestTree(h.downloads.appendingPathComponent("Photos 2")) == digestTree(tree))
        #expect(h.savedFiles.all.first?.map(\.lastPathComponent) == ["Photos 2", "notes 2.txt"])
    }

    @Test func declineWritesNothing() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let tree = try makeTree(h, name: "Photos", files: 20)
        let (sender, log) = try h.sender(forAll: [tree])
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].decline()
        #expect(await h.until { log.end.get != nil })
        #expect(log.end.get == .declined)
        #expect(h.allNames.isEmpty)
    }

    @Test func aCancelHalfWayFromEitherSideLeavesNothingAnywhere() async throws {
        for senderCancels in [true, false] {
            let h = try await SessionHarness()
            defer { h.stop() }
            let tree = try makeTree(h, name: "Photos", files: 40)
            let (sender, log) = try h.sender(forAll: [tree], pieceBytes: 50_000, throttle: 15)
            sender.start()
            #expect(await h.until { h.questions.count == 1 })
            h.sessions.all[0].accept()
            #expect(await h.until({ h.receivedBytes.get > 200_000 }, seconds: 20))
            if senderCancels { sender.cancel() } else { h.sessions.all[0].cancel() }
            #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
            #expect(log.end.get == (senderCancels ? .cancelledByUser : .cancelledByPeer))
            #expect(h.receiverEnds.all == [senderCancels ? .cancelledByPeer : .cancelledByUser])
            #expect(h.allNames == [], "sender cancels: \(senderCancels)")
        }
    }

    @Test func aWrongFileChecksumEndsTheWholeTransferAndNothingStays() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let tree = try makeTree(h, name: "Photos", files: 5)
        let (sender, log) = try h.sender(forAll: [tree])
        // the content of a small file changes (same length) after the walk: the sender hashes what it sends, so the
        // receiver still sees a matching hash; a change of LENGTH is what the check catches
        let victim = tree.appendingPathComponent("big0.bin")
        try Data(count: 10).write(to: victim)
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        #expect(log.end.get != .done)
        #expect(h.allNames == [])
    }

    /// The hash itself, not the size: the file has the right length and a SHA-256 that is not its own.
    @Test func aWrongHashOfARightSizedFileEndsEverythingAndNothingStays() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let tree = try makeTree(h, name: "Photos", files: 5)
        let (sender, log) = try h.sender(forAll: [tree])
        sender.lieAboutDigest = true
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 20))
        #expect(h.receiverEnds.all == [.failed(.checksum)])
        #expect(log.end.get != .done)
        #expect(h.allNames == [])
    }

    @Test func aHostileListIsRefusedBeforeAByteIsWritten() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        // a sender that lies: an entry going up and out of the folder
        let tree = try makeTree(h, name: "Photos", files: 2)
        let manifest = try SuperDropWalker.walk([tree])
        var hostile = manifest
        hostile.entries[1].path = "../../evil.txt"
        let offer = hostile.offer()
        let session = SuperDropSenderSession(
            manifest: hostile, offer: offer, peer: h.receiverID,
            endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: h.port)!), tls: h.senderTLS, helloName: "Sender", os: "mac")
        let end = Box<SuperDropOutcome?>(nil)
        session.onEnd = { end.set($0) }
        session.start()
        #expect(await h.until({ end.get != nil && h.receiverEnds.count == 1 }, seconds: 10))
        #expect(h.receiverEnds.all == [.failed(.protocolViolation)])
        #expect(h.allNames == [])
        #expect(!FileManager.default.fileExists(atPath: h.folder.appendingPathComponent("evil.txt").path))
        #expect(!FileManager.default.fileExists(atPath: h.downloads.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    }
}

@Suite("NB4 · words and speed")
struct NB4_SuperDropWordsTests {
    private func offer(count: Int, folders: Int, top: Int, names: [String], size: Int64 = 1_000_000) -> SuperDropOffer {
        SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: count, folders: folders, size: size, top: top, items: names.map { .init(name: $0) })
    }

    @Test func theQuestionNamesWhatIsComing() {
        let one = SuperDropOffer(id: "0123456789abcdef0123456789abcdef", name: "Report.pdf", size: 10)
        #expect(SuperDropOfferText.question(sender: "Anna", offer: one) == "“Anna” wants to send you a file")
        #expect(SuperDropOfferText.detail(one).contains("Report.pdf"))
        let many = offer(count: 1000, folders: 0, top: 1, names: ["Photos"])
        let text = SuperDropOfferText.question(sender: "Anna", offer: many)
        #expect(text.contains("Anna"))
        #expect(text.contains("1") && text.contains("000"), "\(text)")
        #expect(SuperDropOfferText.label(many) == "Photos")
        #expect(SuperDropOfferText.label(offer(count: 5, folders: 0, top: 3, names: ["a", "b", "c"])) != "a")
    }

    @Test func theLineOfATransferHasSpeedAndTimeLeft() {
        let snapshot = TransferTracker.Snapshot(bytesDone: 1_200_000_000, bytesTotal: 4_800_000_000, filesDone: 10, filesTotal: 100)
        let speed = TransferText.speed(bytesPerSecond: 12_000_000)
        #expect(speed?.hasSuffix("/s") == true)
        let text = TransferText.progressLine(snapshot, kind: .receive, timeLeft: "about 5 min left", speed: speed)
        #expect(text.contains("of") && text.contains("/s") && text.contains("5 min"), "\(text)")
        #expect(TransferText.progressLine(snapshot, kind: .receive, timeLeft: nil, speed: nil).contains("/s") == false)
        #expect(TransferText.speed(bytesPerSecond: 0) == nil)
    }
}

@Suite("NB4 · the gate and the speed of many small files", .serialized)
struct NB4_SuperDropGateAndSpeedTests {
    @Test func aSenderMayAskAgainOnceItsFirstTransferIsAccepted() {
        let gate = IncomingGate()
        let peer = SuperDropID.make(publicKeyX963: P256.Signing.PrivateKey().publicKey.x963Representation)!
        let first = NSObject(), second = NSObject()
        #expect(gate.enter() && gate.enter())
        #expect(gate.ask(peer, key: ObjectIdentifier(first)))
        #expect(!gate.ask(peer, key: ObjectIdentifier(second)), "one question at a time per sender")
        gate.answered(peer: peer, key: ObjectIdentifier(second))  // somebody else's answer changes nothing
        #expect(!gate.ask(peer, key: ObjectIdentifier(second)))
        gate.answered(peer: peer, key: ObjectIdentifier(first))
        #expect(gate.ask(peer, key: ObjectIdentifier(second)))
        #expect(gate.live == 2)  // the lines are still open: the limit of four connections counts them
        gate.leave(peer: peer, key: ObjectIdentifier(first))
        gate.leave(peer: peer, key: ObjectIdentifier(second))
        #expect(gate.live == 0)
    }

    /// The measurement the rule book asks for (§9.3 rule 6): 10,000 small files against one file of the same total, over loopback, each accepted at once.
    @Test func tenThousandSmallFilesAgainstOneBigFileOfTheSameTotal() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let count = 10_000, each = 2048
        let root = h.source.appendingPathComponent("Small")
        for g in 0..<100 {
            let dir = root.appendingPathComponent("g\(g)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<100 {
                var data = Data(count: each)
                data[0] = UInt8(g); data[1] = UInt8(i)
                try data.write(to: dir.appendingPathComponent("f\(i).bin"))
            }
        }
        let big = try h.makeFile("Big.bin", bytes: count * each)

        func run(_ selection: [URL], pieceBytes: Int) async throws -> Double {
            let before = h.questions.count
            let (sender, log) = try h.sender(forAll: selection, pieceBytes: pieceBytes)
            let started = Date()
            sender.start()
            #expect(await h.until { h.questions.count == before + 1 })
            h.sessions.all[before].accept()
            #expect(await h.until({ log.end.get != nil }, seconds: 120))
            #expect(log.end.get == .done)
            return Date().timeIntervalSince(started)
        }
        let small = try await run([root], pieceBytes: 1 << 20)
        let large = try await run([big], pieceBytes: 1 << 20)
        let line = String(format: "NB4 MEASURE: 10,000 files x 2 KiB = %.1f MB over loopback (debug build): %.2f s as 10,000 files, %.2f s as one file (%.1fx)",
                          Double(count * each) / 1e6, small, large, small / max(large, 0.001))
        print(line)
        // not a promise of speed, a guard against a per-file stall (a round trip per file would be seconds per thousand)
        #expect(small < 60)
    }
}
