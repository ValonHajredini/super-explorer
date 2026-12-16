import CryptoKit
import E2EKit
import Foundation
import Testing

/// X19 · Updates — the app knows when a new version is out, shows it in a green capsule, and installs it with one click.
///
/// Nothing here touches GitHub, `/Applications`, the real Trash or the real defaults: the release feed and the disk image are served by a
/// tiny server on this machine's loopback (`SE_UPDATE_FEED`, only honoured under `SE_E2E=1`), the app that updates itself is a COPY of
/// `dist/Super Explorer.app` in a fixture folder, its Trash is a fixture folder (`SE_TRASH_DIR`) and under e2e the relaunch is a file
/// (`e2e-relaunch.json`), never a launch.
@Suite("X19 · Updates", .serialized)
struct X19_UpdatesTests {
    // MARK: fixtures

    /// The `releases/latest` answer for `version`, with one disk image at `image` (the server's address).
    static func feed(version: String, image: String, sha256: String? = nil, draft: Bool = false) -> LoopbackServer.Response {
        var asset: [String: Any] = [
            "name": "Super-Explorer-\(version).dmg", "content_type": "application/x-apple-diskimage", "state": "uploaded", "size": 1234,
            "browser_download_url": image,
        ]
        if let sha256 { asset["digest"] = "sha256:\(sha256)" }
        let release: [String: Any] = [
            "tag_name": "v\(version)", "name": "Super Explorer \(version)", "draft": draft, "prerelease": false,
            "html_url": "https://github.com/ValonHajredini/super-explorer/releases/tag/v\(version)", "body": "Notes of \(version)",
            "assets": [asset],
        ]
        return .json(String(decoding: try! JSONSerialization.data(withJSONObject: release), as: UTF8.self))
    }

    /// The folder every test of this suite works in: the app copy that updates itself, its Trash, its user data, the images.
    struct Bench {
        let root: Fixture
        let start: Fixture
        var apps: String { root.path("Apps") }
        var app: String { root.path("Apps/Super Explorer.app") }
        var trash: String { root.path("Trash") }
        var userData: String { root.path("ud") }
        var relaunchRecord: String { userData + "/e2e-relaunch.json" }
        func delete() {
            root.delete()
            start.delete()
        }
    }

    /// `dist/Super Explorer.app` (or `SE_APP_PATH`), the bundle the whole e2e suite drives.
    static var builtApp: String {
        if let app = ProcessInfo.processInfo.environment["SE_APP_PATH"] { return app }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent("dist/Super Explorer.app").path
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(tool) \(arguments.joined(separator: " ")) failed")
    }

    static func makeBench(copyApp: Bool = true) throws -> Bench {
        let root = try Fixture.make(["Apps": .folder, "Trash": .folder, "ud": .folder], prefix: "se-fixture-x19")
        let start = try Fixture.make(["Alpha/a.txt": "a", "notes.md": "# notes"], prefix: "se-fixture")
        if copyApp { try run("/usr/bin/ditto", [builtApp, root.path("Apps/Super Explorer.app")]) }
        return Bench(root: root, start: start)
    }

