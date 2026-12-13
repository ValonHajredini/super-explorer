import Foundation
import Testing

@testable import SuperExplorerCore

/// Extracting (P4): what lands, where, under which name; that nothing is ever written outside the destination or over something that
/// is there; that a refused or failed or cancelled archive leaves nothing; and that it agrees with the system's own `ditto`.
@Suite("ZIP — extraction")
struct ZipExtractTests {
    let ops = FileOperations(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    /// An archive file in the box.
    @discardableResult
    func archive(_ box: Sandbox, _ name: String = "fonts.zip", _ build: (inout ZipBuilder) -> Void) throws -> URL {
        var zip = ZipBuilder()
        build(&zip)
        let url = box.url(name)
        try zip.write(to: url)
        return url
    }

    /// Everything below `url` as `relative path → "file:<text>" / "dir" / "link:<target>"`.
    func tree(_ url: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let base = url.path
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [])!
        for case let item as URL in walker {
            let relative = String(item.path.dropFirst(base.count + 1))
            var info = stat()
            lstat(item.path, &info)
            switch info.st_mode & S_IFMT {
            case S_IFDIR: result[relative] = "dir"
            case S_IFLNK: result[relative] = "link:" + ((try? FileManager.default.destinationOfSymbolicLink(atPath: item.path)) ?? "?")
            default: result[relative] = "file:" + ((try? String(contentsOf: item, encoding: .utf8)) ?? "<binary \(info.st_size)>")
            }
        }
        return result
    }

    // MARK: what lands

    @Test func aFolderOfTheArchiveLandsAsThatFolder() throws {
        let box = try Sandbox()
        let zip = try archive(box) {
            $0.folder("fonts/")
            $0.file("fonts/LICENSE.txt", "license", deflate: true)
            $0.file("fonts/Inter/Inter.ttf", String(repeating: "I", count: 300_000), deflate: true)
        }
        let result = ops.extract(zip, into: box.root)
        #expect(result.failures.isEmpty && !result.cancelled, "\(result.failures)")
        #expect(result.items == [JournalItem(from: zip, to: box.url("fonts"))])
        let found = try tree(box.url("fonts"))
        #expect(found["LICENSE.txt"] == "file:license" && found["Inter"] == "dir")
        #expect(found["Inter/Inter.ttf"]?.count == "file:".count + 300_000, "never fonts/fonts")
        #expect(try box.names() == ["fonts", "fonts.zip"], "no working folder is left")
    }

    @Test func severalTopLevelItemsLandInAFolderNamedAfterTheArchive() throws {
        let box = try Sandbox()
        let zip = try archive(box, "Site.v2.zip") {
            $0.file("index.html", "<h1>hi</h1>")
            $0.file("style.css", "body{}", deflate: true)
            $0.folder("img/")
        }
        let result = ops.extract(zip, into: box.root)
        #expect(result.items.map(\.to) == [box.url("Site.v2")])
        #expect(try tree(box.url("Site.v2")) == ["index.html": "file:<h1>hi</h1>", "style.css": "file:body{}", "img": "dir"])
    }

    @Test func aLoneFileAndAnEmptyArchiveGetTheArchivesNameToo() throws {
        let box = try Sandbox()
        let lone = try archive(box, "notes.zip") { $0.file("notes.txt", "n") }
        let empty = try archive(box, "empty.zip") { _ in }
        #expect(ops.extract(lone, into: box.root).items.map(\.to) == [box.url("notes")])
        #expect(try tree(box.url("notes")) == ["notes.txt": "file:n"])
        #expect(ops.extract(empty, into: box.root).items.map(\.to) == [box.url("empty")])
        #expect(try tree(box.url("empty")).isEmpty)
    }

