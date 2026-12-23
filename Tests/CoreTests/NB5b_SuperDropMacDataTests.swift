import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

// MARK: helpers

private func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) }

private func listMessage(_ entries: [[String: Any]], last: Bool = true) -> Data {
    json(["t": "list", "id": "0123456789abcdef0123456789abcdef", "part": 0, "entries": entries, "last": last])
}

/// Run a list through the real decoder and the receiver's list check; nil = accepted, else a hint.
private func check(_ raw: [[String: Any]], rules: SuperDropNameRules = .mac) -> (accepted: SuperDropList?, why: String?) {
    guard case .success(.list(_, _, let entries, _)) = SuperDropMessages.decode(listMessage(raw)) else { return (nil, "the message was refused") }
    var files = 0, folders = 0, tops = 0
    var size: Int64 = 0
    var items: [SuperDropOfferItem] = []
    for entry in entries {
        if entry.isFolder { folders += 1 } else if !entry.isLink { files += 1; size += entry.streamSize }
        if !entry.path.contains("/") {
            tops += 1
            if items.count < SuperDropOffer.maxItems { items.append(.init(name: entry.path, isFolder: entry.isFolder)) }
        }
    }
    let offer = SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: files, folders: folders, size: size, top: tops, items: items)
    var list = SuperDropList(offer: offer, rules: rules)
    if let refusal = list.add(part: 0, entries: entries, last: true) { return (nil, "\(refusal)") }
    return (list, nil)
}

private func samples() throws -> [String: Any] { try FrameSamples.load("macdata.json") }

private func b64(_ data: Data) -> String { data.base64EncodedString() }

/// A scratch folder that can always be removed (a locked item is unlocked first).
private final class Place {
    let url: URL
    init() throws {
        url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nb5b-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit {
        unlockAll(url)
        try? FileManager.default.removeItem(at: url)
    }
    func path(_ relative: String) -> URL { url.appendingPathComponent(relative) }
    func dir(_ relative: String) throws { try FileManager.default.createDirectory(at: path(relative), withIntermediateDirectories: true) }
    @discardableResult func file(_ relative: String, _ text: String = "abc") throws -> URL {
        let target = path(relative)
        try Data(text.utf8).write(to: target)
        return target
    }
    func link(_ relative: String, to target: String) throws {
        if symlink(target, path(relative).path) != 0 { throw POSIXError(.EEXIST) }
    }
}

private func unlockAll(_ url: URL) {
    guard let walk = FileManager.default.enumerator(atPath: url.path) else { return }
    lchflags(url.path, 0)
    for case let name as String in walk { lchflags(url.appendingPathComponent(name).path, 0) }
}

private func setXattr(_ path: String, _ name: String, _ value: Data) {
    _ = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }
}

private func getXattr(_ path: String, _ name: String) -> Data? {
    let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
    guard size >= 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard getxattr(path, name, &buffer, size, 0, XATTR_NOFOLLOW) == size else { return nil }
    return Data(buffer)
}

private func setCreated(_ path: String, milliseconds: Int64) {
    var stamp = SuperDropMacTime.timespec(milliseconds: milliseconds)
    var wanted = attrlist()
    wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    wanted.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
    _ = setattrlist(path, &wanted, &stamp, MemoryLayout<timespec>.size, UInt32(FSOPT_NOFOLLOW))
}

private func setModified(_ path: String, milliseconds: Int64) {
    var stamp = SuperDropMacTime.timespec(milliseconds: milliseconds)
    var times = [stamp, stamp]
    _ = utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
    _ = stamp
}

private func stat(_ path: String) -> Darwin.stat {
    var info = Darwin.stat()
    lstat(path, &info)
    return info
}

private func created(_ path: String) -> Int64 { SuperDropMacTime.milliseconds(stat(path).st_birthtimespec) }
private func modified(_ path: String) -> Int64 { SuperDropMacTime.milliseconds(stat(path).st_mtimespec) }

private func tagsValue(_ names: [String]) -> Data {
    try! PropertyListSerialization.data(fromPropertyList: names, format: .binary, options: 0)
}

// MARK: the samples

