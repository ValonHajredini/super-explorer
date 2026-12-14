import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("X15 · Disk images")
struct X15_DiskImageTests {
    static func folder(_ items: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("se-core-dmg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for item in items {
            let url = root.appendingPathComponent(item)
            if item.hasSuffix(".app") {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try Data("x".utf8).write(to: url)
            }
        }
        return root
    }

    @Test("one app is installed, one lone package goes to Installer, anything else is shown")
    func plan() throws {
        func plan(_ items: [String]) throws -> DiskImage.Plan {
            let root = try Self.folder(items)
            defer { try? FileManager.default.removeItem(at: root) }
            let result = DiskImage.plan(roots: [root])
            // by name: the folder is gone by the time it is compared
            switch result {
            case .install(let app): return .install(app: URL(fileURLWithPath: "/" + app.lastPathComponent))
            case .runInstaller(let package): return .runInstaller(package: URL(fileURLWithPath: "/" + package.lastPathComponent))
            case .browse: return .browse
            }
        }
        #expect(try plan(["Fake.app", "Read me.txt"]) == .install(app: URL(fileURLWithPath: "/Fake.app")))
        #expect(try plan(["Fake.pkg", "notes.txt"]) == .runInstaller(package: URL(fileURLWithPath: "/Fake.pkg")))
        #expect(try plan(["One.app", "Two.app"]) == .browse)
        #expect(try plan(["photo.jpg"]) == .browse)
        #expect(try plan(["file.app.txt", ".Hidden.app"]) == .browse)
    }

    @Test("an ordinary folder is never an installer disk, whatever is in it")
    func ordinaryFolder() throws {
        let root = try Self.folder(["Fake.app"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!DiskImage.isInstallerDisk(root.path, volumes: root.deletingLastPathComponent()))
        #expect(!DiskImage.isInstallerDisk("/Applications"))
        #expect(!DiskImage.isInstallerDisk("/Volumes"))
    }

    @Test("a plain image attaches quietly, its app is found, it counts as an installer disk, and it goes again")
    func realImage() throws {
        let source = try Self.folder(["Fake.app"])
        let work = try Self.folder([])
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: work)
        }
        let image = work.appendingPathComponent("Fake.dmg")
        let made = BoundedProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/hdiutil"),
            arguments: ["create", "-quiet", "-srcfolder", source.path, "-volname", "Fake", "-format", "UDZO", image.path], timeout: 120)
        try #require(made.succeeded, "\(made.standardError)")
        #expect(DiskImage.canAttachQuietly(image))
        let mounts = work.appendingPathComponent("mounts", isDirectory: true)
        let volumes = DiskImage.attach(image, under: mounts)
        try #require(volumes.count == 1)
        defer { DiskImage.detach(volumes) }
        guard case .install(let app) = DiskImage.plan(roots: volumes) else {
            Issue.record("expected an app to install")
            return
        }
        #expect(app.lastPathComponent == "Fake.app")
        #expect(DiskImage.isInstallerDisk(app.deletingLastPathComponent().path, volumes: volumes[0].deletingLastPathComponent()))
    }

    @Test("an encrypted image is not opened quietly")
    func encrypted() throws {
        let source = try Self.folder(["Fake.app"])
        defer { try? FileManager.default.removeItem(at: source) }
        let image = source.appendingPathComponent("Secret.dmg")
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = ["create", "-quiet", "-size", "5m", "-fs", "HFS+", "-encryption", "AES-128", "-stdinpass", image.path]
        let input = Pipe()
        tool.standardInput = input
        try tool.run()
        input.fileHandleForWriting.write(Data("fixture-only".utf8))
        try input.fileHandleForWriting.close()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
        #expect(!DiskImage.canAttachQuietly(image))
    }

    @Test("an image with a licence agreement is never attached by the app: the user has to accept it")
    func licence() throws {
        let source = try Self.folder(["Fake.app"])
        let work = try Self.folder([])
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: work)
        }
        let image = work.appendingPathComponent("Licensed.dmg")
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        try #require(
            BoundedProcess.run(
                executable: hdiutil, arguments: ["create", "-quiet", "-srcfolder", source.path, "-format", "UDZO", image.path],
                timeout: 120
            ).succeeded)
        func resource(_ id: Int, _ data: Data, _ name: String = "") -> [String: Any] {
            ["Attributes": "0x0000", "Data": data, "ID": String(id), "Name": name]
        }
        var strings = Data([0, 6])
        for word in ["English", "Agree", "Disagree", "Print", "Save...", "Fixture licence."] {
            strings.append(UInt8(word.utf8.count))
            strings.append(contentsOf: word.utf8)
        }
        let resources: [String: Any] = [
            "LPic": [resource(5000, Data([0, 0, 0, 1, 0, 0, 0, 0, 0, 0]))], "STR#": [resource(5000, strings, "English")],
            "TEXT": [resource(5000, Data("Fixture licence.\r".utf8), "English")],
        ]
        let xml = work.appendingPathComponent("licence.plist")
        try PropertyListSerialization.data(fromPropertyList: resources, format: .xml, options: 0).write(to: xml)
        try #require(BoundedProcess.run(executable: hdiutil, arguments: ["udifrez", "-xml", xml.path, "", image.path], timeout: 60).succeeded)
        #expect(!DiskImage.canAttachQuietly(image))
        #expect(DiskImage.attach(image, under: work.appendingPathComponent("mounts")).isEmpty, "and even asked, nothing agrees for the user")
    }

    @Test("the takeover leaves an installer disk's window in Finder, and takes any other folder")
    func takeover() {
        var planner = TakeoverPlanner()
        planner.begin(watermark: 10)
        planner.applyBaseline([], onScreen: [])
        let windows = [FinderWindowInfo(id: 11, path: "/Volumes/Installer"), FinderWindowInfo(id: 12, path: "/Users/demo")]
        let decisions = planner.decide(windows, onScreen: [11, 12], now: Date(), isInstallerDisk: { $0 == "/Volumes/Installer" })
        #expect(decisions.map(\.verdict) == [.leave(.installerDisk), .take(path: "/Users/demo")])
    }
}