    @Test func extractingTwiceNeverOverwritesItNumbersTheFolder() throws {
        let box = try Sandbox()
        let zip = try archive(box) { $0.file("fonts/a.txt", "one") }
        try box.file("fonts/mine.txt", "the user's own folder")  // already there

        let first = ops.extract(zip, into: box.root)
        let second = ops.extract(zip, into: box.root)
        let third = ops.extract(zip, into: box.root)
        #expect(first.items.map(\.to) == [box.url("fonts 2")] && second.items.map(\.to) == [box.url("fonts 3")] && third.items.map(\.to) == [box.url("fonts 4")])
        let mine = try box.text("fonts/mine.txt"), inFonts = try box.names("fonts")
        #expect(mine == "the user's own folder" && inFonts == ["mine.txt"], "what was there is untouched")
        let in2 = try box.names("fonts 2"), in4 = try box.names("fonts 4")
        #expect(in2 == ["a.txt"] && in4 == ["a.txt"])
    }

    @Test func extractToAnotherFolderPutsItThere() throws {
        let box = try Sandbox()
        let zip = try archive(box) { $0.file("a.txt", "a"); $0.file("b.txt", "b") }
        try box.folder("Elsewhere")
        let result = ops.extract(zip, into: box.url("Elsewhere"))
        #expect(result.items == [JournalItem(from: zip, to: box.url("Elsewhere/fonts"))])
        #expect(try box.names() == ["Elsewhere", "fonts.zip"])
    }

    @Test func modesDatesAndLinksSurvive() throws {
        let box = try Sandbox()
        let when = Date(timeIntervalSince1970: 1_600_000_000)
        let zip = try archive(box, "app.zip") {
            $0.folder("app/")
            var script = ZipBuilder.Item(name: "app/run.sh", data: Array("#!/bin/sh\n".utf8), mode: 0o100755)
            script.modified = when
            $0.items.append(script)
            $0.file("app/secret.txt", "s", mode: 0o100600)
            $0.file("app/setuid", "x", mode: 0o104755)  // setuid is never kept
            $0.link("app/current", to: "run.sh")
            $0.folder("app/locked/", mode: 0o040555)
            $0.file("app/locked/in.txt", "in")
        }
        let result = ops.extract(zip, into: box.root)
        #expect(result.failures.isEmpty, "\(result.failures)")
        func mode(_ p: String) -> UInt16 { var i = stat(); lstat(box.url(p).path, &i); return UInt16(i.st_mode & 0o7777) }
        #expect(mode("app/run.sh") == 0o755 && mode("app/secret.txt") == 0o600)
        #expect(mode("app/setuid") == 0o755, "setuid / setgid / sticky are never restored")
        #expect(mode("app/locked") & 0o700 == 0o700, "the owner can always get into a folder she extracted")
        var info = stat()
        lstat(box.url("app/run.sh").path, &info)
        #expect(abs(Double(info.st_mtimespec.tv_sec) - when.timeIntervalSince1970) < 3, "the modification time of the file")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.url("app/current").path) == "run.sh")
    }

    // MARK: zip-slip

    /// Everything under the box except the archive, as a snapshot.
    func snapshot(_ box: Sandbox) throws -> [String: String] { try tree(box.root) }

    @Test func entriesThatLeaveTheDestinationAreRefusedAndNothingIsWritten() throws {
        let hostile = [
            "../evil.txt", "a/../../evil.txt", "..", "a/..", "/etc/evil.txt", "/tmp/se-p4-evil.txt", "../../../../tmp/se-p4-evil.txt",
            "fonts/../../evil.txt",
        ]
        for name in hostile {
            let box = try Sandbox()
            try box.folder("Dest")
            let zip = try archive(box, "bad.zip") {
                $0.file("fine.txt", "fine")  // the good entries before the bad one must not land either
                $0.file(name, "EVIL")
            }
            let before = try snapshot(box)
            let result = ops.extract(zip, into: box.url("Dest"))
            #expect(result.items.isEmpty, "\(name) must refuse the whole archive")
            #expect(result.failures.count == 1, "\(name): \(result.failures)")
            #expect(try snapshot(box) == before, "\(name): nothing was written anywhere, not even a working folder")
            #expect(!FileManager.default.fileExists(atPath: "/tmp/se-p4-evil.txt") && !FileManager.default.fileExists(atPath: "/private/tmp/se-p4-evil.txt"))
        }
    }