@Suite("NB5b · the samples both apps run (macdata.json)")
struct NB5b_SamplesTests {
    @Test func theLinkRuleGivesTheVerdictOfEverySample() throws {
        for item in try #require(samples()["linkRule"] as? [[String: Any]]) {
            let name = item["name"] as! String
            let path = (item["path"] as! String).split(separator: "/").map(String.init)
            var table = item["links"] as! [String: String]
            table[item["path"] as! String] = item["target"] as? String  // the table of a transfer holds the link under test too
            let links = table.reduce(into: [String: String]()) { $0[SuperDropLinkRules.key(of: $1.key.split(separator: "/").map(String.init))] = $1.value }
            let target = item["target"] as! String
            let verdict = SuperDropLinkRules.isWellFormed(target: target) && SuperDropLinkRules.isSafe(path: path, target: target, links: links)
            #expect(verdict == (item["safe"] as! Bool), "\(name)")
        }
    }

    @Test func theGoodListsAreAcceptedAndCountedAsTheSamplesSay() throws {
        let lists = try #require((samples()["lists"] as? [String: Any])?["ok"] as? [[String: Any]])
        for item in lists {
            let name = item["name"] as! String
            let result = check(item["entries"] as! [[String: Any]])
            #expect(result.why == nil, "\(name): \(result.why ?? "")")
            guard let list = result.accepted else { continue }
            #expect(list.linkCount == (item["links"] as! Int), "\(name)")
            #expect(list.entries.filter(\.isFile).count == (item["files"] as! Int), "\(name)")
            #expect(list.entries.filter(\.isFolder).count == (item["folders"] as! Int), "\(name)")
            if let size = item["size"] as? Int { #expect(list.totalSize == Int64(size), "\(name): the big attributes count in the size") }
        }
    }

    @Test func theBadListsAreRefusedWholeBeforeAnythingIsWritten() throws {
        let lists = try #require((samples()["lists"] as? [String: Any])?["refused"] as? [[String: Any]])
        for item in lists {
            let name = item["name"] as! String
            let result = check(item["entries"] as! [[String: Any]])
            #expect(result.accepted == nil, "\(name) was accepted")
            #expect(result.why != nil, "\(name)")
        }
    }

    @Test func macDataIsReadAsTheSamplesSayAndWrittenBack() throws {
        let doc = try #require(samples()["macdata"] as? [String: Any])
        for item in try #require(doc["ok"] as? [[String: Any]]) {
            let name = item["name"] as! String
            let mac = try #require(SuperDropMacCodec.decode(item["m"] as! [String: Any], isFolder: false, isLink: false), "\(name)")
            let expected = item["decoded"] as! [String: Any]
            #expect(mac.created == (expected["created"] as? NSNumber)?.int64Value, "\(name)")
            #expect(mac.modified == (expected["modified"] as? NSNumber)?.int64Value, "\(name)")
            #expect(mac.mode == (expected["mode"] as? Int), "\(name)")
            #expect(mac.flags == (expected["flags"] as? Int ?? 0), "\(name)")
            #expect(mac.macName == (expected["macName"] as? String), "\(name)")
            let attributes = (expected["attributes"] as? [String: String]) ?? [:]
            #expect(Dictionary(uniqueKeysWithValues: mac.attributes.map { ($0.name, b64($0.value)) }) == attributes, "\(name)")
            let big = (expected["big"] as? [[String: Any]]) ?? []
            #expect(mac.big.map { [$0.name, "\($0.size)"] } == big.map { [$0["n"] as! String, "\($0["s"] as! Int)"] }, "\(name)")
            // writing it and reading it again gives the same thing
            let text = SuperDropMacCodec.json(mac)
            let again = try #require(SuperDropMacCodec.decode(try JSONSerialization.jsonObject(with: Data(text.utf8)), isFolder: false, isLink: false), "\(name)")
            #expect(again == mac, "\(name): \(text)")
        }
        for item in try #require(doc["refused"] as? [[String: Any]]) {
            let name = item["name"] as! String
            #expect(SuperDropMacCodec.decode(item["m"] as! [String: Any], isFolder: false, isLink: false) == nil, "\(name)")
        }
    }

    @Test func theDenyListIsExactlyTheSamples() throws {
        let doc = try #require(samples()["names"] as? [String: Any])
        for name in doc["denied"] as! [String] { #expect(SuperDropMacRules.isDenied(name), "\(name)") }
        for name in doc["kept"] as! [String] {
            #expect(!SuperDropMacRules.isDenied(name), "\(name)")
            #expect(SuperDropMacRules.isValidName(name), "\(name)")
        }
        for name in doc["invalid"] as! [String] { #expect(!SuperDropMacRules.isValidName(name), "\(name.debugDescription)") }
    }

    @Test func aMacReceiverWritesTheModesOfTheSamplesAndNeverMore() throws {
        for item in try #require(samples()["modes"] as? [[String: Any]]) {
            let sent = item["sent"] as? Int
            let folder = item["folder"] as! Bool
            let written = SuperDropMacRules.safeMode(sent, isFolder: folder)
            #expect(Int(written) == (item["written"] as! Int), "\(String(describing: sent)) folder=\(folder): \(String(written, radix: 8))")
            #expect(written & 0o7022 == 0, "no s/t bit, no group or other write")
        }
    }

    @Test func theStreamOfTheWindowsAppIsReadAndWritten() throws {
        let doc = try #require(samples()["stream"] as? [String: Any])
        for item in try #require(doc["ok"] as? [[String: Any]]) {
            let name = item["name"] as! String
            let stream = try #require(SuperDropMacStream.decode(Data((item["text"] as! String).utf8)), "\(name)")
            let expected = item["decoded"] as! [String: Any]
            #expect(stream.mac.created == (expected["created"] as? NSNumber)?.int64Value, "\(name)")
            #expect(stream.mac.modified == (expected["modified"] as? NSNumber)?.int64Value, "\(name)")
            #expect(stream.mac.mode == (expected["mode"] as? Int), "\(name)")
            #expect(stream.link == (expected["link"] as? String), "\(name)")
            #expect(Dictionary(uniqueKeysWithValues: stream.mac.attributes.map { ($0.name, b64($0.value)) }) == ((expected["attributes"] as? [String: String]) ?? [:]), "\(name)")
            #expect(stream.mac.macName == (expected["macName"] as? String), "\(name)")
            #expect(SuperDropMacStream.decode(stream.encode()) == stream, "\(name): written and read again")
        }
        for item in try #require(doc["refused"] as? [[String: Any]]) {
            #expect(SuperDropMacStream.decode(Data((item["text"] as! String).utf8)) == nil, "\(item["name"] as! String)")
        }
    }
}

