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
        var env: [String: String] {
            [
                "SE_APPLICATIONS_DIR": applications.path, "SE_TRASH_DIR": trash.path,
                // the fixtures that stand for notarized apps (nothing made by a test can be notarized)
                "SE_GATEKEEPER_ACCEPTS": "example.fixture.Sketch Pad",
            ]
        }
    }

    static func makeEnv() throws -> Env {
        Env(
            fx: try Fixture.make(["notes.txt": "n"]), applications: try Fixture.make([:], prefix: "se-fixture-apps"),
            trash: try Fixture.make([:], prefix: "se-fixture-trash"))
    }

    /// A real app bundle: a Mach-O executable and, unless `signed` is false, an ad-hoc signature over the whole of it.
    static func makeApp(
        _ parent: URL, name: String, version: String, identifier: String? = nil, team: String? = "FIXTURE001", signed: Bool = true
    ) throws {
        let contents = parent.appendingPathComponent("\(name).app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        var info: [String: Any] = [
            "CFBundleIdentifier": identifier ?? "example.fixture.\(name)", "CFBundleShortVersionString": version, "CFBundleExecutable": name,
            "CFBundlePackageType": "APPL",
        ]
        info["SEFixtureTeam"] = team  // stands for the signer's team (e2e only)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let executable = contents.appendingPathComponent("MacOS/\(name)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        let app = parent.appendingPathComponent("\(name).app").path
        // `/usr/bin/true` carries Apple's signature: replaced by an ad-hoc one, or taken off
        if signed {
            try run("/usr/bin/codesign", ["--force", "--sign", "-", app])
        } else {
            try run("/usr/bin/codesign", ["--remove-signature", executable.path])
        }
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(tool) \(arguments)")
    }

    /// A disk image in the fixture folder holding these apps.
    static func makeImage(_ env: Env, _ name: String, apps: [(String, String)]) throws -> String {
        try makeImage(env, name) { source in
            for (app, version) in apps { try makeApp(source, name: app, version: version) }
        }
    }

    static func makeImage(_ env: Env, _ name: String, contents: (URL) throws -> Void) throws -> String {
        let source = try Fixture.make([:], prefix: "se-fixture-src")
        defer { source.delete() }
        try contents(URL(fileURLWithPath: source.path))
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

    static func waitAlert(_ app: SuperExplorerApp, _ prefix: String) async throws -> String {
        try await app.waitUntil(timeout: 60, "an alert that starts \(prefix)") {
            $0.feature("fileops")["alert"]["title"].string?.hasPrefix(prefix) == true
        }
        return try await app.state().feature("fileops")["alert"]["detail"].string ?? ""
    }

    @Test("H3: a window closed while the image is being read answers no question: the installed app stays")
    func closedWindowReplacesNothing() async throws {
        let env = try Self.makeEnv()
        defer { env.delete() }
        try Self.makeApp(URL(fileURLWithPath: env.applications.path), name: "Sketch Pad", version: "1.0")
        let image = try Self.makeImage(env, "Sketch Pad", apps: [("Sketch Pad", "2.0")])
        let installed = env.applications.path("Sketch Pad.app")
        try await Self.withApp(env) { app in
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 && $0.windows[1].isFocused }
            try await app.doubleClick(identifier: "entry:\(image)", window: 1)
            try await app.key("cmd+w")  // attaching takes far longer than this
            try await app.waitUntil("the window is gone") { $0.windows.count == 1 }
            #expect(try await app.state().feature("diskimage")["busy"].bool == true, "closed before the question")
            try await app.waitUntil(timeout: 60, "done") { $0.feature("diskimage")["busy"].bool == false }
            #expect(Self.version(installed) == "1.0")
            #expect(!FileManager.default.fileExists(atPath: env.trash.path("Sketch Pad.app")))
            #expect(try !Self.attached(image), "the image is ejected")
        }
    }

    @Test("H2: an app Gatekeeper rejects, or one with no signature, is not installed; the image is shown only when asked")
    func refusesUnverified() async throws {
        let env = try Self.makeEnv()
        defer { env.delete() }
        // ad hoc and not on the stand-in list: the real `spctl` answers for it
        let adHoc = try Self.makeImage(env, "Ad Hoc", apps: [("Stranger", "1.0")])
        // on the list, but unsigned: the seal is checked for real and refuses it first
        let unsigned = try Self.makeImage(env, "Unsigned") { try Self.makeApp($0, name: "Sketch Pad", version: "2.0", signed: false) }
        var variables = env.env
        variables.removeValue(forKey: "SE_GATEKEEPER_ACCEPTS")
        try await SuperExplorerApp.withApp(startPath: env.fx.path, env: variables) { app in
            try await Self.open(app, adHoc)
            let detail = try await Self.waitAlert(app, "“Stranger” wasn’t installed")
            #expect(detail.contains("Nothing in Applications was changed"))
            _ = try await app.screenshot("H2-not-installed")
            #expect(try await app.command("fileops.alert.button-2"))  // Cancel
            try await app.waitUntil(timeout: 30, "done") { $0.feature("diskimage")["busy"].bool == false }
            #expect(try await app.state().opened.isEmpty)
            #expect(try !Self.attached(adHoc), "the image is ejected")
        }
        try await Self.withApp(env) { app in
            try await Self.open(app, unsigned)
            _ = try await Self.waitAlert(app, "“Sketch Pad” wasn’t installed")
            #expect(try await app.command("fileops.alert.button-1"))  // Show Disk Image
            try await app.waitUntil(timeout: 30, "handed to the system") {
                $0.opened == [unsigned] && $0.feature("diskimage")["busy"].bool == false
            }
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: env.applications.path)) == [])
    }

    @Test("H3: another app under the same name is called another app; Cancel keeps it, Replace Anyway moves it to the Trash")
    func namesake() async throws {
        let env = try Self.makeEnv()
        defer { env.delete() }
        // same file name and bundle identifier, another developer
        try Self.makeApp(URL(fileURLWithPath: env.applications.path), name: "Sketch Pad", version: "1.0", team: "OTHERTEAM1")
        let image = try Self.makeImage(env, "Sketch Pad", apps: [("Sketch Pad", "2.0")])
        let installed = env.applications.path("Sketch Pad.app")
        try await Self.withApp(env) { app in
            try await Self.open(app, image)
            let detail = try await Self.waitAlert(app, "A different app named “Sketch Pad”")
            #expect(detail.contains("OTHERTEAM1") && detail.contains("FIXTURE001"), "both developers: \(detail)")
            let buttons = try await app.state().feature("fileops")["alert"]["buttons"].strings
            #expect(buttons == ["Cancel", "Replace Anyway"], "Cancel first: Esc cancels, Return does nothing")
            _ = try await app.screenshot("H3-different-app")
            #expect(try await app.command("fileops.alert.button-1"))
            try await app.waitUntil(timeout: 30, "done") { $0.feature("diskimage")["busy"].bool == false }
            #expect(Self.version(installed) == "1.0")

            try await Self.open(app, image)
            _ = try await Self.waitAlert(app, "A different app named “Sketch Pad”")
            #expect(try await app.command("fileops.alert.button-2"))
            try await app.waitUntil(timeout: 30, "replaced") {
                $0.pane.selectedNames == ["Sketch Pad.app"] && $0.feature("diskimage")["busy"].bool == false
            }
            #expect(Self.version(installed) == "2.0")
            #expect(Self.version(env.trash.path("Sketch Pad.app")) == "1.0")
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