    @Test func theRefusalSaysWhichEntryAndWhy() throws {
        let box = try Sandbox()
        let zip = try archive(box, "bad.zip") { $0.file("../evil.txt", "x") }
        let failure = try #require(ops.extract(zip, into: box.root).failures.first)
        let text = FileOpMessages.alert(for: [failure], action: .extract)
        #expect(text.title == "“bad.zip” couldn’t be extracted.")
        #expect(text.detail.contains("../evil.txt") && text.detail.contains("outside the folder") && text.detail.contains("nothing was extracted"), "\(text.detail)")
    }

    @Test func aNameWithANulByteIsRefused() throws {
        let box = try Sandbox()
        let zip = try archive(box, "nul.zip") { $0.file("ok.txt\0../../evil.txt", "x") }
        let before = try snapshot(box)
        #expect(ops.extract(zip, into: box.root).failures.count == 1)
        #expect(try snapshot(box) == before)
    }

    @Test func linksThatPointOutAreRefused() throws {
        for (name, target) in [("etc", "/etc"), ("up", "../../.."), ("sneaky", "a/../../.."), ("abs-file", "/etc/passwd"), ("home", "~/Documents")] {
            let box = try Sandbox()
            try box.folder("Dest")
            let zip = try archive(box, "link.zip") {
                $0.file("proj/readme.txt", "r")
                $0.link("proj/\(name)", to: target)
            }
            let before = try snapshot(box)
            let result = ops.extract(zip, into: box.url("Dest"))
            if name == "home" {
                // "~/Documents" is an ordinary relative name, no tilde expansion exists in a link: it points INSIDE
                #expect(result.failures.isEmpty, "\(result.failures)")
                continue
            }
            #expect(result.items.isEmpty && result.failures.count == 1, "\(name) → \(target): \(result.failures)")
            #expect(try snapshot(box) == before, "\(name) → \(target): nothing written")
        }
    }

    @Test func aLinkThatStaysInsideTheFolderIsFineEvenWithADotDot() throws {
        let box = try Sandbox()
        let zip = try archive(box, "ok.zip") {
            $0.file("p/real/x.txt", "x")
            $0.link("p/alias", to: "real/x.txt")
            $0.link("p/dir", to: "real")
            $0.link("p/real/back", to: "../real/x.txt")  // up and down again, never above the extracted folder
        }
        let result = ops.extract(zip, into: box.root)
        #expect(result.failures.isEmpty, "\(result.failures)")
        let found = try tree(box.url("p"))
        #expect(found["alias"] == "link:real/x.txt" && found["dir"] == "link:real" && found["real/back"] == "link:../real/x.txt")
    }

    @Test func aLinkThatGoesThroughAnotherLinkIsRefused() throws {
        // `via -> dir`, then `bad -> via/../../x`: what that names depends on where `via` leads, which a check by name cannot see
        let box = try Sandbox()
        let zip = try archive(box, "twice.zip") {
            $0.file("p/real/x.txt", "x")
            $0.link("p/via", to: "real")
            $0.link("p/bad", to: "via/../../x")
        }
        let before = try snapshot(box)
        #expect(ops.extract(zip, into: box.root).failures.count == 1)
        #expect(try snapshot(box) == before)
    }

    @Test func nothingIsWrittenThroughALinkTheArchiveMakes() throws {
        // `link -> .` then `link/escape.txt` is inside; `link -> dir` then `link/f` writes into dir — both go through a link: refused
        let box = try Sandbox()
        try box.folder("Dest")
        let zip = try archive(box, "through.zip") {
            $0.folder("p/")
            $0.link("p/ln", to: "other")
            $0.file("p/ln/escape.txt", "x")
        }
        let before = try snapshot(box)
        let result = ops.extract(zip, into: box.url("Dest"))
        #expect(result.items.isEmpty && result.failures.count == 1)
        #expect(try snapshot(box) == before)
        // case-insensitive volume: `LN/escape.txt` is the same path as `ln/escape.txt`
        let shouting = try archive(box, "shout.zip") {
            $0.link("p/ln", to: "other")
            $0.file("p/LN/escape.txt", "x")
        }
        #expect(ops.extract(shouting, into: box.url("Dest")).failures.count == 1)
    }

