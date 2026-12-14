import E2EKit
import Foundation
import Testing

/// X15 — opening a disk image installs the app in it. Real images made with `hdiutil`, a real double-click, and an Applications
/// folder of the test's own (`SE_APPLICATIONS_DIR`): nothing is ever installed into the developer's.
@Suite("X15 · Disk image installs", .serialized)
struct X15_DiskImageTests {
    struct Env {
        let fx: Fixture
        let applications: Fixture
        let trash: Fixture
        func delete() {
            fx.delete()
            applications.delete()
            trash.delete()
        }
        var env: [String: String] { ["SE_APPLICATIONS_DIR": applications.path, "SE_TRASH_DIR": trash.path] }
    }

    static func makeEnv() throws -> Env {
        Env(
            fx: try Fixture.make(["notes.txt": "n"]), applications: try Fixture.make([:], prefix: "se-fixture-apps"),
            trash: try Fixture.make([:], prefix: "se-fixture-trash"))
    }

    static func makeApp(_ parent: URL, name: String, version: String) throws {
        let contents = parent.appendingPathComponent("\(name).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "example.fixture.\(name)", "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("#!/bin/sh\n".utf8).write(to: contents.appendingPathComponent("MacOS/\(name)"))
    }

    /// A disk image in the fixture folder holding these apps.
    static func makeImage(_ env: Env, _ name: String, apps: [(String, String)]) throws -> String {
        let source = try Fixture.make([:], prefix: "se-fixture-src")
        defer { source.delete() }
        for (app, version) in apps { try makeApp(URL(fileURLWithPath: source.path), name: app, version: version) }
        let image = env.fx.path("\(name).dmg")
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = ["create", "-quiet", "-srcfolder", source.path, "-volname", name, "-format", "UDZO", image]
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
        return image
    }

    static func attached(_ image: String) throws -> Bool {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = ["info"]
        let out = Pipe()
        tool.standardOutput = out
        try tool.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        return String(decoding: data, as: UTF8.self).contains((image as NSString).lastPathComponent)
    }

    static func version(_ app: String) -> String? {
        NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String
    }

    static func withApp(_ env: Env, _ body: @Sendable (SuperExplorerApp) async throws -> Void) async throws {
        try await SuperExplorerApp.withApp(startPath: env.fx.path, env: env.env, body)
    }

    static func open(_ app: SuperExplorerApp, _ path: String) async throws {
        try await app.doubleClick(identifier: "entry:\(path)")
    }

    @Test("double-clicking a disk image installs its app, selects it, ejects the image and keeps the downloaded mark")
    func installs() async throws {
        let env = try Self.makeEnv()
        defer { env.delete() }
        let image = try Self.makeImage(env, "Sketch Pad", apps: [("Sketch Pad", "2.0")])
        let mark = Data("0081;00000000;Safari;".utf8)
        _ = mark.withUnsafeBytes { setxattr(image, "com.apple.quarantine", $0.baseAddress, mark.count, 0, 0) }
        try await Self.withApp(env) { app in
            try await Self.open(app, image)
            let installed = env.applications.path("Sketch Pad.app")
            try await app.waitUntil(timeout: 30, "the app is installed and selected") {
                $0.pane.path == env.applications.path && $0.pane.selectedNames == ["Sketch Pad.app"]
                    && $0.feature("diskimage")["busy"].bool == false
            }
            #expect(Self.version(installed) == "2.0")
            #expect(try !Self.attached(image), "the image is ejected")
            #expect(getxattr(installed, "com.apple.quarantine", nil, 0, 0, 0) > 0, "macOS still checks it on first launch")
            #expect(try await app.state().opened.isEmpty, "nothing was handed to Finder or DiskImageMounter")
            _ = try await app.screenshot("X15-dmg-install")
        }
    }

    @Test("an installed app is replaced only after asking; the old one goes to the Trash, Cancel keeps it")
    func replaces() async throws {
        let env = try Self.makeEnv()
        defer { env.delete() }
        try Self.makeApp(URL(fileURLWithPath: env.applications.path), name: "Sketch Pad", version: "1.0")
        let image = try Self.makeImage(env, "Sketch Pad", apps: [("Sketch Pad", "2.0")])
        let installed = env.applications.path("Sketch Pad.app")
        try await Self.withApp(env) { app in
            try await Self.open(app, image)
            try await app.waitUntil(timeout: 30, "it asks") { $0.feature("fileops")["alert"]["title"].string?.hasPrefix("Replace") == true }
            #expect(try await app.command("fileops.alert.button-2"))  // Cancel
            try await app.waitUntil(timeout: 30, "done") { $0.feature("diskimage")["busy"].bool == false }
            #expect(Self.version(installed) == "1.0")
            #expect(try !Self.attached(image))

            try await Self.open(app, image)
            try await app.waitUntil(timeout: 30, "it asks again") { $0.feature("fileops")["alert"]["title"].string?.hasPrefix("Replace") == true }
            #expect(try await app.command("fileops.alert.button-1"))  // Replace
            try await app.waitUntil(timeout: 30, "replaced") {
                $0.pane.selectedNames == ["Sketch Pad.app"] && $0.feature("diskimage")["busy"].bool == false
            }
            #expect(Self.version(installed) == "2.0")
            #expect(Self.version(env.trash.path("Sketch Pad.app")) == "1.0", "the old one is in the Trash")
        }
    }

    @Test("an image that is not a single app opens as before, and nothing is installed")
    func leavesTheRest() async throws {
        let env = try Self.makeEnv()
        defer { env.delete() }
        let image = try Self.makeImage(env, "Two Tools", apps: [("One", "1.0"), ("Two", "1.0")])
        try await Self.withApp(env) { app in
            try await Self.open(app, image)
            try await app.waitUntil(timeout: 30, "handed to the system") { $0.opened == [image] && $0.feature("diskimage")["busy"].bool == false }
            #expect((try? FileManager.default.contentsOfDirectory(atPath: env.applications.path)) == [])
            #expect(try !Self.attached(image))
        }
    }
}
