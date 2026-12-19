import AppKit
import E2EKit
import Foundation
import Testing
import UniformTypeIdentifiers

/// NB5b — Super Drop: Mac apps, links, Finder tags and Mac-only data arrive as they are. Real apps (each its own user data, home and computer name) over
/// a real TLS line on loopback, like NB4's / NB5's. **Windows is not built**: a Mac that applies Windows' rules (`SE_SUPERDROP_RECEIVER_RULES=windows`, e2e
/// only) stands in for it — it keeps what it cannot apply in ONE attribute, `app.superexplorer.superdrop.mac`, and sends back only that. A sender that means
/// harm is `SE_SUPERDROP_HOSTILE_SENDER=1` (e2e only). The refusal of hostile lists (too big, too many, bad names, a link out of its item) needs a lying sender
/// and is proved in CoreTests (`NB5b_SuperDropMacDataTests`, `samples/macdata.json`).
@Suite("NB5b · Super Drop: Mac apps, links, tags and Mac data arrive as they are", .serialized)
struct NB5b_SuperDropMacDataTests {
    typealias Many = SuperDropManyFilesTests
    typealias Computer = SuperDropSendTests.Computer

    static let freeSpace = "50000000000"
    static let macEnv = ["SE_SUPERDROP_FREE_BYTES": freeSpace]
    static let windowsEnv = ["SE_SUPERDROP_FREE_BYTES": freeSpace, "SE_SUPERDROP_RECEIVER_RULES": "windows"]
    static let tagsAttribute = "com.apple.metadata:_kMDItemUserTags"
    static let finderInfo = "com.apple.FinderInfo"
    static let comment = "com.apple.metadata:kMDItemFinderComment"
    static let resourceFork = "com.apple.ResourceFork"
    static let quarantine = "com.apple.quarantine"
    static let ignored: Set<String> = ["com.apple.provenance", "com.apple.macl", "com.apple.quarantine"]
    static let hiddenFlag: UInt32 = 0x8000
    static let lockedFlag: UInt32 = 0x2

    // MARK: disk helpers