    @Test func theWriterItselfRefusesToFollowALinkEvenWhenThePlannerWasFooled() throws {
        // second line of defence: a link already in the working folder (what a race would leave) is never entered
        let box = try Sandbox()
        let holder = try box.folder("Holder")
        let outside = try box.folder("Outside")
        try FileManager.default.createSymbolicLink(atPath: holder.appendingPathComponent("p").path, withDestinationPath: outside.path)
        var zip = ZipBuilder()
        zip.file("p/escape.txt", "x")
        let source = ZipMemorySource(zip.build())
        // plan on an archive that has a harmless folder `q`, then run it on `p`: build the plan by hand
        let planned = try ZipExtractor.plan(source, archiveName: "z.zip")
        #expect(throws: ZipError.self) { try ZipExtractor.write(planned, from: source, into: holder, tracker: nil) }
        #expect(try box.names("Outside").isEmpty, "nothing went through the link")
    }

    @Test func aLinkThatLeavesTheLoneFolderIsRefusedEvenWhenItStaysInTheDestination() throws {
        // `app/` lands as "app 2" next to the user's own "app": a link to `../app/x` or `../Documents` would name the user's things
        for target in ["../Documents", "../app/real", "real/../../Documents"] {
            let box = try Sandbox()
            try box.folder("Documents")
            let zip = try archive(box, "app.zip") {
                $0.file("app/real/x.txt", "x")
                $0.link("app/docs", to: target)
            }
            let before = try snapshot(box)
            let result = ops.extract(zip, into: box.root)
            #expect(result.items.isEmpty && result.failures.count == 1, "\(target): \(result.failures)")
            #expect(try snapshot(box) == before)
        }
    }

    @Test func namesTheDiskFoldsTogetherAreOneNameToThePlanner() throws {
        // APFS: `ﬁ` is `fi`, `ß` is `ss`, `ſ` is `s`. `evil -> a/ﬁ/../x` then goes through the link `a/fi -> ..` and climbs out
        for (link, spelled) in [("fi", "ﬁ"), ("ss", "ß"), ("s", "ſ")] {
            let box = try Sandbox()
            try box.folder("Dest")
            let zip = try archive(box, "fold.zip") {
                $0.file("readme.txt", "r")
                $0.link("a/\(link)", to: "..")
                $0.link("evil", to: "a/\(spelled)/../x")
            }
            let before = try snapshot(box)
            #expect(throws: ZipError.self) { try ZipExtractor.plan(ZipFileSource(url: zip), archiveName: "fold.zip") }
            #expect(ops.extract(zip, into: box.url("Dest")).failures.count == 1, "\(spelled)")
            #expect(try snapshot(box) == before)
        }
    }

    @Test func theLinksAreCheckedAgainOnTheDiskOnceTheyAreThere() throws {
        // what a planner that compared names wrongly would have let through: on disk `ln` is a link, so `ln/..` is not where it looks
        let box = try Sandbox()
        let holder = try box.folder("Holder")
        try box.folder("Holder/p")
        try FileManager.default.createSymbolicLink(atPath: box.url("Holder/p/ln").path, withDestinationPath: "..")
        let entry = ZipEntry(name: "p/evil", isDirectory: false)
        let plan = ZipExtractor.Plan(
            items: [ZipExtractor.Item(components: ["p", "evil"], kind: .symlink(target: "ln/../x"), entry: entry)],
            folderName: "z", isLoneFolder: false, totalBytes: 0, fileCount: 1)
        let base = open(holder.path, O_RDONLY | O_DIRECTORY)
        defer { close(base) }
        #expect(throws: ZipError.self) { try ZipExtractor.verifyLinks(plan, under: base) }
    }