    static func version(of app: String) -> String? {
        NSDictionary(contentsOfFile: app + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String
    }

    /// A disk image holding Super Explorer `version` (a copy of the built app, re-signed ad hoc), made in `bench`; returns the file and its SHA-256.
    static func makeImage(_ bench: Bench, version: String, bundleID: String? = nil, name: String? = nil) throws -> (path: String, sha256: String) {
        let source = bench.root.path("image-\(version)-\(bundleID ?? "same")")
        try FileManager.default.createDirectory(atPath: source, withIntermediateDirectories: true)
        let app = source + "/Super Explorer.app"
        try run("/usr/bin/ditto", [builtApp, app])
        let plist = app + "/Contents/Info.plist"
        try run("/usr/bin/plutil", ["-replace", "CFBundleShortVersionString", "-string", version, plist])
        if let bundleID { try run("/usr/bin/plutil", ["-replace", "CFBundleIdentifier", "-string", bundleID, plist]) }
        try run("/usr/bin/codesign", ["--force", "--deep", "-s", "-", app])
        let image = bench.root.path(name ?? "Super-Explorer-\(version)-\(bundleID ?? "same").dmg")
        try run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", source, "-volname", "Super Explorer \(version)", "-format", "UDZO", image])
        let digest = SHA256.hash(data: try Data(contentsOf: URL(fileURLWithPath: image))).map { String(format: "%02x", $0) }.joined()
        return (image, digest)
    }

    /// The environment of an app that looks for updates in `server`: the first check after 100 ms, the next ones every 400 ms.
    /// `interval`: ms between the automatic checks after the first (a test that looks at a failed update must not have the schedule look again
    /// and replace what it reads: pass a long one).
    static func env(_ server: LoopbackServer, bench: Bench, automaticChecks: Bool = true, interval: Int = 400) -> [String: String] {
        var env = [
            "SE_UPDATE_FEED": server.url("feed"), "SE_TRASH_DIR": bench.trash,
        ]
        if automaticChecks { env["SE_UPDATE_FIRST_CHECK_MS"] = "100"; env["SE_UPDATE_INTERVAL_MS"] = String(interval) } else {
            env["SE_UPDATE_FIRST_CHECK_MS"] = "3600000"
        }
        return env
    }

    static func updates(_ state: AppState) -> JSONValue { state.feature("updates") }

    static func capsule(_ app: SuperExplorerApp) async throws -> UIElement? { try await app.element(identifier: "updates.button") }

    /// Settings, on the Updates pane (App menu ▸ Check for Updates… opens it and checks).
    static func openUpdatesPane(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.menu(["Super Explorer", "Check for Updates…"])
        try await app.waitUntil("the Settings window shows the Updates pane") {
            $0.feature("settings")["isOpen"].bool == true && $0.feature("settings")["pane"].string == "updates"
        }
        let number = try #require(try await app.state().feature("settings")["windowNumber"].int)
        let settings = app.overlay(number)
        _ = try await settings.waitForElement(identifier: "updates.check")
        return settings
    }

    static func statusText(_ settings: SuperExplorerApp.OverlayWindow) async throws -> String {
        try await settings.element(identifier: "updates.status")?.text ?? ""
    }

    // MARK: the capsule and Settings

    @Test("a newer release shows a green Update capsule in every window's title bar, and Settings says so in green with Update Now and What's New")
    func availableShowsTheCapsule() async throws {
        let bench = try Self.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg")))
        try await SuperExplorerApp.withApp(startPath: bench.start.path, env: Self.env(server, bench: bench)) { app in
            try await app.waitUntil(timeout: 20, "the capsule shows") { Self.updates($0)["buttonVisible"].bool == true }
            let state = try await app.state()
            let u = Self.updates(state)
            #expect(u["state"].string == "available")
            #expect(u["availableVersion"].string == "99.0.0")
            #expect(u["buttonTitle"].string == "Update")
            #expect(u["automaticChecks"].int ?? 0 >= 1, "it looked by itself")

            let button = try #require(try await Self.capsule(app), "the capsule is in the title bar")
            #expect(button.label == "Super Explorer 99.0.0 is available — click to update")
            #expect(button.role == "AXButton")
            #expect(button.enabled)
            // it sits at the right end of the tab row, not in the toolbar
            let tabs = try await app.elements()
            let strip = try #require(tabs.first { $0.identifier == "tab-strip" })
            #expect(button.frame.maxX <= strip.frame.maxX && button.frame.minX > strip.frame.midX, "at the strip's right end")
            let width = try #require(state.windows.first).width
            #expect(width - button.frame.maxX >= 10, "a margin to the window's edge: window \(width), capsule ends at \(button.frame.maxX), strip at \(strip.frame.maxX)")
            #expect(button.frame.minY >= strip.frame.minY && button.frame.maxY <= strip.frame.maxY, "inside the title bar's row")
            // the user agent says who is asking
            let asked = server.requests.filter { $0.path == "/feed" }
            #expect(asked.first?.headers["user-agent"]?.hasPrefix("SuperExplorer/") == true)
            #expect(asked.first?.headers["accept"] == "application/vnd.github+json")
            try await app.screenshot("X19-update-available")

            // Settings ▸ Updates
            let settings = try await Self.openUpdatesPane(app)
            try await app.waitUntil("Settings reads available") { Self.updates($0)["status"].string == "Super Explorer 99.0.0 is available." }
            #expect(try await Self.statusText(settings) == "Super Explorer 99.0.0 is available.")
            let version = try #require(try await settings.element(identifier: "updates.version")).text
            #expect(version == "Super Explorer \(try #require(Self.updates(try await app.state())["currentVersion"].string)) (\(Self.buildNumber()))", "\(version)")
            for id in ["updates.check", "updates.install", "updates.whats-new", "updates.last-checked", "updates.automatic"] {
                #expect(try await settings.element(identifier: id) != nil, "\(id) is in the pane")
            }
            #expect(try await settings.element(identifier: "updates.last-checked")?.text.hasPrefix("Last checked: ") == true)
            #expect(try await settings.element(identifier: "updates.last-checked")?.text.contains("never") == false)
            try await settings.screenshot("X19-settings-updates")

            // What's New opens the release page (in the browser — recorded, never opened, under e2e)
            try await settings.click(identifier: "updates.whats-new")
            try await app.waitUntil("the release page was handed to the browser") {
                Self.updates($0)["linksOpened"].strings.contains("https://github.com/ValonHajredini/super-explorer/releases/tag/v99.0.0")
            }
        }
    }

    /// The build number `make app` stamped (the commit count) — what About shows after the version.
    static func buildNumber() -> String {
        (NSDictionary(contentsOfFile: builtApp + "/Contents/Info.plist")?["CFBundleVersion"] as? String) ?? "?"
    }

    @Test("a second window gets its own capsule, and it goes away when the app is up to date")
    func everyWindowShowsItAndItGoesWhenUpToDate() async throws {
        let bench = try Self.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg")))
        try await SuperExplorerApp.withApp(startPath: bench.start.path, env: Self.env(server, bench: bench)) { app in
            try await app.waitUntil(timeout: 20, "the capsule shows") { Self.updates($0)["buttonVisible"].bool == true }
            try await app.key("cmd+n")
            try await app.waitUntil("two windows") { $0.windows.count == 2 }
            try await app.waitUntil("both capsules show") { Self.updates($0)["capsulesShowing"].int == 2 }
            // the release is withdrawn: the next automatic check says up to date and both capsules go
            server.set("feed", Self.feed(version: "0.0.1", image: server.url("image.dmg")))
            try await app.waitUntil(timeout: 20, "up to date") { Self.updates($0)["state"].string == "upToDate" }
            try await app.waitUntil("no capsule shows") { Self.updates($0)["capsulesShowing"].int == 0 }
            let gone = try await Self.capsule(app)
            #expect(gone == nil || gone?.frame.width == 0, "the hidden capsule takes no room")
        }
    }

    @Test("the same version: up to date, no capsule; Settings says so")
    func upToDate() async throws {
        let bench = try Self.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        let current = try #require(
            NSDictionary(contentsOfFile: Self.builtApp + "/Contents/Info.plist")?["CFBundleShortVersionString"] as? String)
        server.set("feed", Self.feed(version: current, image: server.url("image.dmg")))
        try await SuperExplorerApp.withApp(startPath: bench.start.path, env: Self.env(server, bench: bench, automaticChecks: false)) { app in
            #expect(Self.updates(try await app.state())["automaticChecks"].int == 0, "nothing looks until asked")
            let settings = try await Self.openUpdatesPane(app)
            try await app.waitUntil("up to date") { Self.updates($0)["state"].string == "upToDate" }
            #expect(try await Self.statusText(settings) == "Super Explorer is up to date.")
            #expect(try await settings.element(identifier: "updates.install") == nil, "nothing to install")
            #expect(try await settings.element(identifier: "updates.whats-new") == nil)
            let none = try await Self.capsule(app)
            #expect(none == nil || none?.frame.width == 0)
            #expect(Self.updates(try await app.state())["buttonVisible"].bool == false)
            #expect(Self.updates(try await app.state())["lastChecked"].double != nil)
        }
    }

