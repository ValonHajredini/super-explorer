import E2EKit
import Foundation
import Testing

/// NB5 — Super Drop: every name and every size arrives safely on the other system. Real apps (each its own user data, home and computer name) over
/// a real TLS line on loopback, like NB4's. **Windows is not built**: a Mac receiver that applies Windows' name rules (`SE_SUPERDROP_RECEIVER_RULES=windows`,
/// e2e only) stands in for the computer, and the rules themselves are proved on vectors both apps run (CoreTests `NB5_SuperDropNamesTests`, `names.json`).
@Suite("NB5 · Super Drop: names and sizes arrive safely on the other system", .serialized)
struct NB5_SuperDropNamesTests {
    typealias Many = SuperDropManyFilesTests
    typealias Computer = SuperDropSendTests.Computer

    // MARK: helpers

    /// The tree under `root` keyed by the **bytes** of each relative path (a Swift `String` compares NFC and NFD as equal, which is exactly what must not hide a difference here).
    static func byteTree(_ root: String) -> [[UInt8]: String] {
        var result: [[UInt8]: String] = [:]
        guard let enumerator = FileManager.default.enumerator(atPath: root) else { return result }
        for case let relative as String in enumerator {
            let full = (root as NSString).appendingPathComponent(relative)
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: full, isDirectory: &isDir)
            result[Array(relative.utf8)] = isDir.boolValue ? "dir" : SuperDropSendTests.sha256(ofFileAt: full) ?? "unreadable"
        }
        return result
    }

    static func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    static func names(_ value: JSONValue) -> [String: String] {
        var result: [String: String] = [:]
        for pair in value["list"].array { if let from = pair["from"].string, let to = pair["to"].string { result[from] = to } }
        return result
    }

    static func pairWith(_ net: inout SuperDropSendTests.Net, receiverEnv: [String: String], senderEnv: [String: String] = [:], appearance: Appearance = .light) async throws -> (Computer, Computer) {
        try await SuperDropSendTests.pair(&net, a: senderEnv, b: receiverEnv, appearance: appearance)
    }

    static func sendAndAccept(_ anna: Computer, _ office: Computer, paths: [String]) async throws {
        let officeID = try await office.id()
        try await Many.send(from: anna, to: officeID, paths: paths)
        try await office.app.waitUntil(timeout: 30, "OFFICE-PC is asked") { Many.incoming($0)["state"].string == "asking" }
    }

    // MARK: Mac to Mac, byte for byte

    @Test("Mac to Mac: names with a colon, emoji, a decomposed é, double spaces and a nested .gitignore arrive byte for byte, no report on either side; a top-level .env loses its dot and says so")
    func macToMacIsByteForByte() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        do {
            let documents = anna.home.path("Documents")
            let mix = (documents as NSString).appendingPathComponent("Mix")
            let hard = [
                "Report: 3?.pdf", "emoji 😀🎉 family 👨‍👩‍👧.txt", "cafe\u{301}.txt", "double  space  .txt", "back\\slash*star.txt", "Straße.txt", "NUL.txt",
                "Project/.gitignore", "Project/.env.local", "Project/sub/ünï.txt", "ends with dot.",
            ]
            for name in hard { try Self.write("content of \(name) \(UUID().uuidString)", to: (mix as NSString).appendingPathComponent(name)) }
            let officeID = try await office.id()
            try await Many.send(from: anna, to: officeID, paths: [mix])
            try await office.app.waitUntil(timeout: 30, "asked") { Many.incoming($0)["state"].string == "asking" }
            let asked = try await Many.incoming(office.app.state())
            #expect(asked["names"] == .null, "nothing will be changed on a Mac")
            #expect(try await office.app.elements().identifiers(withPrefix: "superdrop.question.map.names").isEmpty)
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 60, "saved") { Many.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Many.outgoing($0)["state"].string == "sent" }

            let sent = Self.byteTree(mix)
            let got = Self.byteTree(office.home.path("Downloads/Mix"))
            #expect(sent.count == hard.count + 2, "the fixture: \(sent.count)")
            #expect(Set(got.keys) == Set(sent.keys), "every name arrives with the very same bytes")
            #expect(got == sent, "and every file with the very same content")
            #expect(got[Array("Project/.gitignore".utf8)] != nil, "a nested dot-file keeps its dot")
            #expect(got[Array("cafe\u{301}.txt".utf8)] != nil, "a decomposed name stays decomposed")
            #expect(got[Array("Report: 3?.pdf".utf8)] != nil, "a colon stays a colon on a Mac")
            #expect(try await Many.incoming(office.app.state())["names"] == .null)
            #expect(try await Many.outgoing(anna.app.state())["names"] == .null)
            #expect(try await anna.app.elements().identifiers(withPrefix: "superdrop.names").isEmpty, "the sender's map says nothing about names")
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Mix"]), "\(office.downloadsListing())")

            // a top-level hidden name loses its dot (it would vanish from Downloads) and that IS reported
            let env = (documents as NSString).appendingPathComponent(".env")
            try Self.write("SECRET=1", to: env)
            try await Many.send(from: anna, to: officeID, paths: [env])
            try await office.app.waitUntil(timeout: 30, "asked again") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
            _ = try await office.app.command("superdrop.test.accept")
            try await anna.app.waitUntil(timeout: 60, "sent again") {
                $0.feature("superdrop")["outgoing"].array.contains { $0["state"].string == "sent" && $0["names"]["count"].int == 1 }
            }
            #expect(FileManager.default.fileExists(atPath: office.home.path("Downloads/env")))
            let told = try #require(try await anna.sd()["outgoing"].array.first { $0["names"]["count"].int == 1 })
            #expect(Self.names(told["names"]) == [".env": "env"], "\(told["names"])")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: Mac to "Windows"

    @Test("To a computer with Windows' rules: Report: 3?.pdf, CON.txt and a trailing dot arrive legal; the receiver's card, its row, its Show list and the sender's line say the same, and the files are intact", arguments: [Appearance.light, Appearance.dark])
    func macToWindows(appearance: Appearance) async throws {
        let suffix = appearance == .dark ? "-dark" : ""
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairWith(
            &net, receiverEnv: ["SE_SUPERDROP_RECEIVER_RULES": "windows", "SE_COPY_THROTTLE_MS": "250"], senderEnv: ["SE_COPY_THROTTLE_MS": "250"], appearance: appearance)
        do {
            let documents = anna.home.path("Documents")
            let docs = (documents as NSString).appendingPathComponent("Docs")
            let files = ["Report: 3?.pdf", "CON.txt", "ends with dot.", "fine.txt", "Sub/aux.tar.gz", "Sub/what?.txt"]
            for name in files { try Self.write(String(repeating: "content of \(name) ", count: 3000) + UUID().uuidString, to: (docs as NSString).appendingPathComponent(name)) }
            // a big file keeps the transfer (and its row) on screen while the test looks at it
            _ = try SuperDropSendTests.makeFile(in: docs, name: "big.bin", bytes: 10_000_000)
            let want: [String: String] = [
                "Docs/Report: 3?.pdf": "Docs/Report_ 3_.pdf", "Docs/CON.txt": "Docs/CON_.txt", "Docs/ends with dot.": "Docs/ends with dot",
                "Docs/Sub/aux.tar.gz": "Docs/Sub/aux_.tar.gz", "Docs/Sub/what?.txt": "Docs/Sub/what_.txt",
            ]
            try await Self.sendAndAccept(anna, office, paths: [docs])

            // the question already says it (the list is in before the person answers)
            try await office.app.waitUntil(timeout: 20, "the card says names will change") { Many.incoming($0)["names"]["count"].int == 5 }
            let els = try await office.app.elements()
            let line = try #require(els.first { $0.identifier == "superdrop.question.map.names.line" })
            #expect((line.label + " " + line.value).contains("5 names will be changed to fit this computer"), "\(line.label) / \(line.value)")
            #expect(els.contains { $0.identifier == "superdrop.question.map.names.show" })
            _ = try await office.app.command("superdrop.test.accept")

            // while it runs, the receiver's transfers row says it too
            try await office.app.waitUntil(timeout: 30, "the row shows, with plenty left to copy") {
                guard let row = Many.transfers($0).first else { return false }
                return row["visible"].bool == true && (row["fraction"].double ?? 1) < 0.5
            }
            let early = try await Many.transfers(office.app.state())
            try await office.app.click(identifier: "toolbar.transfers.progress")
            try await office.app.waitUntil("the popover") { $0.feature("transfers")["popoverShown"].bool == true }
            let rowState = try await Many.transfers(office.app.state())
            #expect(rowState.count == 1 && rowState[0]["visible"].bool == true, "early: \(early) now: \(rowState)")
            let rowEls = try await office.app.elements(target: "transfers")
            let rowLine = try #require(rowEls.first { $0.identifier == "transfers.row.0.names.line" }, "\(rowEls.map(\.identifier))")
            #expect((rowLine.label + " " + rowLine.value).contains("5 names were changed to fit this computer"))
            #expect(rowState.count == 1, "\(rowState)")
            // in-process on purpose: the compositor's retries take longer than the copy, and the popover closes when the last transfer is over
            try await office.app.screenshot("NB5-names-changed\(suffix)", method: .inProcess, target: "transfers")

            try await office.app.waitUntil(timeout: 90, "saved") { Many.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Many.outgoing($0)["state"].string == "sent" }

            // the files are intact under their new names
            for (from, to) in want {
                let original = (documents as NSString).appendingPathComponent(from)
                let arrived = office.home.path("Downloads/" + to)
                #expect(SuperDropSendTests.sha256(ofFileAt: arrived) == SuperDropSendTests.sha256(ofFileAt: original), "\(from) → \(to)")
            }
            #expect(FileManager.default.fileExists(atPath: office.home.path("Downloads/Docs/fine.txt")), "an ordinary name is not touched")

            // what both sides were told
            let theirs = try await Many.incoming(office.app.state())["names"]
            let mine = try await Many.outgoing(anna.app.state())["names"]
            #expect(theirs["count"].int == 5 && mine["count"].int == 5)
            #expect(Self.names(theirs) == want, "\(theirs)")
            #expect(Self.names(mine) == want, "\(mine)")
            // the sender's map: "5 names were changed on OFFICE-PC" with Show
            let officeID = try await office.id()
            let senderEls = try await anna.app.elements()
            let senderLine = try #require(senderEls.first { $0.identifier == "superdrop.names:\(officeID).line" }, "\(senderEls.identifiers(withPrefix: "superdrop.names"))")
            #expect((senderLine.label + " " + senderLine.value).contains("5 names were changed on OFFICE-PC"))
            try await anna.app.click(identifier: "superdrop.names:\(officeID).show")
            try await Task.sleep(for: .milliseconds(600))  // the popover opens
            try await anna.app.screenshot("NB5-names-list\(suffix)", target: "superdrop-names")
            #expect(SuperDropSendTests.isClean(office.downloadsListing(), except: ["Docs"]), "\(office.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: collisions are numbered, never refused

    @Test("Names that are one after cleaning (a?.txt and a_.txt, CON.txt and CON_.txt) no longer refuse the transfer: the second is numbered and counts as changed; a taken name in Downloads is numbered and is not a change")
    func collisionsAreNumbered() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let (anna, office) = try await Self.pairWith(&net, receiverEnv: ["SE_SUPERDROP_RECEIVER_RULES": "windows"])
        do {
            let documents = anna.home.path("Documents")
            let folder = (documents as NSString).appendingPathComponent("Twins")
            for name in ["a?.txt", "a_.txt", "CON.txt", "CON_.txt", "other.txt"] { try Self.write("content of \(name)", to: (folder as NSString).appendingPathComponent(name)) }
            // Downloads already holds a folder "Twins" and a file "Invoice.pdf"
            try FileManager.default.createDirectory(atPath: office.home.path("Downloads/Twins"), withIntermediateDirectories: true)
            try Self.write("mine", to: office.home.path("Downloads/Twins/mine.txt"))
            try Self.write("mine", to: office.home.path("Downloads/Invoice.pdf"))
            let invoice = (documents as NSString).appendingPathComponent("Invoice.pdf")
            try Self.write("the new one", to: invoice)
            try await Self.sendAndAccept(anna, office, paths: [folder, invoice])
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 60, "saved") { Many.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Many.outgoing($0)["state"].string == "sent" }

            // all five files arrive: nothing refused, nothing replaced
            let landed = Self.byteTree(office.home.path("Downloads/Twins 2"))
            let names = Set(landed.keys.map { String(decoding: $0, as: UTF8.self) })
            #expect(names == ["a_.txt", "a_ 2.txt", "CON_.txt", "CON_ 2.txt", "other.txt"], "\(names)")
            let contents = Set(names.compactMap { try? String(contentsOfFile: office.home.path("Downloads/Twins 2/\($0)"), encoding: .utf8) })
            #expect(contents == ["content of a?.txt", "content of a_.txt", "content of CON.txt", "content of CON_.txt", "content of other.txt"], "\(contents)")
            #expect(try String(contentsOfFile: office.home.path("Downloads/Invoice.pdf"), encoding: .utf8) == "mine", "never replaced")
            #expect(try String(contentsOfFile: office.home.path("Downloads/Invoice 2.pdf"), encoding: .utf8) == "the new one")
            #expect(try String(contentsOfFile: office.home.path("Downloads/Twins/mine.txt"), encoding: .utf8) == "mine")
            // four names changed: both halves of each pair (the cleaned one and the one that had to give way); Twins 2 and Invoice 2 are no change
            let told = try await Many.outgoing(anna.app.state())["names"]
            #expect(told["count"].int == 4, "\(told)")
            #expect(Set(Self.names(told).values) == ["Twins/a_.txt", "Twins/a_ 2.txt", "Twins/CON_.txt", "Twins/CON_ 2.txt"], "\(told)")
            let theirs = try await Many.incoming(office.app.state())["names"]
            #expect(theirs["count"].int == 4, "\(theirs)")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("On a Mac, three names that differ only in case (and ß for ss) from a case-sensitive disk are numbered on arrival, never refused, never merged")
    func foldedCollisionsOnAMac() async throws {
        let drive = try DriveFixture.attach(volumeName: "SECASE", megabytes: 20, fileSystem: "Case-sensitive HFS+")
        defer { drive.delete() }
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let office = try await net.launch("OFFICE-PC")
        let ud = try N2_TabsAndWindowsTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: ud) }
        let annaApp = try await SuperExplorerApp.launch(
            startPath: drive.mountPoint, home: drive.mountPoint, userData: ud.path, appearance: .light,
            env: ["SE_SUPERDROP_NETWORK_DIR": net.folder.path, "SE_SUPERDROP_NAME": "ANNA-MBP", "SE_SUPERDROP_HARDWARE_ID": "HW-ANNA-MBP"])
        let anna = Computer(name: "ANNA-MBP", app: annaApp, home: try Fixture.makeHome(), userData: ud)
        do {
            try await anna.openMap()
            try await office.openMap()
            let officeID = try await office.id()
            try await anna.app.waitUntil(timeout: 12, "Anna sees OFFICE-PC") { $0.feature("superdrop")["endpoints"][officeID].string != nil }
            let folder = drive.path("Cases")
            let all = ["STRASSE.txt", "Strasse.txt", "Straße.txt", "other.txt"]
            for name in all { try Self.write("content of \(name)", to: (folder as NSString).appendingPathComponent(name)) }
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder)).count == 4, "the disk really holds all four")
            try await Self.sendAndAccept(anna, office, paths: [folder])
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 60, "saved") { Many.incoming($0)["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent") { Many.outgoing($0)["state"].string == "sent" }
            let names = Set(Self.byteTree(office.home.path("Downloads/Cases")).keys.map { String(decoding: $0, as: UTF8.self) })
            #expect(names.count == 4, "all four arrive: \(names)")
            let contents = Set(names.compactMap { try? String(contentsOfFile: office.home.path("Downloads/Cases/\($0)"), encoding: .utf8) })
            #expect(contents == Set(all.map { "content of \($0)" }), "\(contents)")
            let told = try await Many.outgoing(anna.app.state())["names"]
            #expect(told["count"].int == 2, "\(told)")
            let theirs = try await Many.incoming(office.app.state())["names"]
            #expect(theirs["count"].int == 2, "\(theirs)")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    // MARK: the size, before a byte is sent

    @Test("Not enough space: the sender's row names the computer and the size; nothing is written")
    func notEnoughSpace() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, b: ["SE_SUPERDROP_FREE_BYTES": "1000000"])
        do {
            let file = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: "big.bin", bytes: 5_000_000)
            try await Many.send(from: anna, to: try await office.id(), paths: [file.path])
            try await anna.app.waitUntil(timeout: 30, "the sender is told") { Many.outgoing($0)["state"].string == "failed" }
            let said = try await Many.outgoing(anna.app.state())["status"].string ?? ""
            #expect(said == "Not enough space on OFFICE-PC for 5 MB", "\(said)")
            #expect(office.downloadsListing().isEmpty, "\(office.downloadsListing())")
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A file bigger than the receiving volume can hold one file is declined before any byte, with the limit in words (the limit set by the test seam)")
    func fileOverTheLimit() async throws {
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net, b: ["SE_SUPERDROP_MAX_FILE_BYTES": "4294967295", "SE_SUPERDROP_FREE_BYTES": "1000000000000"])
        do {
            let path = anna.home.path("Documents/huge.iso")
            let fd = open(path, O_CREAT | O_WRONLY, 0o644)
            #expect(fd >= 0)
            #expect(ftruncate(fd, 5 * 1024 * 1024 * 1024) == 0, "a sparse 5 GiB file")
            close(fd)
            let small = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: "small.txt", bytes: 1000)
            try await Many.send(from: anna, to: try await office.id(), paths: [small.path, path])
            try await anna.app.waitUntil(timeout: 30, "the sender is told") { Many.outgoing($0)["state"].string == "failed" }
            let said = try await Many.outgoing(anna.app.state())["status"].string ?? ""
            #expect(said == "OFFICE-PC can’t store files over 4 GB", "\(said)")
            let incoming = try await office.sd()["incoming"].array
            // like NB2's "not enough space": the receiver keeps ONE record (a card with Accept off, so the person knows what was refused and why), never a question
            #expect(incoming.count == 1 && incoming[0]["state"].string == "failed" && incoming[0]["hasRoom"].bool == false, "\(incoming)")
            #expect(incoming[0]["tooLargeLimit"].int == 4_294_967_295 && incoming[0]["bytes"].int == 0, "\(incoming)")
            #expect(try await office.sd()["notifications"]["delivered"].array.isEmpty, "nothing is posted for a refused offer")
            #expect(office.downloadsListing().isEmpty, "\(office.downloadsListing())")
            try? FileManager.default.removeItem(atPath: path)
        } catch {
            await anna.app.quit(); await office.app.quit()
            throw error
        }
        await anna.app.quit()
        await office.app.quit()
    }

    @Test("A real FAT32 volume as Downloads: a file over 4 GiB − 1 is declined before any byte because the VOLUME says so; a small file arrives")
    func realFAT32() async throws {
        let drive = try DriveFixture.attach(volumeName: "SEFAT", megabytes: 40, fileSystem: "MS-DOS FAT32")
        defer { drive.delete() }
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let anna = try await net.launch("ANNA-MBP")
        // OFFICE-PC's home IS the FAT volume: its Downloads is a folder on it
        let ud = try N2_TabsAndWindowsTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: ud) }
        try FileManager.default.createDirectory(atPath: drive.path("Downloads"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: drive.path("Documents"), withIntermediateDirectories: true)
        let officeApp = try await SuperExplorerApp.launch(
            startPath: drive.mountPoint, home: drive.mountPoint, userData: ud.path, appearance: .light,
            env: ["SE_SUPERDROP_NETWORK_DIR": net.folder.path, "SE_SUPERDROP_NAME": "OFFICE-PC", "SE_SUPERDROP_HARDWARE_ID": "HW-OFFICE-PC", "SE_SUPERDROP_FREE_BYTES": "1000000000000"])
        let office = Computer(name: "OFFICE-PC", app: officeApp, home: try Fixture.makeHome(), userData: ud)
        do {
            try await anna.openMap()
            try await office.openMap()
            let officeID = try await office.id()
            try await anna.app.waitUntil(timeout: 12, "Anna sees OFFICE-PC") { $0.feature("superdrop")["endpoints"][officeID].string != nil }
            let path = anna.home.path("Documents/huge.iso")
            let fd = open(path, O_CREAT | O_WRONLY, 0o644)
            #expect(ftruncate(fd, 5 * 1024 * 1024 * 1024) == 0)
            close(fd)
            try await Many.send(from: anna, to: officeID, paths: [path])
            try await anna.app.waitUntil(timeout: 30, "the sender is told") { Many.outgoing($0)["state"].string == "failed" }
            let said = try await Many.outgoing(anna.app.state())["status"].string ?? ""
            #expect(said == "OFFICE-PC can’t store files over 4 GB", "\(said)")
            #expect((try? FileManager.default.contentsOfDirectory(atPath: drive.path("Downloads")))?.isEmpty == true)
            try? FileManager.default.removeItem(atPath: path)
            // a small one is no problem
            let small = try SuperDropSendTests.makeFile(in: anna.home.path("Documents"), name: "small.txt", bytes: 5000)
            try await Many.send(from: anna, to: officeID, paths: [small.path])
            try await office.app.waitUntil(timeout: 30, "asked") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "asking" } }
            _ = try await office.app.command("superdrop.test.accept")
            try await office.app.waitUntil(timeout: 60, "saved") { $0.feature("superdrop")["incoming"].array.contains { $0["state"].string == "saved" } }
            #expect(SuperDropSendTests.sha256(ofFileAt: drive.path("Downloads/small.txt")) == small.sha)
        } catch {
            await anna.app.quit(); await officeApp.quit()
            throw error
        }
        await anna.app.quit()
        await officeApp.quit()
    }

    // MARK: the login helper

    @Test("The login helper applies the same name rules as the app and sends the same report: a Windows-rules helper writes CON_.txt and Report_ 3_.pdf, and the sender is told")
    func helperAppliesTheSameRules() async throws {
        typealias Closed = SuperDropReceiveWhenClosedTests
        var net = try SuperDropSendTests.Net()
        defer { net.delete() }
        let (anna, office) = try await SuperDropSendTests.pair(&net)
        var helper: SuperDropHelperApp?
        do {
            let officeID = try await Closed.switchedOnAndClosed(office)
            let h = try await Closed.helper(of: office, net, env: ["SE_SUPERDROP_RECEIVER_RULES": "windows"])
            helper = h
            try await h.waitUntil(timeout: 15, "the helper announces") { $0["announcing"].bool == true }
            try await Closed.annaSeesOffice(anna, officeID)
            let dir = anna.home.path("Documents/Odd")
            for name in ["Report: 3?.pdf", "CON.txt", "plain.txt"] { try Self.write("x \(name)", to: (dir as NSString).appendingPathComponent(name)) }
            try await Many.send(from: anna, to: officeID, paths: [dir])
            let asked = try await h.waitUntil(timeout: 20, "the helper is asked") { $0["incoming"][0]["state"].string == "asking" }
            let note = try #require(Closed.delivered(asked, category: "superdrop.question").first)
            try await h.pressNotification(id: note["id"].string ?? "", "accept")
            try await h.waitUntil(timeout: 60, "saved") { $0["incoming"][0]["state"].string == "saved" }
            try await anna.app.waitUntil(timeout: 30, "sent, with the report") { Many.outgoing($0)["state"].string == "sent" && Many.outgoing($0)["names"]["count"].int == 2 }
            let got = Set(Self.byteTree(office.home.path("Downloads/Odd")).keys.map { String(decoding: $0, as: UTF8.self) })
            #expect(got == ["Report_ 3_.pdf", "CON_.txt", "plain.txt"], "\(got)")
            let told = try await Many.outgoing(anna.app.state())
            #expect(Self.names(told["names"]) == ["Odd/Report: 3?.pdf": "Odd/Report_ 3_.pdf", "Odd/CON.txt": "Odd/CON_.txt"], "\(told["names"])")
        } catch {
            await helper?.quit()
            await anna.app.quit()
            throw error
        }
        await helper?.quit()
        await anna.app.quit()
    }
}