    @Test func topFoldersThatDifferOnlyInCaseAreNotALoneFolder() throws {
        let box = try Sandbox()
        let zip = try archive(box, "both.zip") {
            $0.file("Fonts/a.txt", "a")
            $0.file("fonts/b.txt", "b")
        }
        let plan = try ZipExtractor.plan(ZipFileSource(url: zip), archiveName: "both.zip")
        #expect(!plan.isLoneFolder && plan.folderName == "both", "on a case-sensitive volume they are two folders, and both are kept")
    }

    @Test func whatComesOutOfADownloadedArchiveIsStillADownload() throws {
        let box = try Sandbox()
        let zip = try archive(box, "download.zip") {
            $0.folder("Tool.app/Contents/")
            $0.file("Tool.app/Contents/run", "#!/bin/sh\n", mode: 0o100755)
            $0.file("Tool.app/readme", "r", mode: 0o100400)
        }
        let value = Array("0083;5f000000;Safari;".utf8)
        #expect(value.withUnsafeBytes { setxattr(zip.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) } == 0)
        let result = ops.extract(zip, into: box.root)
        #expect(result.failures.isEmpty, "\(result.failures)")
        for path in ["Tool.app", "Tool.app/Contents", "Tool.app/Contents/run", "Tool.app/readme"] {
            var found = [UInt8](repeating: 0, count: 256)
            let length = getxattr(box.url(path).path, "com.apple.quarantine", &found, found.count, 0, 0)
            #expect(length > 0 && String(decoding: found.prefix(max(0, length)), as: UTF8.self).hasSuffix(";Safari;"), "\(path): \(length)")
        }
        // and nothing is invented for an archive made here
        let own = try archive(box, "own.zip") { $0.file("mine.txt", "m") }
        #expect(ops.extract(own, into: box.root).failures.isEmpty)
        #expect(getxattr(box.url("own/mine.txt").path, "com.apple.quarantine", nil, 0, 0, 0) < 0)
    }

    @Test func nothingLandsWritableByOthers() throws {
        let box = try Sandbox()
        let zip = try archive(box, "open.zip") {
            $0.folder("p/", mode: 0o040777)
            $0.file("p/all.txt", "a", mode: 0o100666)
        }
        #expect(ops.extract(zip, into: box.root).failures.isEmpty)
        var folder = stat(), file = stat()
        lstat(box.url("p").path, &folder)
        lstat(box.url("p/all.txt").path, &file)
        #expect(folder.st_mode & 0o022 == 0 && file.st_mode & 0o022 == 0)
    }

    @Test func aPathTooDeepOrTooLongIsRefusedBeforeWriting() throws {
        for name in [String(repeating: "a/", count: 200) + "f", String(repeating: String(repeating: "n", count: 200) + "/", count: 6) + "f"] {
            let box = try Sandbox()
            let zip = try archive(box, "deep.zip") { $0.file(name, "x") }
            let before = try snapshot(box)
            let result = ops.extract(zip, into: box.root)
            #expect(result.failures.count == 1)
            let detail = FileOpMessages.alert(for: result.failures, action: .extract).detail
            #expect(detail.contains("too long") && detail.count < 300, "\(detail)")
            #expect(try snapshot(box) == before)
        }
    }

    @Test func sizesThatWouldOverflowNeitherCrashTheListingNorFillTheDisk() throws {
        let box = try Sandbox()
        let zip = try archive(box, "liar.zip") {
            $0.zip64 = true
            for name in ["d/a", "d/b", "d/c"] {
                $0.items.append(ZipBuilder.Item(name: name, data: [1], mode: 0o100644, declaredSize: UInt64.max - 1))
            }
        }
        let listing = try ZipReader.list(url: zip, limit: 10)
        #expect(listing.totalSize == .max)
        let tree = ZipTree(listing)
        #expect(tree.roots.first?.size == .max && tree.itemCount == 4)
        #expect(try ZipExtractor.plan(ZipFileSource(url: zip), archiveName: "liar.zip").totalBytes == .max)
        #expect(ops.extract(zip, into: box.root).failures.first?.reason == .diskFull)
        #expect(try box.names() == ["liar.zip"])
    }

