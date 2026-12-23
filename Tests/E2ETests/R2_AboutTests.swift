import E2EKit
import Foundation
import Testing

/// R2 · Ship it — App menu ▸ About Super Explorer opens the system's About panel with the app's icon, name, "Version x.y.z (build)", one
/// line of credits and the copyright line; the bundle identifies itself well (category, minimum macOS, folder document type).
/// The panel is a window of its own: the driver reaches it by the number the app's test state reports (`app.overlay(number)`) and
/// the test reads its accessibility tree — exactly what VoiceOver reads.
@Suite("R2 · Ship it · About", .serialized)
struct R2_AboutTests {
    /// The bundle under test: `SE_APP_PATH`, else `dist/Super Explorer.app` of the repo this file is in.
    static var bundle: URL {
        if let path = ProcessInfo.processInfo.environment["SE_APP_PATH"] { return URL(fileURLWithPath: path, isDirectory: true) }
        return repoRoot.appendingPathComponent("dist/Super Explorer.app", isDirectory: true)
    }

    static var repoRoot: URL {
        if let root = ProcessInfo.processInfo.environment["SE_REPO_ROOT"] { return URL(fileURLWithPath: root, isDirectory: true) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    static func versionFile() throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent("VERSION"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("About Super Explorer shows the icon, the name, the version with its build, the credits and the copyright")
    func aboutPanel() async throws {
        let plist = try Self.infoPlist()
        let version = try #require(plist["CFBundleShortVersionString"] as? String)
        let build = try #require(plist["CFBundleVersion"] as? String)
        // the bundle was stamped from the VERSION file and the commit count (not the template's placeholder)
        #expect(version == (try Self.versionFile()), "make app stamps CFBundleShortVersionString from VERSION")
        #expect(Int(build) != nil && Int(build)! > 1, "CFBundleVersion is the commit count, got '\(build)'")

        let fx = try Fixture.make(["Alpha": .folder, "notes.md": "# notes"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let item = try await app.menu(["Super Explorer", "About Super Explorer"], perform: false)
            #expect(item.found && item.enabled, "the App menu has an enabled About line")
            #expect(try await app.state().feature("about")["panelVisible"].bool == false, "no panel before the menu is used")

            try await app.menu(["Super Explorer", "About Super Explorer"])
            try await app.waitUntil("the About panel opens") { $0.feature("about")["panelVisible"].bool == true }

            let number = try #require(try await app.state().feature("about")["windowNumber"].int, "the app says which window the panel is")
            #expect(number > 0)
            let els = try await app.overlay(number).elements()
            func text(_ role: String, where match: (String) -> Bool) -> String? { els.first { $0.role == role && match($0.value) }?.value }
            #expect(els.contains { $0.role == "AXImage" && $0.label == "application icon" }, "the app's icon")
            #expect(text("AXStaticText") { $0 == "Super Explorer" } != nil, "the name")
            #expect(text("AXStaticText") { $0 == "Version \(version) (\(build))" } != nil, "the version and the build: \(els.map(\.value).filter { !$0.isEmpty })")
            #expect(
                text("AXTextArea") { $0 == "A file explorer for macOS — Finder's calm, Explorer's power." } != nil, "one line of credits")
            #expect(text("AXStaticText") { $0 == (plist["NSHumanReadableCopyright"] as? String) } != nil, "the copyright line")
            #expect(text("AXStaticText") { $0.hasPrefix("Copyright ©") } != nil)

            // the app's own report of what it was told agrees with what the panel draws
            let about = try await app.state().feature("about")
            #expect(about["versionLine"].string == "Version \(version) (\(build))")
            #expect(about["panelVisible"].bool == true)

            try await app.screenshot("R2-about", overlay: number)
            let method = await app.lastScreenshotMethod
            #expect(method == .compositor || Display.flatScreenshotsAllowed, "the About picture is a compositor capture (a flat one only on a locked or asleep display)")
        }
    }

    @Test("the bundle identifies itself: category, minimum macOS, copyright, and folders as an alternate viewer")
    func bundleIdentity() throws {
        let plist = try Self.infoPlist()
        #expect(plist["LSApplicationCategoryType"] as? String == "public.app-category.productivity")
        #expect(plist["LSMinimumSystemVersion"] as? String == "15.0")
        #expect((plist["NSHumanReadableCopyright"] as? String)?.hasPrefix("Copyright ©") == true)
        #expect(plist["CFBundleIdentifier"] as? String == "app.superexplorer.SuperExplorer")
        let types = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        let folder = try #require(types.first { ($0["LSItemContentTypes"] as? [String])?.contains("public.folder") == true })
        #expect(folder["CFBundleTypeRole"] as? String == "Viewer", "a viewer, not an editor")
        #expect(folder["LSHandlerRank"] as? String == "Alternate", "never the default app for folders (Finder stays that)")
        #expect((folder["LSItemContentTypes"] as? [String])?.contains("public.directory") == true)
        // every privacy prompt the app can raise by listing a folder explains itself (macOS shows the string under its question)
        for key in [
            "NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription", "NSDownloadsFolderUsageDescription",
            "NSRemovableVolumesUsageDescription", "NSNetworkVolumesUsageDescription", "NSFileProviderDomainUsageDescription",
            "NSLocalNetworkUsageDescription", "NSBluetoothAlwaysUsageDescription",
            "NSLocationWhenInUseUsageDescription", "NSLocationUsageDescription",
        ] {
            #expect((plist[key] as? String)?.hasPrefix("Super Explorer ") == true, "\(key) is a sentence that names the app")
        }
        // NB1: Super Drop's service is declared, or macOS answers its browse with "no authorization" instead of asking
        #expect(plist["NSBonjourServices"] as? [String] == ["_sxnearby._tcp"], "Super Drop's Bonjour service type")
        // X19: where the updater looks for a release (https only)
        #expect(
            plist["SEUpdateFeedURL"] as? String == "https://api.github.com/repos/ValonHajredini/super-explorer/releases/latest",
            "the updater's release feed")
        // the bundle the e2e suite drives (make app) is not a distribution build: it would ignore SE_E2E, and nothing could drive it
        #expect(plist["SEDistributionBuild"] == nil, "only make release / make dmg stamp SEDistributionBuild")
    }

    /// NB15: the login helper keeps Bluetooth watch while the app is closed, so macOS needs the sentence for ITS bundle; Location stays the app's alone (NB14).
    @Test("the login helper explains the Bluetooth question and has no Location key")
    func helperBundleIdentity() throws {
        let url = Self.bundle.appendingPathComponent("Contents/Library/LoginItems/Super Drop.app/Contents/Info.plist")
        let data = try Data(contentsOf: url)
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["CFBundleIdentifier"] as? String == "app.superexplorer.SuperExplorer.superdrop-helper")
        #expect((plist["NSBluetoothAlwaysUsageDescription"] as? String)?.hasPrefix("Super Drop ") == true, "the helper's Bluetooth sentence names Super Drop")
        #expect(plist["NSLocationWhenInUseUsageDescription"] == nil && plist["NSLocationUsageDescription"] == nil, "the helper never asks for Location (NB14)")
        #expect(plist["LSUIElement"] as? Bool == true)
        let entitlements = try String(contentsOf: Self.repoRoot.appendingPathComponent("Resources/SuperDropHelper.entitlements"), encoding: .utf8)
        #expect(entitlements.contains("com.apple.security.device.bluetooth"), "the helper is signed with the Bluetooth entitlement")
        #expect(!entitlements.contains("location") && !entitlements.contains("apple-events"), "and with nothing else")
    }
}