// MARK: limits and the list

@Suite("NB5b · limits and the hostile list")
struct NB5b_LimitsTests {
    @Test func theTotalsOfAWholeTransferAreCapped() {
        // 9 files, each with 120 MiB of big attributes: over the transfer's 1 GiB
        var entries: [[String: Any]] = []
        for index in 0..<9 {
            entries.append(["p": "f\(index)", "s": 1, "m": ["x": [["n": "a", "s": 60 * 1024 * 1024], ["n": "b", "s": 60 * 1024 * 1024]]]])
        }
        #expect(check(entries).accepted == nil)
        #expect(check(Array(entries.prefix(8))).accepted != nil, "8 x 120 MiB is 960 MiB: under the cap")
    }

    @Test func smallAttributesOfAWholeTransferAreCapped() {
        var entries: [[String: Any]] = []
        let value = b64(Data(count: 2000))
        // 16 KiB of inline data per entry (8 x 2000 B): 4,200 entries pass 64 MiB
        for index in 0..<4200 {
            entries.append(["p": "f\(index)", "s": 0, "m": ["a": Dictionary(uniqueKeysWithValues: (0..<8).map { ("n\($0)", value) })]])
        }
        var parts = 0
        var offer = SuperDropOffer(id: "0123456789abcdef0123456789abcdef", count: 4200, folders: 0, size: 0, top: 4200, items: [])
        offer.items = (0..<SuperDropOffer.maxItems).map { .init(name: "f\($0)") }
        var list = SuperDropList(offer: offer)
        var refusal: SuperDropPaths.Refusal?
        for chunk in stride(from: 0, to: entries.count, by: 3) {
            guard case .success(.list(_, _, let decoded, _)) = SuperDropMessages.decode(listMessage(Array(entries[chunk..<min(chunk + 3, entries.count)]))) else { break }
            parts += 1
            if let found = list.add(part: parts - 1, entries: decoded, last: chunk + 3 >= entries.count) { refusal = found; break }
        }
        #expect(refusal == .badMacData)
    }

    /// The link rule runs on the names the writer makes, not on the ones the sender wrote: `T.` becomes `T` on Windows, so `T/..` runs through that link.
    @Test func theLinkRuleSeesTheNamesTheWriterMakes() {
        let entries: [[String: Any]] = [
            ["p": "top", "d": true], ["p": "top/T.", "l": "."], ["p": "top/evil", "l": "T/.."],
        ]
        // Windows writes `T` for `T.`: `T` is the link to `.` (the item itself), and `T/..` is the folder above the item
        #expect(check(entries, rules: .windows).accepted == nil, "run on the sender's names it was accepted, and Windows' own `T` link led out")
        // a Mac keeps `T.`: `T` is a plain name that does not exist, so `T/..` stays in the item
        #expect(check(entries, rules: .mac).accepted != nil)
    }