    @Test func aNameWithThousandsOfFoldersIsListedWithoutRunningOutOfStack() throws {
        let entry = ZipEntry(name: String(repeating: "a/", count: 30_000) + "f", isDirectory: false, size: 1)
        let tree = ZipTree(ZipDirectory(entries: [entry], total: 1, truncated: false))
        #expect(tree.itemCount == ZipTree.depthLimit && tree.roots.first?.size == 1)
    }

    // MARK: failing cleanly

    @Test func aCorruptArchiveIsRefusedInWordsAndLeavesNothing() throws {
        let box = try Sandbox()
        let text = try box.file("broken.zip", "this is text, not a zip archive")
        let before = try snapshot(box)
        let result = ops.extract(text, into: box.root)
        #expect(result.items.isEmpty && result.failures.count == 1)
        #expect(FileOpMessages.alert(for: result.failures, action: .extract).detail == "It isn’t a ZIP archive, or it is damaged.")
        #expect(try snapshot(box) == before)
    }

    @Test func aBadChecksumOrALyingSizeLeavesNothing() throws {
        let box = try Sandbox()
        let wrongCRC = try archive(box, "crc.zip") {
            $0.file("a.txt", "fine")
            $0.items.append(ZipBuilder.Item(name: "b.txt", data: Array("hello".utf8), method: 0, mode: 0o100644, declaredCRC: 0xDEAD_BEEF))
        }
        let tooBig = try archive(box, "bomb.zip") {
            // says 10 bytes, the deflate stream holds a megabyte
            $0.items.append(ZipBuilder.Item(name: "bomb.bin", data: [UInt8](repeating: 0x41, count: 1_000_000), method: 8, mode: 0o100644, declaredSize: 10))
        }
        let before = try snapshot(box)
        for zip in [wrongCRC, tooBig] {
            let result = ops.extract(zip, into: box.root)
            #expect(result.items.isEmpty && result.failures.count == 1, "\(zip.lastPathComponent): \(result.failures)")
        }
        #expect(try snapshot(box) == before, "no half-extracted folder, no working folder")
    }

    @Test func passwordProtectedAndUnknownMethodsAreRefusedBeforeWriting() throws {
        let box = try Sandbox()
        let locked = try archive(box, "locked.zip") {
            $0.file("a.txt", "a")
            var secret = ZipBuilder.Item(name: "secret.txt", data: Array("s".utf8), mode: 0o100644)
            secret.flags = 0x1
            $0.items.append(secret)
        }
        let exotic = try archive(box, "exotic.zip") {
            $0.items.append(ZipBuilder.Item(name: "x.bin", data: [1, 2, 3], method: 14, mode: 0o100644))
        }
        let before = try snapshot(box)
        #expect(ops.extract(locked, into: box.root).failures.first.map { FileOpMessages.alert(for: [$0], action: .extract).detail.contains("password") } == true)
        #expect(ops.extract(exotic, into: box.root).failures.count == 1)
        #expect(try snapshot(box) == before)
    }

    @Test func notEnoughRoomIsSaidBeforeAnythingIsWritten() throws {
        let box = try Sandbox()
        // a stored entry that CLAIMS to be 400 TB: the plan believes the table of contents, the free-space check refuses it
        let zip = try archive(box, "claims.zip") {
            $0.zip64 = true
            $0.items.append(ZipBuilder.Item(name: "x.bin", data: [1], method: 0, mode: 0o100644, declaredSize: 400 * 1024 * 1024 * 1024 * 1024))
        }
        let before = try snapshot(box)
        let result = ops.extract(zip, into: box.root)
        #expect(result.failures.first?.reason == .diskFull)
        #expect(try snapshot(box) == before)
    }

    @Test func aMissingDestinationOrArchiveFailsInWords() throws {
        let box = try Sandbox()
        let zip = try archive(box) { $0.file("a.txt", "a") }
        #expect(ops.extract(zip, into: box.url("nope")).failures.first?.reason == .notFound)
        #expect(ops.extract(box.url("gone.zip"), into: box.root).failures.first?.reason == .notFound)
        #expect(ops.extract(zip, into: try box.file("plain.txt")).failures.first?.reason == .notAFolder)
    }

