import Foundation
import Testing

@testable import SuperExplorerCore

/// H4 — a build that obeys the test variables is never packaged. Runs the real `scripts/make-dmg.sh` on bundles that are only
/// an Info.plist.
@Suite("H4 · Only a distribution build is packaged")
struct H4_PackagingTests {
    static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/make-dmg.sh")

    @Test("an app that is not stamped as a distribution build gets no disk image, and is told why", arguments: [nil, false] as [Bool?])
    func refuses(stamp: Bool?) throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("se-core-pack-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let app = work.appendingPathComponent("Super Explorer.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "example.fixture.pack"]
        info[DistributionBuild.infoKey] = stamp
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let image = work.appendingPathComponent("out.dmg")

        let outcome = BoundedProcess.run(
            executable: URL(fileURLWithPath: "/bin/bash"), arguments: [Self.script.path, app.path, image.path], timeout: 60)

        #expect(outcome.end == .exited(1))
        #expect(outcome.standardError.contains("not a distribution build"), "\(outcome.standardError)")
        #expect(!FileManager.default.fileExists(atPath: image.path))
    }

    @Test("notarize.sh refuses such an app before anything is uploaded")
    func notarizeRefuses() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("se-core-pack-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let app = work.appendingPathComponent("Super Explorer.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "example.fixture.pack"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let script = Self.script.deletingLastPathComponent().appendingPathComponent("notarize.sh")

        // without the key's variables, whatever this shell has: the script can never reach Apple from here
        let outcome = BoundedProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["-u", "NOTARY_KEY_ID", "-u", "NOTARY_ISSUER", "/bin/bash", script.path, app.path], timeout: 60)

        #expect(outcome.end == .exited(1))
        #expect(outcome.standardError.contains("not a distribution build"), "\(outcome.standardError)")
    }

    /// The stamp is read from the bundle the program was started from: started through a link from another folder there is
    /// none. A developer's signature travels inside the executable, so a signed copy drops the variables all the same.
    @Test("a copy signed by a developer drops the test variables however it was started")
    func signedCopy() {
        setenv("SE_H4_PROBE", "x", 1)
        defer { unsetenv("SE_H4_PROBE") }
        let mine = ["SE_H4_PROBE": "x"]
        #expect(DistributionBuild.scrubEnvironment(info: nil, env: mine, teamSigned: { false }).isEmpty, "a plain build keeps them")
        #expect(DistributionBuild.scrubEnvironment(info: nil, env: mine, teamSigned: { true }) == ["SE_H4_PROBE"])
        #expect(getenv("SE_H4_PROBE") == nil)
        #expect(AppTrust.ownTeamID() == nil, "the test runner is not a developer-signed build")
    }
}