    static func write(_ text: String, to path: String, mode: mode_t? = nil) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        if let mode { chmod(path, mode) }
    }

    static func attributeNames(_ path: String) -> [String] {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        guard listxattr(path, &buffer, size, XATTR_NOFOLLOW) == size else { return [] }
        return buffer.split(separator: 0).map { String(cString: Array($0) + [0]) }
    }

    static func attribute(_ name: String, of path: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    static func setAttribute(_ name: String, _ value: Data, on path: String) throws {
        let status = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, 0) }
        if status != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    static func info(_ path: String) -> stat {
        var info = stat()
        lstat(path, &info)
        return info
    }

    static func setFlags(_ path: String, add: UInt32) {
        lchflags(path, info(path).st_flags | add)
    }

    /// Every attribute that is the file's own (what a transfer must keep): the system's marks are left out on both sides.
    static func kept(_ path: String) -> [String: Data] {
        var result: [String: Data] = [:]
        for name in attributeNames(path) where !ignored.contains(name) { result[name] = attribute(name, of: path) }
        return result
    }

    enum Entry: Equatable, CustomStringConvertible {
        case folder(mode: Int)
        case file(mode: Int, sha: String)
        case link(String)
        var description: String {
            switch self {
            case .folder(let mode): "folder \(String(mode, radix: 8))"
            case .file(let mode, let sha): "file \(String(mode, radix: 8)) \(sha.prefix(8))"
            case .link(let target): "link -> \(target)"
            }
        }
    }

    /// The tree under `root`, keyed by the bytes of each relative path, with what must arrive unchanged: kind, permission bits, content (links: where they point).
    static func snapshot(_ root: String) -> [[UInt8]: Entry] {
        var result: [[UInt8]: Entry] = [:]
        func add(_ relative: String) {
            let full = relative.isEmpty ? root : (root as NSString).appendingPathComponent(relative)
            let info = info(full)
            let mode = Int(info.st_mode & 0o777)
            let entry: Entry
            switch info.st_mode & S_IFMT {
            case S_IFLNK: entry = .link((try? FileManager.default.destinationOfSymbolicLink(atPath: full)) ?? "?")
            case S_IFDIR: entry = .folder(mode: mode)
            default: entry = .file(mode: mode, sha: SuperDropSendTests.sha256(ofFileAt: full) ?? "unreadable")
            }
            result[Array(relative.utf8)] = entry
        }
        add("")
        if let enumerator = FileManager.default.enumerator(atPath: root) { for case let relative as String in enumerator { add(relative) } }
        return result
    }

    /// Clear the locked flag everywhere under `paths`, so a fixture can be deleted.
    static func unlock(_ paths: [String]) {
        for path in paths {
            lchflags(path, info(path).st_flags & ~lockedFlag)
            guard let enumerator = FileManager.default.enumerator(atPath: path) else { continue }
            for case let relative as String in enumerator {
                let full = (path as NSString).appendingPathComponent(relative)
                let flags = info(full).st_flags
                if flags & lockedFlag != 0 { lchflags(full, flags & ~lockedFlag) }
            }
        }
    }

    static func unlockAll(_ net: SuperDropSendTests.Net) {
        unlock(net.homes.flatMap { [$0.path("Documents"), $0.path("Downloads")] })
    }

    /// Run a program and read what it prints; a program that does not end in 20 s is ended (by its own pid), never waited for for ever.
    static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "\(error)") }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        let pid = process.processIdentifier
        timer.schedule(deadline: .now() + 20)
        timer.setEventHandler { kill(pid, SIGKILL) }
        timer.resume()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func codesignVerifies(_ app: String) -> (ok: Bool, output: String) {
        let result = run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app])
        return (result.status == 0, result.output)
    }

    /// A small app with a framework: `Versions/A`, `Versions/Current -> A`, the framework's top-level links into `Current`, an executable (0755) and a
    /// script, ad-hoc signed — what a developer's app looks like, and what a plain copy breaks when it flattens a link or loses an x bit.
    static func makeDemoApp(in folder: String, name: String = "Demo.app") throws -> String {
        let app = (folder as NSString).appendingPathComponent(name)
        let fm = FileManager.default
        let framework = app + "/Contents/Frameworks/Foo.framework"
        try fm.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: app + "/Contents/Resources", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: framework + "/Versions/A/Resources", withIntermediateDirectories: true)
        try fm.copyItem(atPath: "/usr/bin/true", toPath: app + "/Contents/MacOS/Demo")
        try fm.copyItem(atPath: "/usr/bin/false", toPath: framework + "/Versions/A/Foo")
        chmod(app + "/Contents/MacOS/Demo", 0o755)
        chmod(framework + "/Versions/A/Foo", 0o755)
        try write("#!/bin/sh\necho helper\n", to: app + "/Contents/Resources/helper.sh", mode: 0o755)
        func plist(_ id: String, _ executable: String, _ type: String) -> String {
            """
            <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\
            <plist version="1.0"><dict><key>CFBundleExecutable</key><string>\(executable)</string><key>CFBundleIdentifier</key><string>\(id)</string>\
            <key>CFBundleName</key><string>\(executable)</string><key>CFBundlePackageType</key><string>\(type)</string><key>CFBundleVersion</key><string>1</string></dict></plist>
            """
        }
        try write(plist("test.nb5b.demo", "Demo", "APPL"), to: app + "/Contents/Info.plist")
        try write(plist("test.nb5b.foo", "Foo", "FMWK"), to: framework + "/Versions/A/Resources/Info.plist")
        try fm.createSymbolicLink(atPath: framework + "/Versions/Current", withDestinationPath: "A")
        try fm.createSymbolicLink(atPath: framework + "/Foo", withDestinationPath: "Versions/Current/Foo")
        try fm.createSymbolicLink(atPath: framework + "/Resources", withDestinationPath: "Versions/Current/Resources")
        let signed = run("/usr/bin/codesign", ["-s", "-", "--force", "--deep", app])
        try #require(signed.status == 0, "codesign: \(signed.output)")
        let check = codesignVerifies(app)
        try #require(check.ok, "the fixture itself must verify: \(check.output)")
        return app
    }

    static func tag(_ path: String, _ raws: [String]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: raws, format: .binary, options: 0)
        try setAttribute(tagsAttribute, data, on: path)
    }

    static func finderComment(_ text: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: text, format: .binary, options: 0)
    }

    static func setDates(_ path: String, created: Date, modified: Date) throws {
        var values = URLResourceValues()
        values.creationDate = created
        var url = URL(fileURLWithPath: path)
        try url.setResourceValues(values)
        var later = URLResourceValues()
        later.contentModificationDate = modified
        try url.setResourceValues(later)
    }

    // MARK: the fixture of Mac data

    static let created = Date(timeIntervalSince1970: 1_577_966_400)  // 2020-01-02
    static let modified = Date(timeIntervalSince1970: 1_614_859_200)  // 2021-03-04
    /// A real resource fork with one `icns` resource (a 128-point PNG of a yellow disc on purple), the way a custom folder icon is stored: with the folder's FinderInfo flag
    /// the system draws it, so the picture of the receiver's list shows the icon that arrived and not a plain folder. (Quick Look's icon of the folder was compared with a plain one by hand.)
    static let iconFork: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemPurple.setFill()
        NSRect(x: 0, y: 0, width: 128, height: 128).fill()
        NSColor.systemYellow.setFill()
        NSBezierPath(ovalIn: NSRect(x: 24, y: 24, width: 80, height: 80)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let png = rep.representation(using: .png, properties: [:])!
        func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 255), UInt8(v & 255)] }
        let element = Data("ic07".utf8) + Data(be32(png.count + 8)) + png
        let icns = Data("icns".utf8) + Data(be32(element.count + 8)) + element
        let dataLength = 4 + icns.count
        let header = be32(256) + be32(256 + dataLength) + be32(dataLength) + be32(50) + [UInt8](repeating: 0, count: 240)
        var map = Array(header[0..<16]) + be32(0) + be16(0) + be16(0) + be16(28) + be16(50)  // copy of the header, next map, file ref, attributes, type list at 28, names at 50
        map += be16(0) + Array("icns".utf8) + be16(0) + be16(10)  // one type, one resource, its reference list 10 bytes into the type list
        map += be16(-16455 & 0xFFFF) + be16(0xFFFF) + [0, 0, 0, 0] + be32(0)  // id -16455 (the custom icon), no name, data at 0
        return Data(header) + Data(be32(icns.count)) + icns + Data(map)
    }()
    /// 100,000 bytes more on the same file: a second big attribute, so the stream carries two and crosses many frames.
    static let blob = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    static let blobName = "user.nb5b.payload"
    static let folderInfo = Data([0, 0, 0, 0, 0, 0, 0, 0, 0x04, 0x00] + [UInt8](repeating: 0, count: 22))

    struct MacFixture {
        var root: String
        var items: [String]
        var tagged: String
        var comment: String
        var hidden: String
        var locked: String
        var script: String
        var iconFolder: String
        var iconFile: String
        var alias: String
        var links: String
        var app: String
    }

    /// The Documents of a sender: an app, a tagged and commented file, a hidden and a locked file, a script, a folder with a custom icon, an alias and a folder
    /// of links (two that stay in their item, one that leaves it).
    static func makeMacData(in documents: String) throws -> MacFixture {
        let tagged = (documents as NSString).appendingPathComponent("Tagged report.txt")
        try write("report \(UUID().uuidString)", to: tagged)
        try tag(tagged, ["Red\n6", "Urgent\n6"])
        try setAttribute(comment, try finderComment("Check the totals on page 2"), on: tagged)
        try setDates(tagged, created: created, modified: modified)

        let hidden = (documents as NSString).appendingPathComponent("Hidden notes.txt")
        try write("hidden \(UUID().uuidString)", to: hidden)
        try setDates(hidden, created: created, modified: modified)
        setFlags(hidden, add: hiddenFlag)

        let locked = (documents as NSString).appendingPathComponent("Locked contract.txt")
        try write("locked \(UUID().uuidString)", to: locked)
        try setDates(locked, created: created, modified: modified)
        setFlags(locked, add: lockedFlag)

        let script = (documents as NSString).appendingPathComponent("run.sh")
        try write("#!/bin/sh\necho script-ran\n", to: script, mode: 0o755)

        let iconFolder = (documents as NSString).appendingPathComponent("Icons")
        let iconFile = iconFolder + "/Icon\r"
        try FileManager.default.createDirectory(atPath: iconFolder, withIntermediateDirectories: true)
        try write("inside the folder", to: iconFolder + "/inside.txt")
        FileManager.default.createFile(atPath: iconFile, contents: nil)
        try setAttribute(resourceFork, iconFork, on: iconFile)
        try setAttribute(blobName, blob, on: iconFile)
        try setAttribute(finderInfo, Data([0, 0, 0, 0, 0, 0, 0, 0, 0x40, 0x00] + [UInt8](repeating: 0, count: 22)), on: iconFile)
        setFlags(iconFile, add: hiddenFlag)
        try setAttribute(finderInfo, folderInfo, on: iconFolder)

        let alias = (documents as NSString).appendingPathComponent("Tagged report alias")
        let bookmark = try URL(fileURLWithPath: tagged).bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: URL(fileURLWithPath: alias))

        let links = (documents as NSString).appendingPathComponent("Links")
        try write("version A \(UUID().uuidString)", to: links + "/A/file.txt")
        try write("one", to: links + "/lib/libfoo.1.dylib")
        try FileManager.default.createSymbolicLink(atPath: links + "/Current", withDestinationPath: "A")
        try FileManager.default.createSymbolicLink(atPath: links + "/lib/libfoo.dylib", withDestinationPath: "libfoo.1.dylib")
        try FileManager.default.createSymbolicLink(atPath: links + "/outside", withDestinationPath: "../Tagged report.txt")

        let app = try makeDemoApp(in: documents)
        let items = [app, tagged, hidden, locked, script, iconFolder, alias, links]
        return MacFixture(
            root: documents, items: items, tagged: tagged, comment: tagged, hidden: hidden, locked: locked, script: script, iconFolder: iconFolder,
            iconFile: iconFile, alias: alias, links: links, app: app)
    }

    static func send(_ anna: Computer, _ office: Computer, paths: [String], accept: Bool = true) async throws {
        let officeID = try await office.id()
        try await Many.send(from: anna, to: officeID, paths: paths)
        try await office.app.waitUntil(timeout: 30, "the question") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
        if accept { _ = try await office.app.command("superdrop.test.accept") }
    }

    static func waitSaved(_ anna: Computer, _ office: Computer, timeout: Double = 90) async throws {
        try await office.app.waitUntil(timeout: timeout, "saved") { Many.incoming($0)["state"].string == "saved" }
        try await anna.app.waitUntil(timeout: 30, "sent") { Many.outgoing($0)["state"].string == "sent" }
    }

    // MARK: 1 · a Mac app, Mac to Mac

    @Test("Mac to Mac: an app with a framework arrives as an app: links stay links, executable bits stay, codesign --verify --deep --strict passes and the program runs; a system app arrives identical")
    func appsArriveAsApps() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        defer { Self.unlockAll(net) }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: Self.macEnv, b: Self.macEnv)
        do {
            let documents = anna.home.path("Documents")
            let demo = try Self.makeDemoApp(in: documents)
            let system = "/System/Applications/Calculator.app"
            try await Self.send(anna, office, paths: [demo, system])
            let asked = try await Many.incoming(office.app.state())
            #expect(asked["top"].int == 2)
            try await Self.waitSaved(anna, office)

            // the hand-made app: the very same tree, links as links, x bits kept, and macOS accepts the seal
            let got = office.home.path("Downloads/Demo.app")
            let sent = Self.snapshot(demo)
            let arrived = Self.snapshot(got)
            #expect(arrived == sent, "the same kinds, modes, contents and link targets")
            #expect(arrived[Array("Contents/Frameworks/Foo.framework/Versions/Current".utf8)] == .link("A"))
            #expect(arrived[Array("Contents/Frameworks/Foo.framework/Foo".utf8)] == .link("Versions/Current/Foo"))
            if case .file(let mode, _)? = arrived[Array("Contents/MacOS/Demo".utf8)] { #expect(mode == 0o755, "the program stays executable") } else { Issue.record("no executable") }
            let check = Self.codesignVerifies(got)
            #expect(check.ok, "codesign --verify --deep --strict on the received app: \(check.output)")
            // never executed here: the receiver's quarantine mark makes the system ask the person first, and a test has nobody to ask
            #expect(access(got + "/Contents/MacOS/Demo", X_OK) == 0, "the program can be executed (a plain copy that lost its x bit could not)")
            #expect(access(got + "/Contents/Resources/helper.sh", X_OK) == 0)
            let values = try URL(fileURLWithPath: got).resourceValues(forKeys: [.contentTypeKey, .isPackageKey])
            #expect(values.isPackage == true)
            #expect(values.contentType?.conforms(to: .applicationBundle) == true, "Kind: Application (\(String(describing: values.contentType)))")
            #expect(Self.attribute(Self.quarantine, of: got) != nil, "marked as downloaded from outside: the system asks before it opens")

            // a system app: the same tree and the same icon (a plain copy of an Apple app never passes codesign --strict: its seal has rules
            // a copy cannot keep, even with cp -R — measured on Calculator, Stickies, TextEdit, Chess and Dictionary — so it is compared byte for byte)
            let copy = office.home.path("Downloads/Calculator.app")
            #expect(Self.snapshot(copy) == Self.snapshot(system), "a system app arrives identical")
            let icons = (try? FileManager.default.contentsOfDirectory(atPath: copy + "/Contents/Resources").filter { $0.hasSuffix(".icns") }) ?? []
            #expect(!icons.isEmpty, "it has its icon: \(icons)")
            #expect(try URL(fileURLWithPath: copy).resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .applicationBundle) == true)
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Demo.app", "Calculator.app"]), "\(office.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 2 · tags and Mac data, Mac to Mac

    @Test("Mac to Mac: tags (standard and a custom colour), the Finder comment, a custom-icon folder, hidden, locked, both dates, a 0755 script, an alias and the links inside an item arrive as they are; a link out of its item is left out and counted", arguments: [Appearance.light, Appearance.dark])
    func macDataArrives(appearance: Appearance) async throws {
        let suffix = appearance == .dark ? "-dark" : ""
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        defer { Self.unlockAll(net) }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: Self.macEnv, b: Self.macEnv, appearance: appearance)
        do {
            let documents = anna.home.path("Documents")
            let fx = try Self.makeMacData(in: documents)
            try await Self.send(anna, office, paths: fx.items, accept: false)

            // the question says what stays at home
            try await office.app.waitUntil(timeout: 20, "the card names the link left out") {
                Many.incoming($0)["links"].int == 1
            }
            let els = try await office.app.elements()
            let cardLine = try #require(els.first { $0.identifier == "superdrop.question.map.links" }, "\(els.identifiers(withPrefix: "superdrop.question"))")
            #expect((cardLine.label + " " + cardLine.value + " " + cardLine.identifier).contains("1 link was not sent") || cardLine.label.contains("1 link was not sent") || cardLine.value.contains("1 link was not sent"), "\(cardLine.label) / \(cardLine.value)")
            _ = try await office.app.command("superdrop.test.accept")
            try await Self.waitSaved(anna, office)

            let downloads = office.home.path("Downloads")
            func got(_ name: String) -> String { (downloads as NSString).appendingPathComponent(name) }

            // tags: raw bytes (so the custom colour of "Urgent" is kept) and what the receiver's list shows
            let tagged = got("Tagged report.txt")
            #expect(Tagging.raw(tagged) == ["Red\n6", "Urgent\n6"], "\(Tagging.raw(tagged))")
            #expect(Self.attribute(Self.comment, of: tagged) == Self.attribute(Self.comment, of: fx.tagged), "the Finder comment")
            #expect(Self.kept(tagged) == Self.kept(fx.tagged), "every attribute of the file, byte for byte")
            let report = try URL(fileURLWithPath: tagged).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            #expect(abs((report.creationDate ?? .distantPast).timeIntervalSince(Self.created)) < 1.5, "created: \(String(describing: report.creationDate))")
            #expect(abs((report.contentModificationDate ?? .distantPast).timeIntervalSince(Self.modified)) < 1.5, "modified: \(String(describing: report.contentModificationDate))")
            #expect(SuperDropSendTests.sha256(ofFileAt: tagged) == SuperDropSendTests.sha256(ofFileAt: fx.tagged))
            #expect(Self.attribute(Self.quarantine, of: tagged) != nil, "the receiver's own mark")

            // hidden, locked
            #expect(Self.info(got("Hidden notes.txt")).st_flags & Self.hiddenFlag != 0, "hidden stays hidden")
            #expect(Self.info(got("Locked contract.txt")).st_flags & Self.lockedFlag != 0, "locked stays locked")
            #expect(Self.info(got("Locked contract.txt")).st_flags & Self.hiddenFlag == 0)
            let lockedDates = try URL(fileURLWithPath: got("Locked contract.txt")).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            #expect(abs((lockedDates.contentModificationDate ?? .distantPast).timeIntervalSince(Self.modified)) < 1.5, "a locked file still has its date")
            #expect(abs((lockedDates.creationDate ?? .distantPast).timeIntervalSince(Self.created)) < 1.5)

            // the script
            #expect(Self.info(got("run.sh")).st_mode & 0o777 == 0o755)
            #expect(access(got("run.sh"), X_OK) == 0, "the script can be executed (never run here: it carries the receiver's quarantine mark)")
            #expect(Self.attribute(Self.quarantine, of: got("run.sh")) != nil)

            // the folder with its own icon
            let icons = got("Icons")
            #expect(Self.attribute(Self.finderInfo, of: icons) == Self.folderInfo, "the folder's FinderInfo flag (custom icon)")
            let iconFile = icons + "/Icon\r"
            #expect(FileManager.default.fileExists(atPath: iconFile), "Icon\\r has its Mac name again: \((try? FileManager.default.contentsOfDirectory(atPath: icons)) ?? [])")
            #expect(Self.attribute(Self.resourceFork, of: iconFile) == Self.iconFork, "the resource fork (the picture)")
            #expect(Self.attribute(Self.blobName, of: iconFile) == Self.blob, "a second big attribute of 100,000 bytes after it in the same stream")
            #expect(Self.info(iconFile).st_flags & Self.hiddenFlag != 0)
            #expect(Self.kept(iconFile) == Self.kept(fx.iconFile))

            // an alias is still an alias
            let alias = got("Tagged report alias")
            #expect(try URL(fileURLWithPath: alias).resourceValues(forKeys: [.isAliasFileKey]).isAliasFile == true, "a Finder alias arrives as an alias")
            #expect(Self.kept(alias) == Self.kept(fx.alias))
            #expect(SuperDropSendTests.sha256(ofFileAt: alias) == SuperDropSendTests.sha256(ofFileAt: fx.alias))

            // the links: the two inside the item stay links, the one that leaves it is not there
            let links = Self.snapshot(got("Links"))
            #expect(links[Array("Current".utf8)] == .link("A"))
            #expect(links[Array("lib/libfoo.dylib".utf8)] == .link("libfoo.1.dylib"))
            #expect(links[Array("outside".utf8)] == nil, "a link that points out of its item is never sent")
            #expect(links[Array("A/file.txt".utf8)] != nil && links[Array("lib/libfoo.1.dylib".utf8)] != nil)

            // the app too
            #expect(Self.snapshot(got("Demo.app")) == Self.snapshot(fx.app))
            #expect(Self.codesignVerifies(got("Demo.app")).ok)

            // what both sides say
            #expect(try await Many.incoming(office.app.state())["links"].int == 1)
            #expect(try await Many.outgoing(anna.app.state())["links"].int == 1)
            let officeID = try await office.id()
            let senderEls = try await anna.app.elements()
            let row = try #require(senderEls.first { $0.identifier == "superdrop.links:\(officeID)" }, "\(senderEls.identifiers(withPrefix: "superdrop."))")
            #expect((row.label + " " + row.value).contains("1 link was not sent"), "\(row.label) / \(row.value)")
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: Set(fx.items.map { ($0 as NSString).lastPathComponent })), "\(office.downloadsListing())")

            // the receiver's list: dots beside the tagged file, the folder, the app (flat in the VM: no glass)
            _ = try await office.app.setFrame(CGRect(x: 60, y: 60, width: 1400, height: 700))
            _ = try await office.app.command("tab.previous")   // the first tab is a plain file list; the map's tab is left as it is
            try await office.app.waitUntil("the first tab shows") { $0.pane.path == office.home.path }
            _ = try await office.app.command("go.downloads")
            try await office.app.key("cmd+2")
            try await office.app.waitUntil("the pane shows the list") { $0.pane.viewMode == "list" }
            _ = try await office.app.command("list.column.tags")
            try await office.app.waitUntil(timeout: 30, "the list draws a tag dot beside the tagged file") { state in
                state.feature("list")["accessories"].strings.contains("Tagged report.txt")
            }
            try await office.app.screenshot("NB5b-tags-arrived\(suffix)")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 3 · Mac -> Windows rules -> Mac

    @Test("Mac to a computer with Windows' rules and back: the app, the tags, the comment, the icon folder (Icon\\r is Icon_ there) and the links come back as they left")
    func roundTrip() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        defer { Self.unlockAll(net) }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: Self.macEnv, b: Self.windowsEnv)
        do {
            let documents = anna.home.path("Documents")
            let fx = try Self.makeMacData(in: documents)
            // the locked file stays out of this one: Windows' read-only flag is what "locked" is there
            let paths = [fx.app, fx.tagged, fx.iconFolder, fx.script, fx.links, fx.alias]
            try await Self.send(anna, office, paths: paths)
            try await Self.waitSaved(anna, office)

            // there: only what Windows can apply is applied; the rest is kept in one place and nothing in it does anything
            let there = office.home.path("Downloads")
            let theirTagged = there + "/Tagged report.txt"
            #expect(Self.attribute(Self.tagsAttribute, of: theirTagged) == nil, "no Finder tags on the other system")
            #expect(Self.attribute(SuperDropMacStreamName.attribute, of: theirTagged) != nil, "kept in its one place")
            #expect(Self.info(there + "/run.sh").st_mode & 0o777 == 0o755 || Self.info(there + "/run.sh").st_mode & 0o777 == 0o644)
            #expect(FileManager.default.fileExists(atPath: there + "/Icons/Icon_"), "Icon\\r has a Windows name there: \((try? FileManager.default.contentsOfDirectory(atPath: there + "/Icons")) ?? [])")
            #expect(Self.attribute(Self.finderInfo, of: there + "/Icons") == nil)
            let theirLink = Self.info(there + "/Links/Current")
            #expect(theirLink.st_mode & S_IFMT == S_IFREG, "a link is a small file on a system that has none")

            // and back: the other computer sends it all to the first
            let annaID = try await anna.id()
            let back = paths.map { there + "/" + ($0 as NSString).lastPathComponent }
            try await Many.send(from: office, to: annaID, paths: back)
            try await anna.app.waitUntil(timeout: 30, "ANNA-MBP is asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
            _ = try await anna.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 90, "saved at home") { Many.incoming($0)["state"].string == "saved" }

            let home = anna.home.path("Downloads")
            #expect(Self.snapshot(home + "/Demo.app") == Self.snapshot(fx.app), "the app: the same tree, links as links, x bits")
            #expect(Self.codesignVerifies(home + "/Demo.app").ok, "and macOS accepts it")
            let tagged = home + "/Tagged report.txt"
            #expect(Tagging.raw(tagged) == ["Red\n6", "Urgent\n6"], "the tags are back, custom colour included")
            #expect(Self.kept(tagged) == Self.kept(fx.tagged), "every attribute is back")
            let dates = try URL(fileURLWithPath: tagged).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            #expect(abs((dates.creationDate ?? .distantPast).timeIntervalSince(Self.created)) < 1.5)
            #expect(abs((dates.contentModificationDate ?? .distantPast).timeIntervalSince(Self.modified)) < 1.5)
            let icons = home + "/Icons"
            #expect(FileManager.default.fileExists(atPath: icons + "/Icon\r"), "Icon\\r has its Mac name again: \((try? FileManager.default.contentsOfDirectory(atPath: icons)) ?? [])")
            #expect(!FileManager.default.fileExists(atPath: icons + "/Icon_"))
            #expect(Self.attribute(Self.resourceFork, of: icons + "/Icon\r") == Self.iconFork)
            #expect(Self.attribute(Self.finderInfo, of: icons) == Self.folderInfo)
            let links = Self.snapshot(home + "/Links")
            #expect(links[Array("Current".utf8)] == .link("A"), "links are links again")
            #expect(links[Array("lib/libfoo.dylib".utf8)] == .link("libfoo.1.dylib"))
            #expect(Self.info(home + "/run.sh").st_mode & 0o777 == 0o755)
            #expect(try URL(fileURLWithPath: home + "/Tagged report alias").resourceValues(forKeys: [.isAliasFileKey]).isAliasFile == true)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: 4 · a sender that means harm

    @Test("A hostile sender's quarantine mark, setuid / setgid / sticky bits and group-writable modes are never applied: the receiver's own mark is on every file and folder")
    func hostileMacData() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        defer { Self.unlockAll(net) }
        let (anna, office) = try await SuperDropSendTests.pair(&net, a: Self.macEnv.merging(["SE_SUPERDROP_HOSTILE_SENDER": "1"]) { $1 }, b: Self.macEnv)
        do {
            let documents = anna.home.path("Documents")
            let folder = (documents as NSString).appendingPathComponent("Harmless")
            try Self.write("a", to: folder + "/a.txt")
            try Self.write("b", to: folder + "/Sub/b.sh", mode: 0o755)
            try await Self.send(anna, office, paths: [folder])
            try await Self.waitSaved(anna, office)

            let root = office.home.path("Downloads/Harmless")
            let all = ["", "a.txt", "Sub", "Sub/b.sh"].map { $0.isEmpty ? root : root + "/" + $0 }
            for path in all {
                let mode = Self.info(path).st_mode
                #expect(mode & 0o7000 == 0, "no setuid, setgid or sticky bit: \(path) \(String(mode & 0o7777, radix: 8))")
                #expect(mode & 0o022 == 0, "not writable by group or others: \(path) \(String(mode & 0o7777, radix: 8))")
                #expect(mode & 0o600 == 0o600, "the receiver can always use what it got")
                let mark = Self.attribute(Self.quarantine, of: path).map { String(decoding: $0, as: UTF8.self) }
                #expect(mark != nil && mark?.contains("Evil") == false, "the receiver's own quarantine mark, never the sender's: \(path) \(String(describing: mark))")
                #expect(Self.attribute("com.apple.macl", of: path) != Data([1, 2, 3]), "a system attribute from the other computer is dropped: \(path)")
                let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED)
                #expect(acl == nil, "no ACL: \(path)")
                if let acl { acl_free(UnsafeMutableRawPointer(acl)) }
            }
            #expect(SuperDropSendTests.sha256(ofFileAt: root + "/a.txt") == SuperDropSendTests.sha256(ofFileAt: folder + "/a.txt"))
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }
}

/// The stand-in's one attribute (rule book §12.8).
enum SuperDropMacStreamName { static let attribute = "app.superexplorer.superdrop.mac" }