    // MARK: progress and cancel

    @Test func progressCountsEveryByteAndFile() throws {
        let box = try Sandbox()
        let zip = try archive(box) {
            $0.file("d/a.bin", String(repeating: "a", count: 600_000), deflate: true)
            $0.file("d/b.bin", String(repeating: "b", count: 10))
            $0.folder("d/empty/")
            $0.link("d/ln", to: "b.bin")
        }
        let tracker = TransferTracker()
        let result = ops.extract(zip, into: box.root, transfer: tracker)
        #expect(result.failures.isEmpty)
        let snapshot = tracker.snapshot()
        #expect(snapshot.bytesTotal == 600_010 && snapshot.filesTotal == 3, "the plan told the bar what is coming: \(snapshot)")
        #expect(snapshot.bytesDone == 600_010 && snapshot.filesDone == 3, "\(snapshot)")
    }

    @Test func aCancelStopsItAndRemovesWhatWasStarted() throws {
        let box = try Sandbox()
        let zip = try archive(box) {
            for i in 0..<20 { $0.file("many/f\(i).bin", String(repeating: "z", count: 700_000), deflate: i % 2 == 0) }
        }
        let tracker = TransferTracker()
        let box2 = box
        // cancel as soon as 2 MB are out, from another thread (what the Cancel button does)
        let canceller = Thread {
            while tracker.snapshot().bytesDone < 2_000_000 { usleep(200) }
            tracker.cancel()
        }
        canceller.start()
        let throttled = TransferTracker(throttleMilliseconds: 0)
        _ = throttled
        let result = ops.extract(zip, into: box2.root, transfer: tracker)
        #expect(result.cancelled && result.items.isEmpty && result.failures.isEmpty, "a cancel is not a failure: \(result)")
        #expect(try box.names() == ["fonts.zip"], "the half-written folder is gone")
    }

    // MARK: size

    @Test func aFiveThousandFileArchiveExtractsQuicklyAndExactly() throws {
        let box = try Sandbox()
        var zip = ZipBuilder()
        for i in 0..<5000 { zip.file("proj/d\(i % 50)/sub\(i % 7)/f\(i).txt", "content of \(i)", deflate: i % 3 == 0) }
        let url = box.url("proj.zip")
        try zip.write(to: url)
        let started = Date()
        let result = ops.extract(url, into: box.root)
        let seconds = Date().timeIntervalSince(started)
        #expect(result.failures.isEmpty, "\(result.failures)")
        #expect(seconds < 15, "5,000 files took \(seconds) s")
        let found = try tree(box.url("proj"))
        #expect(found.filter { $0.value.hasPrefix("file:") }.count == 5000)
        #expect(found["d7/sub0/f2457.txt"] == "file:content of 2457" && found["d7/sub1/f2457.txt"] == nil)
        #expect(try box.names() == ["proj", "proj.zip"])
    }

    // MARK: agreeing with the system's tools

    @Test func whatDittoMakesExtractsLikeDittoDoes() throws {
        let box = try Sandbox()
        try box.file("src/fonts/Inter/Inter.ttf", String(repeating: "T", count: 90_000))
        try box.file("src/fonts/LICENSE.txt", "license")
        try box.file("src/fonts/Nämé with spaces & ünïcode.txt", "u")
        try FileManager.default.createSymbolicLink(atPath: box.url("src/fonts/current").path, withDestinationPath: "LICENSE.txt")
        try Sandbox.run("/bin/chmod", ["755", box.url("src/fonts/LICENSE.txt").path])
        try Sandbox.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", box.url("src/fonts").path, box.url("fonts.zip").path])

        // ours
        try box.folder("ours")
        let result = ops.extract(box.url("fonts.zip"), into: box.url("ours"))
        #expect(result.failures.isEmpty, "\(result.failures)")
        // the reference
        try box.folder("theirs")
        try Sandbox.run("/usr/bin/ditto", ["-x", "-k", box.url("fonts.zip").path, box.url("theirs").path])
        #expect(try tree(box.url("ours/fonts")) == tree(box.url("theirs/fonts")))
        var a = stat(), b = stat()
        lstat(box.url("ours/fonts/LICENSE.txt").path, &a)
        lstat(box.url("theirs/fonts/LICENSE.txt").path, &b)
        #expect(a.st_mode & 0o777 == b.st_mode & 0o777)

        // and the listing sees exactly what ditto put in (no ._ files, no __MACOSX)
        let listing = try ZipReader.list(url: box.url("fonts.zip"), limit: 100)
        #expect(listing.entries.contains { $0.name == "fonts/Inter/Inter.ttf" && $0.size == 90_000 })
        #expect(listing.entries.allSatisfy { !$0.isMacMetadata })
    }

