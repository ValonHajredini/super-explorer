import Foundation
import Testing

/// H1 — looking at a media file never goes online. Every `AVURLAsset` carries the reference restriction because there is one
/// place that makes them; this reads the sources and fails when a second place appears.
@Suite("H1 · One place makes media assets")
struct H1_MediaAssetTests {
    static let factory = "Features/PreviewMedia/MediaProbe.swift"

    /// The ways to open a file or URL with AVFoundation that skip the factory's restriction.
    static let openers = [
        "AVURLAsset(", "AVAsset(url:", "AVPlayer(url:", "AVPlayerItem(url:", "AVMovie(url:", "AVMutableMovie(url:",
    ]

    static func sources() throws -> [(path: String, text: String)] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let walker = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var found: [(String, String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            found.append((url.path, try String(contentsOf: url, encoding: .utf8)))
        }
        return found
    }

    @Test("no source file opens media except through MediaProbe.asset")
    func oneFactory() throws {
        let sources = try Self.sources()
        #expect(sources.count > 100, "the walk found the sources")
        for (path, text) in sources where !path.hasSuffix(Self.factory) {
            for opener in Self.openers {
                #expect(!text.contains(opener), "\(path) uses \(opener)…) — use MediaProbe.asset(url)")
            }
        }
    }

    @Test("the factory forbids references from a local file to the network")
    func restricted() throws {
        let factory = try #require(try Self.sources().first { $0.path.hasSuffix(Self.factory) })
        #expect(factory.text.contains("AVAssetReferenceRestrictions.forbidLocalReferenceToRemote"))
    }
}
