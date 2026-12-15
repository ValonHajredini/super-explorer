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
}