    @Test func whatZipMakesExtractsToo() throws {
        let box = try Sandbox()
        try box.file("src/a.txt", String(repeating: "a", count: 50_000))
        try box.file("src/sub/b.txt", "b")
        let status = try Sandbox.run("/bin/sh", ["-c", "cd '\(box.url("src").path)' && /usr/bin/zip -qr '\(box.url("z.zip").path)' ."])
        #expect(status.isEmpty, "\(status)")
        let result = ops.extract(box.url("z.zip"), into: box.root)
        #expect(result.failures.isEmpty, "\(result.failures)")
        #expect(try tree(box.url("z")).filter { $0.value.hasPrefix("file:") }.count == 2)
    }

    // MARK: naming

    @Test func folderNamesAfterTheArchive() {
        #expect(ZipExtractor.folderName(forArchive: "fonts.zip") == "fonts")
        #expect(ZipExtractor.folderName(forArchive: "Site.v2.zip") == "Site.v2")
        #expect(ZipExtractor.folderName(forArchive: "app.jar") == "app")
        #expect(ZipExtractor.folderName(forArchive: "noextension") == "noextension")
        #expect(ZipExtractor.folderName(forArchive: ".zip") == "Archive")
    }

    // MARK: undo

    @Test func undoSendsTheExtractedFolderToTheTrashAndRedoBringsItBack() throws {
        let w = try UndoEngineTests.World()
        let zip = w.box.url("pack.zip")
        var builder = ZipBuilder()
        builder.file("pack/a.txt", "a")
        builder.file("pack/b/c.txt", "c", deflate: true)
        try builder.write(to: zip)
        let result = w.ops.extract(zip, into: w.box.root)
        let record = w.record(.extract, result.items)
        #expect(try w.box.names() == ["Trash", "pack", "pack.zip"])

        let undone = w.undo(record)
        #expect(undone.failures.isEmpty, "\(undone.failures)")
        #expect(try w.box.names() == ["Trash", "pack.zip"] && w.box.names("Trash") == ["pack"], "the folder went to the Trash, the archive stayed")
        let redone = w.redo(undone.record)
        let afterRedo = try w.box.names()
        #expect(redone.failures.isEmpty && afterRedo == ["Trash", "pack", "pack.zip"])
        #expect(try w.box.text("pack/b/c.txt") == "c")
    }

    @Test func undoRefusesAFolderTheUserHasWorkedInSince() throws {
        let w = try UndoEngineTests.World()
        let zip = w.box.url("pack.zip")
        var builder = ZipBuilder()
        builder.file("pack/a.txt", "a")
        try builder.write(to: zip)
        let record = w.record(.extract, w.ops.extract(zip, into: w.box.root).items)
        try w.box.file("pack/my-own-work.txt", "precious")
        let undone = w.undo(record)
        let kept = try w.box.text("pack/my-own-work.txt")
        #expect(undone.failures.count == 1 && kept == "precious", "work done inside it is never thrown away")
    }

    @Test func extractHasItsOwnWordsInTheEditMenu() {
        let item = JournalItem(from: URL(fileURLWithPath: "/a/fonts.zip"), to: URL(fileURLWithPath: "/a/fonts"))
        #expect(UndoWording.actionName(op: .extract, items: [item]) == "Extract of “fonts.zip”")
        #expect(UndoWording.plainName(op: .extract) == "extract")
    }
}