    @Test func aTrueNameIsOnlyRestoredWhenItIsTheNameThePathCarries() throws {
        let ok = check([["p": "d", "d": true], ["p": "d/Icon_", "s": 0, "m": ["n": "Icon\r"]]])
        #expect(ok.accepted?.entries[1].diskComponents == ["d", "Icon\r"])
        #expect(ok.accepted?.entries[1].path == "d/Icon_")
        // a name that does not match what the sender wrote: ignored, the written name stays
        let other = check([["p": "d", "d": true], ["p": "d/Other", "s": 0, "m": ["n": "Icon\r"]]])
        #expect(other.accepted?.entries[1].diskComponents == ["d", "Other"])
        // a Windows receiver keeps the written name
        let windows = check([["p": "d", "d": true], ["p": "d/Icon_", "s": 0, "m": ["n": "Icon\r"]]], rules: .windows)
        #expect(windows.accepted?.entries[1].diskComponents == ["d", "Icon_"])
        // inside a folder whose own name had one
        let nested = check([["p": "A_", "d": true, "m": ["n": "A\r"]], ["p": "A_/x", "s": 1]])
        #expect(nested.accepted == nil || nested.accepted?.entries[1].diskComponents.first == "A_")
    }
}

// MARK: the walk

@Suite("NB5b · what the sender reads and what it counts")
struct NB5b_WalkerTests {
    @Test func linksInsideStayLinksAndTheRestIsCounted() throws {
        let p = try Place()
        try p.dir("Foo.framework/Versions/A")
        try p.file("Foo.framework/Versions/A/Foo", "binary")
        try p.link("Foo.framework/Versions/Current", to: "A")
        try p.link("Foo.framework/Foo", to: "Versions/Current/Foo")
        try p.link("Foo.framework/out", to: "../../elsewhere")
        try p.link("Foo.framework/abs", to: "/etc/hosts")
        try p.link("top-link", to: "Foo.framework")
        let socketPath = p.path("Foo.framework/sock").path
        mkfifo(socketPath, 0o644)
        let manifest = try SuperDropWalker.walk([p.path("Foo.framework"), p.path("top-link")])
        let byPath = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.path, $0) })
        #expect(byPath["Foo.framework/Versions/Current"]?.link == "A")
        #expect(byPath["Foo.framework/Foo"]?.link == "Versions/Current/Foo")
        #expect(byPath["Foo.framework/out"] == nil && byPath["Foo.framework/abs"] == nil && byPath["Foo.framework/sock"] == nil)
        #expect(manifest.links == 4, "out, abs, the pipe and the top-level link are counted")
        #expect(manifest.offer().links == 4)
        #expect(manifest.entries.filter { $0.link != nil }.count == 2)
    }

    @Test func aLinkThroughALinkThatLeavesIsDroppedToo() throws {
        let p = try Place()
        try p.dir("a")
        try p.link("a/out", to: "../..")
        try p.link("a/l", to: "out/x")
        let manifest = try SuperDropWalker.walk([p.path("a")])
        #expect(manifest.entries.map(\.path) == ["a"])
        #expect(manifest.links == 2)
    }

    @Test func aFileCarriesItsMacDataAndAPlainOneCarriesOnlyDates() throws {
        let p = try Place()
        try p.dir("d")
        let plain = try p.file("d/plain.txt")
        let script = try p.file("d/run.sh", "#!/bin/sh\n")
        chmod(script.path, 0o755)
        let tagged = try p.file("d/tagged.txt")
        setXattr(tagged.path, "com.apple.metadata:_kMDItemUserTags", tagsValue(["Red\n6"]))
        setXattr(tagged.path, "com.apple.quarantine", Data("0081;00000000;Safari;".utf8))
        setXattr(tagged.path, "com.apple.provenance", Data(count: 11))
        // the sender's history (rule book §12.5, the privacy decision): where and when it was downloaded, when it was last opened
        setXattr(tagged.path, "com.apple.metadata:kMDItemWhereFroms", tagsValue(["https://example.invalid/private?account=1"]))
        setXattr(tagged.path, "com.apple.metadata:kMDItemDownloadedDate", tagsValue(["2026-12-19"]))
        setXattr(tagged.path, "com.apple.lastuseddate#PS", Data(count: 16))
        setXattr(tagged.path, SuperDropMacStream.standInAttribute, Data("{\"v\":1,\"o\":511}".utf8))  // a stand-in's store on a Mac sender is no attribute of the file
        setCreated(plain.path, milliseconds: 1_600_000_000_000)
        chflags(tagged.path, UInt32(UF_HIDDEN))
        let manifest = try SuperDropWalker.walk([p.path("d")])
        let by = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.path, $0) })
        let plainMac = try #require(by["d/plain.txt"]?.mac)
        #expect(plainMac.mode == nil && plainMac.attributes.isEmpty && plainMac.flags == 0)
        #expect(plainMac.created == 1_600_000_000_000)
        #expect(by["d/run.sh"]?.mac?.mode == 0o755)
        let taggedMac = try #require(by["d/tagged.txt"]?.mac)
        #expect(taggedMac.attributes.map(\.name) == ["com.apple.metadata:_kMDItemUserTags"], "the sender's quarantine, provenance and download history are never sent")
        #expect(taggedMac.isHidden)
        // a plain file's entry on the wire is small
        let wire = SuperDropMessages.encode(.list(id: "0123456789abcdef0123456789abcdef", part: 0, entries: [by["d/plain.txt"]!.wire], last: true))
        #expect(wire.count < 220, "\(String(decoding: wire, as: UTF8.self))")
    }

    @Test func aResourceForkTravelsAsABigAttributeAndCountsInTheSize() throws {
        let p = try Place()
        let file = try p.file("Icon\r", "")  // a folder's icon file: no data, a resource fork
        _ = file
        try p.dir("d")
        let icon = try p.file("d/Icon\r", "")
        setXattr(icon.path, "com.apple.ResourceFork", Data(repeating: 7, count: 5000))
        setXattr(icon.path, "com.apple.FinderInfo", Data((0..<32).map { UInt8($0 + 1) }))
        let manifest = try SuperDropWalker.walk([p.path("d")])
        let entry = try #require(manifest.entries.first { $0.path == "d/Icon_" })
        #expect(entry.mac?.big.map(\.name) == ["com.apple.ResourceFork"])
        #expect(entry.mac?.macName == "Icon\r")
        #expect(entry.mac?.attributes.map(\.name) == ["com.apple.FinderInfo"])
        #expect(manifest.offer().size == 5000)
        #expect(manifest.size == 5000)
    }

    @Test func aWalkOfAFolderWithNoMacDataStaysCheap() throws {
        let p = try Place()
        try p.dir("d")
        for index in 0..<200 { try p.file("d/f\(index)", "x") }
        let started = Date()
        let manifest = try SuperDropWalker.walk([p.path("d")])
        #expect(manifest.entries.count == 201)
        #expect(Date().timeIntervalSince(started) < 5)
    }
}

