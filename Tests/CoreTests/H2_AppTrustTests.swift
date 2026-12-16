import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("H2 · Which apps may install themselves")
struct H2_AppTrustTests {
    static let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app", isDirectory: true)

    static func codesign(_ arguments: [String]) throws {
        let outcome = BoundedProcess.run(executable: URL(fileURLWithPath: "/usr/bin/codesign"), arguments: arguments, timeout: 60)
        try #require(outcome.succeeded, "\(outcome.standardError)")
    }

    /// An app with a real Mach-O and, when `signed`, an ad-hoc signature. The caller removes the folder above it.
    static func app(signed: Bool, identifier: String = "example.fixture.tool") throws -> URL {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("se-core-trust-\(UUID().uuidString.prefix(8))/Tool.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "Tool", "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Data("as signed".utf8).write(to: contents.appendingPathComponent("Resources/data.txt"))
        let executable = contents.appendingPathComponent("MacOS/Tool")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        try codesign(signed ? ["--force", "--sign", "-", app.path] : ["--remove-signature", executable.path])
        return app
    }

    @Test("Apple's own app passes both questions")
    func apple() {
        #expect(AppTrust.sealIsIntact(Self.calculator))
        #expect(AppTrust.gatekeeperAccepts(Self.calculator))
    }

    @Test("an ad-hoc app is intact but Gatekeeper says no")
    func adHoc() throws {
        let app = try Self.app(signed: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        #expect(AppTrust.sealIsIntact(app))
        #expect(!AppTrust.gatekeeperAccepts(app))
    }

    @Test("with Gatekeeper switched off (it says yes to everything) an app nobody Apple knows signed is still refused")
    func gatekeeperOff() throws {
        let app = try Self.app(signed: true)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let yes = URL(fileURLWithPath: "/usr/bin/true")  // stands for `spctl --master-disable`
        #expect(!AppTrust.gatekeeperAccepts(app, assessor: yes))
        #expect(AppTrust.gatekeeperAccepts(Self.calculator, assessor: yes))
    }

    @Test("a file changed, added or removed after signing breaks the seal")
    func tampered() throws {
        for change in ["changed", "added", "removed"] {
            let app = try Self.app(signed: true)
            defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
            let data = app.appendingPathComponent("Contents/Resources/data.txt")
            switch change {
            case "changed": try Data("not as signed".utf8).write(to: data)
            case "added": try Data("x".utf8).write(to: app.appendingPathComponent("Contents/Resources/extra.txt"))
            default: try FileManager.default.removeItem(at: data)
            }
            #expect(!AppTrust.sealIsIntact(app), "\(change)")
        }
    }

    @Test("H3: the same app means the same identifier from the same team; anything unproven is another app")
    func sameApp() {
        let mine = AppIdentity(bundleID: "a.b", teamID: "TEAM000001")
        #expect(mine.isSameApp(as: AppIdentity(bundleID: "a.b", teamID: "TEAM000001")))
        #expect(!mine.isSameApp(as: AppIdentity(bundleID: "a.b", teamID: "TEAM000002")), "another developer")
        #expect(!mine.isSameApp(as: AppIdentity(bundleID: "a.c", teamID: "TEAM000001")), "another program")
        #expect(!mine.isSameApp(as: AppIdentity(bundleID: "a.b", teamID: nil)), "unsigned")
        let unsigned = AppIdentity(bundleID: "a.b", teamID: nil)
        #expect(!unsigned.isSameApp(as: unsigned), "nobody can be shown to have made either")
        #expect(!AppIdentity(bundleID: nil, teamID: "TEAM000001").isSameApp(as: AppIdentity(bundleID: nil, teamID: "TEAM000001")))
        let apple = AppIdentity(bundleID: "a.b", teamID: nil, isApple: true)
        #expect(apple.isSameApp(as: apple))
        #expect(!apple.isSameApp(as: mine) && !mine.isSameApp(as: apple))
    }

    @Test("H3: identity is read from the app and its signature")
    func identity() throws {
        let calculator = AppTrust.identity(of: Self.calculator)
        #expect(calculator.bundleID == "com.apple.calculator" && calculator.isApple)
        let app = try Self.app(signed: true, identifier: "example.fixture.other")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let adHoc = AppTrust.identity(of: app)
        #expect(adHoc.bundleID == "example.fixture.other" && adHoc.teamID == nil && !adHoc.isApple && adHoc.developer == nil)
    }

    @Test("an unsigned app, or no app at all, has no seal")
    func unsigned() throws {
        let app = try Self.app(signed: false)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        #expect(!AppTrust.sealIsIntact(app))
        #expect(!AppTrust.gatekeeperAccepts(app))
        #expect(!AppTrust.sealIsIntact(app.deletingLastPathComponent().appendingPathComponent("Nothing.app")))
    }
}
