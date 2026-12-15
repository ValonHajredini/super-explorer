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

    @Test("an unsigned app, or no app at all, has no seal")
    func unsigned() throws {
        let app = try Self.app(signed: false)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        #expect(!AppTrust.sealIsIntact(app))
        #expect(!AppTrust.gatekeeperAccepts(app))
        #expect(!AppTrust.sealIsIntact(app.deletingLastPathComponent().appendingPathComponent("Nothing.app")))
    }
}