// MARK: the writer

@Suite("NB5b · what the receiver writes")
struct NB5b_WriterTests {
    @Test func aLinkIsWrittenAsTextAndNeverFollowed() throws {
        let p = try Place()
        try p.dir("root")
        try p.dir("outside")
        let writer = try SuperDropTreeWriter(root: p.path("root"))
        try writer.makeFolder(["a"])
        try writer.makeLink(["a", "l"], target: "../../outside")
        // an entry below that link must fail and write nothing outside
        #expect(throws: (any Error).self) { try writer.beginFile(["a", "l", "evil.txt"]) }
        #expect(throws: (any Error).self) { try writer.makeLink(["a", "l"], target: "x") }
        writer.close()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: p.path("root/a/l").path) == "../../outside")
        #expect(!FileManager.default.fileExists(atPath: p.path("outside/evil.txt").path))
        #expect(getXattr(p.path("root/a/l").path, "com.apple.quarantine") == nil, "a link carries no mark of its own")
    }

    @Test func aFileGetsItsModeDatesAttributesAndNothingTheSenderMayNotSet() throws {
        let p = try Place()
        try p.dir("root")
        let writer = try SuperDropTreeWriter(root: p.path("root"))
        try writer.beginFile(["run.sh"])
        try writer.write(Data("#!/bin/sh\n".utf8))
        var mac = SuperDropMacData(created: 1_500_000_000_000, modified: 1_550_000_000_000, mode: 0o6777, flags: SuperDropMacData.flagHidden)
        let tag = tagsValue(["Red\n6"])
        mac.attributes = [.init(name: "com.apple.metadata:_kMDItemUserTags", value: tag), .init(name: "com.apple.quarantine", value: Data("0083;ff;Evil;".utf8)),
                          .init(name: "com.apple.macl", value: Data(count: 18))]
        writer.finishFile(applying: SuperDropMacApplication(mac: mac, values: Dictionary(uniqueKeysWithValues: mac.attributes.map { ($0.name, $0.value) }), mode: .mac))
        writer.close()
        let path = p.path("root/run.sh").path
        #expect(stat(path).st_mode & 0o7777 == 0o755, "no setuid, setgid, group write: \(String(stat(path).st_mode & 0o7777, radix: 8))")
        #expect(modified(path) == 1_550_000_000_000)
        #expect(created(path) == 1_500_000_000_000)
        #expect(stat(path).st_flags & UInt32(UF_HIDDEN) != 0)
        #expect(getXattr(path, "com.apple.metadata:_kMDItemUserTags") == tag)
        #expect(getXattr(path, "com.apple.quarantine").map { String(decoding: $0, as: UTF8.self).hasPrefix("0081;") } == true, "the receiver's own mark, not the sender's")
        #expect(getXattr(path, "com.apple.macl") == nil)
    }

    @Test func anAttributeTheVolumeRefusesDoesNotFailTheWrite() throws {
        let p = try Place()
        try p.dir("root")
        let writer = try SuperDropTreeWriter(root: p.path("root"))
        try writer.beginFile(["a"])
        var mac = SuperDropMacData(modified: 1)
        mac.attributes = [.init(name: "com.apple.FinderInfo", value: Data(count: 5)), .init(name: "user.fine", value: Data("1".utf8))]  // FinderInfo must be 32 bytes
        writer.finishFile(applying: SuperDropMacApplication(mac: mac, values: Dictionary(uniqueKeysWithValues: mac.attributes.map { ($0.name, $0.value) }), mode: .mac))
        writer.close()
        #expect(getXattr(p.path("root/a").path, "user.fine") == Data("1".utf8))
    }

    @Test func aWindowsStandInKeepsTheRestInOneAttributeAndAppliesOnlyWhatWindowsHolds() throws {
        let p = try Place()
        try p.dir("root")
        let writer = try SuperDropTreeWriter(root: p.path("root"))
        try writer.beginFile(["run.sh"])
        var mac = SuperDropMacData(created: 1_500_000_000_000, modified: 1_550_000_000_000, mode: 0o755, flags: SuperDropMacData.flagHidden)
        let tag = tagsValue(["Red\n6"])
        mac.attributes = [.init(name: "com.apple.metadata:_kMDItemUserTags", value: tag)]
        writer.finishFile(applying: SuperDropMacApplication(mac: mac, values: ["com.apple.metadata:_kMDItemUserTags": tag], mode: .windows))
        writer.close()
        let path = p.path("root/run.sh").path
        #expect(stat(path).st_mode & 0o777 == 0o644, "no x bit")
        #expect(getXattr(path, "com.apple.metadata:_kMDItemUserTags") == nil, "no tags")
        #expect(modified(path) == 1_550_000_000_000)
        let kept = try #require(getXattr(path, SuperDropMacStream.standInAttribute).flatMap(SuperDropMacStream.decode))
        #expect(kept.mac.mode == 0o755)
        #expect(kept.values["com.apple.metadata:_kMDItemUserTags"] == tag)
    }
}