    @Test("an older or a draft release is no update")
    func olderAndDraftReleasesAreNoUpdate() async throws {
        let bench = try Self.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), draft: true))
        try await SuperExplorerApp.withApp(startPath: bench.start.path, env: Self.env(server, bench: bench)) { app in
            try await app.waitUntil(timeout: 20, "it looked") { Self.updates($0)["state"].string == "upToDate" }
            #expect(Self.updates(try await app.state())["buttonVisible"].bool == false, "a draft is nobody's update")
        }
    }

    @Test("a feed that fails: a check by hand says why in Settings, an automatic check says nothing")
    func failuresAreSilentUnlessAsked() async throws {
        let bench = try Self.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", .json("{\"message\":\"boom\"}", status: 500))
        try await SuperExplorerApp.withApp(startPath: bench.start.path, env: Self.env(server, bench: bench)) { app in
            // the schedule asks, again and again, and shows nothing
            try await app.waitUntil(timeout: 20, "it asked a few times") { Self.updates($0)["automaticChecks"].int ?? 0 >= 3 }
            let quiet = Self.updates(try await app.state())
            #expect(quiet["failure"].string == nil, "an automatic check that fails changes nothing")
            #expect(quiet["state"].string != "failed")
            #expect(quiet["buttonVisible"].bool == false)
            #expect(quiet["lastChecked"].double == nil, "it never got an answer")
            #expect(try await app.state().windows.count == 1)
            #expect(Self.updates(try await app.state())["status"].string == "")

            // by hand it explains (the schedule is paused by the failed state's quiet: ask while idle)
            let settings = try await Self.openUpdatesPane(app)
            try await app.waitUntil("the status line names the trouble") {
                Self.updates($0)["status"].string?.hasPrefix("Couldn't check for updates: GitHub answered with an error (500)") == true
            }
            #expect(try await Self.statusText(settings).hasPrefix("Couldn't check for updates:"))
            #expect(Self.updates(try await app.state())["buttonVisible"].bool == false)
            #expect(try await settings.element(identifier: "updates.check")?.enabled == true, "and it can be tried again")
        }
    }

    @Test("a feed nobody answers: Settings says so; switching Automatically check off stops the schedule")
    func unreachableAndTheAutomaticSwitch() async throws {
        let bench = try Self.makeBench(copyApp: false)
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg")))
        var env = Self.env(server, bench: bench, automaticChecks: false)
        env["SE_UPDATE_FIRST_CHECK_MS"] = "300"
        env["SE_UPDATE_INTERVAL_MS"] = "300"
        try await SuperExplorerApp.withApp(startPath: bench.start.path, userData: bench.userData, env: env) { app in
            // the box is on, and switching it off is remembered
            let settings = try await Self.openUpdatesPane(app)
            try await app.waitUntil(timeout: 20, "it asked by itself") { Self.updates($0)["automaticChecks"].int ?? 0 >= 1 }
            let box = try #require(try await settings.element(identifier: "updates.automatic"))
            #expect(box.value == "1", "automatic checks are on by default")
            try await settings.click(identifier: "updates.automatic")
            try await app.waitUntil("it is off") { Self.updates($0)["automatic"].bool == false }
            let stored = try #require(
                try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: bench.userData + "/settings/updates.json"))) as? [String: Any])
            #expect(stored["automatic"] as? Bool == false)
            let before = Self.updates(try await app.state())["automaticChecks"].int ?? 0
            try await Task.sleep(for: .seconds(1.5))
            #expect(Self.updates(try await app.state())["automaticChecks"].int == before, "no more automatic checks")
            // and the checkbox does not stop a check by hand
            try await settings.click(identifier: "updates.check")
            try await app.waitUntil("a check by hand still works") { Self.updates($0)["requests"].int ?? 0 > before }
            // the server goes away: the next check by hand says it cannot reach it
            server.stop()
            try await app.waitUntil("idle again") { Self.updates($0)["state"].string != "checking" }
            try await settings.click(identifier: "updates.check")
            try await app.waitUntil(timeout: 20, "Settings names the trouble") {
                Self.updates($0)["status"].string?.hasPrefix("Couldn't check for updates: ") == true
            }
        }
        let kept = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: bench.userData + "/settings/updates.json"))) as? [String: Any])
        #expect(kept["automatic"] as? Bool == false, "kept after the app quit")
    }

    // MARK: the swap

    /// The things a swap test looks at, read off the disk after the app quit.
    static func hiddenCopies(_ bench: Bench) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: bench.apps)) ?? []).filter { $0.hasPrefix(".Super Explorer.updating") }
    }

    static func trashed(_ bench: Bench) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: bench.trash)) ?? []).sorted() }

    /// Launch the fixture copy of the app, with a feed that offers `99.0.0` and `image`.
    @discardableResult
    static func launchCopy<T: Sendable>(
        _ bench: Bench, server: LoopbackServer, extra: [String: String] = [:], _ body: @Sendable (SuperExplorerApp) async throws -> T
    ) async throws -> T {
        var env = Self.env(server, bench: bench, interval: 3_600_000)
        for (k, v) in extra { env[k] = v }
        return try await SuperExplorerApp.withApp(startPath: bench.start.path, userData: bench.userData, env: env, appBundle: bench.app, body)
    }

    @Test("one click on the capsule downloads, checks and swaps the new version in at quit: the app quits itself, the old copy is in the Trash, the app would reopen")
    func oneClickUpdates() async throws {
        let bench = try Self.makeBench()
        defer { bench.delete() }
        let (image, sha) = try Self.makeImage(bench, version: "99.0.0")
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("image.dmg", try .file(URL(fileURLWithPath: image)))
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), sha256: sha))
        let oldVersion = try #require(Self.version(of: bench.app))
        #expect(oldVersion != "99.0.0")

        let pid = try await Self.launchCopy(bench, server: server) { app -> Int in
            try await app.waitUntil(timeout: 20, "the capsule shows") { Self.updates($0)["buttonVisible"].bool == true }
            #expect(Self.updates(try await app.state())["currentVersion"].string == oldVersion)
            try await app.click(identifier: "updates.button")
            // nothing is replaced while the app runs: the new copy waits hidden next to it, then the app quits by itself
            let quit = await app.waitForExit(seconds: 90)
            #expect(quit, "the app quit by itself")
            return Int(app.pid)
        }
        #expect(pid > 0)
        // the fixture path now holds the new version…
        #expect(Self.version(of: bench.app) == "99.0.0")
        // …the old copy is in the (fixture) Trash…
        #expect(Self.trashed(bench) == ["Super Explorer.app"])
        #expect(Self.version(of: bench.trash + "/Super Explorer.app") == oldVersion)
        // …no hidden copy is left, and nothing but the app is in its folder
        #expect(Self.hiddenCopies(bench).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: bench.apps) == ["Super Explorer.app"])
        // a test run never launches: it says what it would have opened — by path
        let record = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: bench.relaunchRecord))) as? [String: Any])
        let named = (record["path"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        #expect(named == URL(fileURLWithPath: bench.app).resolvingSymlinksInPath().path, "the fixture path (/tmp is /private/tmp): \(named ?? "none")")
        #expect(record["pid"] as? Int == pid)
        // the swapped bundle is a real, whole app: it passes the strict signature check and runs as 99.0.0 with nothing to update
        try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", bench.app])
        let again = try await Self.makeServerWith(version: "99.0.0")
        defer { again.stop() }
        try await SuperExplorerApp.withApp(
            startPath: bench.start.path, userData: bench.userData, env: Self.env(again, bench: bench), appBundle: bench.app
        ) { app in
            try await app.waitUntil(timeout: 20, "it checked and is up to date") { Self.updates($0)["state"].string == "upToDate" }
            let u = Self.updates(try await app.state())
            #expect(u["currentVersion"].string == "99.0.0")
            #expect(u["buttonVisible"].bool == false)
            let capsule = try await Self.capsule(app)
            #expect(capsule == nil || capsule?.frame.width == 0)
        }
    }

    static func makeServerWith(version: String) async throws -> LoopbackServer {
        let server = try await LoopbackServer.start()
        server.set("feed", feed(version: version, image: server.url("image.dmg")))
        return server
    }

    /// Click the capsule and wait for the app to say why it did not update; the app must still be running, as it was.
    static func clickAndExpectRefusal(_ app: SuperExplorerApp, bench: Bench, contains words: String) async throws {
        try await app.waitUntil(timeout: 20, "the capsule shows") { Self.updates($0)["buttonVisible"].bool == true }
        try await app.click(identifier: "updates.button")
        try await app.waitUntil(timeout: 60, "the update is refused") { Self.updates($0)["state"].string == "failed" }
        let u = Self.updates(try await app.state())
        #expect(u["failure"].string?.contains(words) == true, "\(u["failure"].string ?? "no reason")")
        #expect(u["stagedPath"].string == nil)
        // an alert says so in plain words, and what was (not) done
        try await app.waitUntil("the alert is up") { $0.feature("fileops")["alert"]["title"].string != nil }
        let alert = try await app.state().feature("fileops")["alert"]
        #expect(alert["detail"].string?.contains(words) == true)
        #expect(alert["detail"].string?.contains("Nothing was changed.") == true)
        // nothing was replaced, trashed or left behind
        #expect(Self.version(of: bench.app) != "99.0.0")
        #expect(Self.trashed(bench).isEmpty)
        #expect(Self.hiddenCopies(bench).isEmpty, "the hidden copy is gone")
        // the app runs on, and the capsule still offers the update (the user may try again)
        #expect(Self.updates(try await app.state())["buttonVisible"].bool == true)
    }

    @Test("a download that does not match the checksum GitHub published is thrown away: nothing is replaced and the alert says why")
    func wrongChecksumIsRefused() async throws {
        let bench = try Self.makeBench()
        defer { bench.delete() }
        let (image, _) = try Self.makeImage(bench, version: "99.0.0")
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("image.dmg", try .file(URL(fileURLWithPath: image)))
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), sha256: String(repeating: "0", count: 64)))
        try await Self.launchCopy(bench, server: server) { app in
            try await Self.clickAndExpectRefusal(app, bench: bench, contains: "does not match the checksum")
            #expect(server.requestCount(for: "image.dmg") == 1, "it did download it")
            // the bad download is not kept
            let kept = (try? FileManager.default.contentsOfDirectory(atPath: bench.userData + "/Updates")) ?? []
            #expect(kept.isEmpty, "\(kept)")
            try await app.screenshot("X19-update-refused")
        }
    }

    @Test("an app of another bundle identifier in the image is refused, even with the right checksum")
    func anotherAppIsRefused() async throws {
        let bench = try Self.makeBench()
        defer { bench.delete() }
        let (image, sha) = try Self.makeImage(bench, version: "99.0.0", bundleID: "com.example.NotSuperExplorer")
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("image.dmg", try .file(URL(fileURLWithPath: image)))
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), sha256: sha))
        try await Self.launchCopy(bench, server: server) { app in
            try await Self.clickAndExpectRefusal(app, bench: bench, contains: "not Super Explorer")
        }
    }

    @Test("an image whose app is not the version the release names is refused")
    func wrongVersionIsRefused() async throws {
        let bench = try Self.makeBench()
        defer { bench.delete() }
        let (image, sha) = try Self.makeImage(bench, version: "98.0.0")
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("image.dmg", try .file(URL(fileURLWithPath: image)))
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), sha256: sha))
        try await Self.launchCopy(bench, server: server) { app in
            try await Self.clickAndExpectRefusal(app, bench: bench, contains: "is version 98.0.0, not the 99.0.0")
        }
    }

    @Test("an app that cannot replace itself where it is says why and offers the disk image, which the system (not our installer) opens")
    func cannotReplaceOffersTheImage() async throws {
        let bench = try Self.makeBench()
        defer {
            chmod(bench.apps, 0o755)
            bench.delete()
        }
        let (image, sha) = try Self.makeImage(bench, version: "99.0.0")
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("image.dmg", try .file(URL(fileURLWithPath: image)))
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), sha256: sha))
        #expect(chmod(bench.apps, 0o555) == 0)  // the folder is not the user's to change
        try await Self.launchCopy(bench, server: server) { app in
            try await app.waitUntil(timeout: 20, "the capsule shows") { Self.updates($0)["buttonVisible"].bool == true }
            try await app.click(identifier: "updates.button")
            try await app.waitUntil(timeout: 60, "it says it cannot") { Self.updates($0)["state"].string == "failed" }
            try await app.waitUntil("the alert is up") { $0.feature("fileops")["alert"]["title"].string != nil }
            let alert = try await app.state().feature("fileops")["alert"]
            #expect(alert["title"].string == "Super Explorer can't update itself here")
            #expect(alert["detail"].string?.contains("cannot replace itself in “Apps”") == true, "\(alert["detail"].string ?? "")")
            #expect(alert["buttons"].strings == ["Open Disk Image", "Cancel"])
            #expect(try await app.state().opened.isEmpty)
            #expect(try await app.command("fileops.alert.button-1"))  // Open Disk Image
            try await app.waitUntil("the downloaded image was handed to the system") { !$0.opened.isEmpty }
            let opened = try await app.state().opened
            #expect(opened == [bench.userData + "/Updates/Super-Explorer-99.0.0.dmg"] || opened.first?.hasSuffix("/Updates/Super-Explorer-99.0.0.dmg") == true, "\(opened)")
            #expect(FileManager.default.fileExists(atPath: bench.userData + "/Updates/Super-Explorer-99.0.0.dmg"), "the download is kept for it")
            #expect(Self.version(of: bench.app) != "99.0.0")
            #expect(Self.hiddenCopies(bench).isEmpty)
        }
    }

    @Test("a quit that is held back keeps the new version waiting: the capsule reads Restart to Update, and the next click finishes it")
    func aHeldBackQuitWaits() async throws {
        let bench = try Self.makeBench()
        defer { bench.delete() }
        let home = try TerminalFollowE2ETests.makeHome()
        defer { home.delete() }
        let (image, sha) = try Self.makeImage(bench, version: "99.0.0")
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("image.dmg", try .file(URL(fileURLWithPath: image)))
        server.set("feed", Self.feed(version: "99.0.0", image: server.url("image.dmg"), sha256: sha))
        var env = Self.env(server, bench: bench, interval: 3_600_000)
        env["SE_E2E_CONFIRM_QUIT"] = "1"
        env.merge(TerminalPaneE2ETests.env) { a, _ in a }
        try await SuperExplorerApp.withApp(
            startPath: home.path("Projects/app"), home: home.path, userData: bench.userData, env: env, appBundle: bench.app
        ) { app in
            try await app.key("ctrl+`")
            try await TerminalPaneE2ETests.waitForPrompt(app, "app")
            try await TerminalFollowE2ETests.startDevServer(app)
            try await app.waitUntil(timeout: 20, "the capsule shows") { Self.updates($0)["buttonVisible"].bool == true }
            try await app.click(identifier: "updates.button")
            // the busy terminal asks; the user says Cancel
            try await TerminalFollowE2ETests.waitForQuestion(app, "npm run dev")
            try await app.key("escape")
            try await TerminalFollowE2ETests.waitForNoQuestion(app)
            try await app.waitUntil(timeout: 20, "the new version waits") { Self.updates($0)["state"].string == "readyToRestart" }
            let u = Self.updates(try await app.state())
            #expect(u["buttonTitle"].string == "Restart to Update")
            #expect(u["buttonVisible"].bool == true)
            #expect(u["relaunchAfterQuit"].bool == false, "a Cancel takes the reopening back: a quit the user does later does not reopen the app")
            let staged = try #require(u["stagedPath"].string)
            #expect(FileManager.default.fileExists(atPath: staged), "the new copy waits next to the app")
            #expect(Self.hiddenCopies(bench).count == 1)
            #expect(try await Self.capsule(app)?.frame.width ?? 0 > 0)
            // nothing was replaced yet: the app runs, the old copy is where it was
            #expect(Self.version(of: bench.app) != "99.0.0")
            #expect(Self.trashed(bench).isEmpty)
            try await app.screenshot("X19-restart-to-update")

            // the next click asks again — and this time the user closes
            try await app.click(identifier: "updates.button")
            try await TerminalFollowE2ETests.waitForQuestion(app, "npm run dev")
            #expect(Self.updates(try await app.state())["relaunchAfterQuit"].bool == true, "this quit was asked for by the update: it reopens")
            try? await app.key("return")  // the app goes while it answers
            #expect(await app.waitForExit(seconds: 60), "the app quit")
        }
        #expect(Self.version(of: bench.app) == "99.0.0")
        #expect(Self.trashed(bench) == ["Super Explorer.app"])
        #expect(Self.hiddenCopies(bench).isEmpty)
        #expect(FileManager.default.fileExists(atPath: bench.relaunchRecord))
    }

    @Test("a hidden half-copy a crashed run left next to the app is removed at launch; another running copy's is kept")
    func leftoversAreRemovedAtLaunch() async throws {
        let bench = try Self.makeBench()
        defer { bench.delete() }
        let server = try await LoopbackServer.start()
        defer { server.stop() }
        server.set("feed", Self.feed(version: "0.0.1", image: server.url("image.dmg")))
        // a copy of a run that is over (a pid no process has), and one of a process that is alive (the test's own)
        let dead = bench.apps + "/.Super Explorer.updating-999999.app"
        let alive = bench.apps + "/.Super Explorer.updating-\(getpid()).app"
        let other = bench.apps + "/Other.app"
        for folder in [dead, alive, other] { try FileManager.default.createDirectory(atPath: folder + "/Contents", withIntermediateDirectories: true) }
        try await Self.launchCopy(bench, server: server) { app in
            try await app.waitUntil(timeout: 20, "launched") { Self.updates($0)["state"].string == "upToDate" }
            let deadline = Date().addingTimeInterval(10)
            while FileManager.default.fileExists(atPath: dead), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
            #expect(!FileManager.default.fileExists(atPath: dead), "a crashed run's half-copy is gone")
            #expect(FileManager.default.fileExists(atPath: alive), "another live process's staging is not ours to remove")
            #expect(FileManager.default.fileExists(atPath: other), "nothing else is touched")
        }
    }
}