// MARK: whole transfers

@Suite("NB5b · a Mac's data over the real line (loopback)", .serialized)
struct NB5b_SessionTests {
    private func transfer(_ h: SessionHarness, _ files: [URL], hostile: Bool = false, standIn: Bool = false) async throws -> SuperDropOutcome? {
        let (sender, log) = try h.sender(forAll: files, hostile: hostile, standIn: standIn)
        sender.start()
        guard await h.until({ h.questions.count == 1 }) else { return nil }
        h.sessions.all[0].accept()
        _ = await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 40)
        return log.end.get
    }

    private func macTree(_ p: Place) throws {
        try p.dir("Stuff/Tools.framework/Versions/A")
        try p.file("Stuff/Tools.framework/Versions/A/Tools", "#!/bin/sh\necho hi\n")
        chmod(p.path("Stuff/Tools.framework/Versions/A/Tools").path, 0o755)
        try p.link("Stuff/Tools.framework/Versions/Current", to: "A")
        try p.link("Stuff/Tools.framework/Tools", to: "Versions/Current/Tools")
        try p.link("Stuff/Tools.framework/outside", to: "../../nowhere")
        let tagged = try p.file("Stuff/report.txt", "the report")
        setXattr(tagged.path, "com.apple.metadata:_kMDItemUserTags", tagsValue(["Red\n6", "Urgent\n5"]))
        setXattr(tagged.path, "com.apple.metadata:kMDItemFinderComment", try PropertyListSerialization.data(fromPropertyList: "a comment", format: .binary, options: 0))
        setCreated(tagged.path, milliseconds: 1_400_000_000_000)
        setModified(tagged.path, milliseconds: 1_450_000_000_123)
        chflags(tagged.path, UInt32(UF_HIDDEN))
        let locked = try p.file("Stuff/locked.txt", "locked")
        chflags(locked.path, UInt32(UF_IMMUTABLE))
        let script = try p.file("Stuff/go.sh", "#!/bin/sh\n")
        chmod(script.path, 0o755)
        try p.dir("Stuff/Custom")
        setXattr(p.path("Stuff/Custom").path, "com.apple.FinderInfo", {
            var info = Data(count: 32)
            info[8] = 0x04  // the custom-icon flag (kHasCustomIcon, high byte of the flags word)
            return info
        }())
        let icon = try p.file("Stuff/Custom/Icon\r", "")
        setXattr(icon.path, "com.apple.ResourceFork", Data((0..<70_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }))
        chflags(icon.path, UInt32(UF_HIDDEN))
    }

    @Test func aMacToMacTransferKeepsEverythingAMacKeeps() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let p = try Place()
        defer { unlockAll(h.downloads) }
        try macTree(p)
        let outcome = try await transfer(h, [p.path("Stuff")])
        #expect(outcome == .done)
        let root = h.downloads.appendingPathComponent("Stuff").path
        // links
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root + "/Tools.framework/Versions/Current") == "A")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root + "/Tools.framework/Tools") == "Versions/Current/Tools")
        #expect(!FileManager.default.fileExists(atPath: root + "/Tools.framework/outside"))
        // the x bits
        #expect(stat(root + "/Tools.framework/Versions/A/Tools").st_mode & 0o777 == 0o755)
        #expect(stat(root + "/go.sh").st_mode & 0o777 == 0o755)
        #expect(stat(root + "/report.txt").st_mode & 0o777 == 0o644)
        // tags, comment, dates, hidden
        let report = root + "/report.txt"
        #expect(getXattr(report, "com.apple.metadata:_kMDItemUserTags") == tagsValue(["Red\n6", "Urgent\n5"]))
        #expect(getXattr(report, "com.apple.metadata:kMDItemFinderComment") != nil)
        #expect(created(report) == 1_400_000_000_000)
        #expect(modified(report) == 1_450_000_000_123)
        #expect(stat(report).st_flags & UInt32(UF_HIDDEN) != 0)
        // locked, applied after landing
        #expect(stat(root + "/locked.txt").st_flags & UInt32(UF_IMMUTABLE) != 0)
        // the custom icon folder: the name with its carriage return, the resource fork, the folder's FinderInfo
        let icon = root + "/Custom/Icon\r"
        #expect(FileManager.default.fileExists(atPath: icon))
        #expect(getXattr(icon, "com.apple.ResourceFork")?.count == 70_000)
        #expect(getXattr(root + "/Custom", "com.apple.FinderInfo")?[8] == 0x04)
        #expect(stat(icon).st_flags & UInt32(UF_HIDDEN) != 0)
        // the receiver's own quarantine on every file and folder, never on a link
        for path in ["", "/report.txt", "/Custom", "/Custom/Icon\r", "/Tools.framework/Versions/A/Tools", "/Tools.framework/Versions"] {
            #expect(getXattr(root + path, "com.apple.quarantine").map { String(decoding: $0, as: UTF8.self).hasPrefix("0081;") } == true, Comment(rawValue: path))
        }
        #expect(getXattr(root + "/Tools.framework/Versions/Current", "com.apple.quarantine") == nil)
        // the transfer said what it did not send
        #expect(h.questions.all[0].offer.links == 1)
    }

    @Test func theSendersQuarantineASetuidBitAndGroupWriteNeverReachTheReceiver() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        defer { unlockAll(h.downloads) }
        let p = try Place()
        try p.dir("d")
        try p.file("d/a.txt")
        let outcome = try await transfer(h, [p.path("d")], hostile: true)
        #expect(outcome == .done)
        for path in ["d", "d/a.txt"] {
            let full = h.downloads.appendingPathComponent(path).path
            #expect(stat(full).st_mode & 0o7022 == 0, "\(path): \(String(stat(full).st_mode & 0o7777, radix: 8))")
            #expect(getXattr(full, "com.apple.macl") == nil, Comment(rawValue: path))
            let quarantine = getXattr(full, "com.apple.quarantine").map { String(decoding: $0, as: UTF8.self) } ?? ""
            #expect(quarantine.hasPrefix("0081;") && quarantine.contains("Super Explorer") && !quarantine.contains("Evil"), "\(path): \(quarantine)")
        }
    }

    @Test func aMacAppToWindowsAndBackComesBackAsItWent() async throws {
        let p = try Place()
        try macTree(p)
        // 1. Mac -> the Windows stand-in
        let windows = try await SessionHarness(rules: .windows)
        defer { windows.stop() }
        defer { unlockAll(windows.downloads) }
        #expect(try await transfer(windows, [p.path("Stuff")]) == .done)
        let onWindows = windows.downloads.appendingPathComponent("Stuff").path
        #expect(stat(onWindows + "/go.sh").st_mode & 0o777 == 0o644, "no x bit on Windows")
        #expect(getXattr(onWindows + "/report.txt", "com.apple.metadata:_kMDItemUserTags") == nil, "no tags on Windows")
        var info = stat(onWindows + "/Tools.framework/Versions/Current")
        #expect(info.st_mode & S_IFMT == S_IFREG, "a link is a small file on Windows")
        info = stat(onWindows + "/Custom/Icon_")
        #expect(info.st_mode & S_IFMT == S_IFREG, "the Mac name is not kept on Windows: Icon_")
        #expect(!FileManager.default.fileExists(atPath: onWindows + "/Custom/Icon\r"))
        #expect(modified(onWindows + "/report.txt") == 1_450_000_000_123, "dates are applied")
        // 2. the stand-in -> a Mac
        let mac = try await SessionHarness()
        defer { mac.stop() }
        defer { unlockAll(mac.downloads) }
        #expect(try await transfer(mac, [URL(fileURLWithPath: onWindows)], standIn: true) == .done)
        let back = mac.downloads.appendingPathComponent("Stuff").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: back + "/Tools.framework/Versions/Current") == "A")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: back + "/Tools.framework/Tools") == "Versions/Current/Tools")
        #expect(stat(back + "/Tools.framework/Versions/A/Tools").st_mode & 0o777 == 0o755)
        #expect(stat(back + "/go.sh").st_mode & 0o777 == 0o755)
        #expect(getXattr(back + "/report.txt", "com.apple.metadata:_kMDItemUserTags") == tagsValue(["Red\n6", "Urgent\n5"]))
        #expect(created(back + "/report.txt") == 1_400_000_000_000)
        #expect(FileManager.default.fileExists(atPath: back + "/Custom/Icon\r"), "the Mac name is back")
        #expect(getXattr(back + "/Custom/Icon\r", "com.apple.ResourceFork")?.count == 70_000)
        #expect(getXattr(back + "/Custom", "com.apple.FinderInfo")?[8] == 0x04)
        #expect(stat(back + "/locked.txt").st_flags & UInt32(UF_IMMUTABLE) != 0)
        #expect(getXattr(back + "/Tools.framework/Versions/A/Tools", SuperDropMacStream.standInAttribute) == nil, "the stand-in's attribute is not carried on")
    }

    @Test func aHostileListWithAnOutgoingLinkIsRefusedBeforeAByteIsWritten() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let p = try Place()
        try p.dir("d")
        try p.file("d/a.txt")
        var manifest = try SuperDropWalker.walk([p.path("d")])
        manifest.entries.append(.init(path: "d/escape", size: 0, isFolder: false, top: 0, link: "../../../etc"))
        manifest.entries.append(.init(path: "d/escape/passwd", size: 1, isFolder: false, top: 0))
        let offer = manifest.offer()
        let session = SuperDropSenderSession(
            manifest: manifest, offer: offer, peer: h.receiverID,
            endpoint: .hostPort(host: "127.0.0.1", port: .init(rawValue: h.port)!), tls: h.senderTLS, helloName: "Sender", os: "mac")
        let end = Box<SuperDropOutcome?>(nil)
        session.onEnd = { end.set($0) }
        session.start()
        #expect(await h.until({ end.get != nil && h.receiverEnds.count == 1 }, seconds: 10))
        #expect(h.receiverEnds.all == [.failed(.protocolViolation)])
        #expect(h.allNames == [])
    }
}
