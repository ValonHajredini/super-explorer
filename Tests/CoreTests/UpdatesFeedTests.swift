import Foundation
import Testing

@testable import SuperExplorerCore

/// X19 · Updates: reading GitHub's answer and deciding whether it is an update. The fixture is a trimmed copy of the real
/// `releases/latest` answer of ValonHajredini/super-explorer on 15 December 2026.
@Suite("Updates · the release feed")
struct UpdatesFeedTests {
    static let real = """
        {
          "tag_name": "v0.9.3",
          "name": "Super Explorer 0.9.3",
          "draft": false,
          "prerelease": false,
          "html_url": "https://github.com/ValonHajredini/super-explorer/releases/tag/v0.9.3",
          "published_at": "2026-12-15T01:04:52Z",
          "body": "## Picture and video viewer\\n\\nDouble-click a picture or a video and it opens in a window of its own.\\n",
          "assets": [
            {
              "name": "Super-Explorer-0.9.3.dmg",
              "content_type": "application/x-apple-diskimage",
              "state": "uploaded",
              "size": 7531887,
              "digest": "sha256:15ae2d1a4ba14cea2762a579c48aadf2709707f16f512dbd6d0e48ace86333d1",
              "browser_download_url": "https://github.com/ValonHajredini/super-explorer/releases/download/v0.9.3/Super-Explorer-0.9.3.dmg"
            }
          ]
        }
        """

    private func data(_ text: String) -> Data { Data(text.utf8) }

    private func changed(_ edit: (inout [String: Any]) -> Void) -> Data {
        var object = (try! JSONSerialization.jsonObject(with: data(Self.real))) as! [String: Any]
        edit(&object)
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test func theRealAnswerIsRead() throws {
        guard case .release(let release) = UpdateFeed.parse(data(Self.real)) else { Issue.record("not a release"); return }
        #expect(release.tag == "v0.9.3")
        #expect(release.versionText == "0.9.3")
        #expect(release.title == "Super Explorer 0.9.3")
        #expect(release.pageURL.absoluteString == "https://github.com/ValonHajredini/super-explorer/releases/tag/v0.9.3")
        #expect(release.asset.name == "Super-Explorer-0.9.3.dmg")
        #expect(release.asset.size == 7_531_887)
        #expect(release.asset.url.absoluteString.hasSuffix("/v0.9.3/Super-Explorer-0.9.3.dmg"))
        #expect(release.asset.sha256 == "15ae2d1a4ba14cea2762a579c48aadf2709707f16f512dbd6d0e48ace86333d1")
        #expect(release.notes.hasPrefix("## Picture and video viewer"))
    }

    @Test func aNewerReleaseIsAnUpdateAndTheSameOrOlderIsNot() {
        guard case .available(let release) = UpdateCheckOutcome.decide(current: "0.9.2", feed: data(Self.real)) else {
            Issue.record("0.9.3 should be an update for 0.9.2")
            return
        }
        #expect(release.versionText == "0.9.3")
        #expect(UpdateCheckOutcome.decide(current: "0.9.3", feed: data(Self.real)) == .upToDate)
        #expect(UpdateCheckOutcome.decide(current: "0.9.4", feed: data(Self.real)) == .upToDate)
        #expect(UpdateCheckOutcome.decide(current: "0.10.0", feed: data(Self.real)) == .upToDate)
    }

    @Test func tenIsHigherThanNine() {
        let feed = changed {
            $0["tag_name"] = "v0.9.10"
        }
        if case .available = UpdateCheckOutcome.decide(current: "0.9.9", feed: feed) {} else { Issue.record("0.9.10 is higher than 0.9.9") }
        #expect(UpdateCheckOutcome.decide(current: "0.9.10", feed: feed) == .upToDate)
    }

    @Test func draftsAndPreReleasesAreNotOffered() {
        #expect(UpdateCheckOutcome.decide(current: "0.1.0", feed: changed { $0["draft"] = true }) == .upToDate)
        #expect(UpdateCheckOutcome.decide(current: "0.1.0", feed: changed { $0["prerelease"] = true }) == .upToDate)
        #expect(UpdateFeed.parse(changed { $0["draft"] = true }) == .notForUsers)
    }

    @Test func aReleaseTagMayBeAPreReleaseVersionButIsStillLowerThanItsPlainVersion() {
        let beta = changed { $0["tag_name"] = "v0.9.3-beta.1" }
        #expect(UpdateCheckOutcome.decide(current: "0.9.3", feed: beta) == .upToDate)
        if case .available = UpdateCheckOutcome.decide(current: "0.9.2", feed: beta) {} else { Issue.record("0.9.3-beta.1 is higher than 0.9.2") }
    }

    @Test func theDiskImageIsTheFirstDmgThatIsUploaded() {
        let feed = changed {
            $0["assets"] = [
                ["name": "notes.txt", "state": "uploaded", "browser_download_url": "https://example.com/notes.txt"],
                ["name": "Half.dmg", "state": "new", "browser_download_url": "https://example.com/Half.dmg"],
                ["name": "Super-Explorer-0.9.3.DMG", "state": "uploaded", "browser_download_url": "https://example.com/real.dmg"],
                ["name": "Other.dmg", "state": "uploaded", "browser_download_url": "https://example.com/other.dmg"],
            ]
        }
        guard case .release(let release) = UpdateFeed.parse(feed) else { Issue.record("not a release"); return }
        #expect(release.asset.name == "Super-Explorer-0.9.3.DMG")
        #expect(release.asset.url.absoluteString == "https://example.com/real.dmg")
        #expect(release.asset.sha256 == nil)
    }

    @Test func aNewerReleaseWithoutADiskImageIsATroubleAnOldOneIsNot() {
        let none = changed { $0["assets"] = [] }
        #expect(UpdateCheckOutcome.decide(current: "0.9.2", feed: none) == .failed(.noDiskImage(version: "0.9.3")))
        #expect(UpdateCheckOutcome.decide(current: "0.9.3", feed: none) == .upToDate)
    }

    @Test func answersThatAreNotReleasesAreUnreadable() {
        #expect(UpdateCheckOutcome.decide(current: "0.9.2", feed: data("not json")) == .failed(.unreadableAnswer))
        #expect(UpdateCheckOutcome.decide(current: "0.9.2", feed: data("[]")) == .failed(.unreadableAnswer))
        #expect(UpdateCheckOutcome.decide(current: "0.9.2", feed: data("{\"message\":\"Not Found\"}")) == .failed(.unreadableAnswer))
        #expect(UpdateCheckOutcome.decide(current: "0.9.2", feed: changed { $0["tag_name"] = "nightly" }) == .failed(.unreadableAnswer))
        #expect(UpdateCheckOutcome.decide(current: "0.9.2", feed: changed { $0["html_url"] = "javascript:alert(1)" }) == .failed(.unreadableAnswer))
    }

    @Test func aRunningVersionThatIsNoVersionCountsAsZero() {
        if case .available = UpdateCheckOutcome.decide(current: "dev", feed: data(Self.real)) {} else { Issue.record("anything beats dev") }
    }

    @Test func onlyAWholeSha256DigestCounts() {
        let hex = String(repeating: "ab", count: 32)
        #expect(UpdateFeed.sha256(fromDigest: "sha256:\(hex)") == hex)
        #expect(UpdateFeed.sha256(fromDigest: "SHA256:\(hex.uppercased())") == hex)
        #expect(UpdateFeed.sha256(fromDigest: "sha512:\(hex)") == nil)
        #expect(UpdateFeed.sha256(fromDigest: "sha256:abc") == nil)
        #expect(UpdateFeed.sha256(fromDigest: "sha256:" + String(repeating: "zz", count: 32)) == nil)
        #expect(UpdateFeed.sha256(fromDigest: nil) == nil)
    }

    // MARK: addresses

    @Test func theFeedAndTheDownloadAreSecureExceptInATestRunOnThisMachine() {
        let https = URL(string: "https://api.github.com/repos/x/y/releases/latest")!
        let loopback = URL(string: "http://127.0.0.1:5000/feed")!
        let remote = URL(string: "http://example.com/feed")!
        #expect(UpdateAddress.isAcceptable(https, isE2E: false))
        #expect(!UpdateAddress.isAcceptable(loopback, isE2E: false))
        #expect(UpdateAddress.isAcceptable(loopback, isE2E: true))
        #expect(UpdateAddress.isAcceptable(URL(string: "http://localhost:80/x")!, isE2E: true))
        #expect(!UpdateAddress.isAcceptable(remote, isE2E: true), "a test run may only reach this machine over plain http")
        #expect(!UpdateAddress.isAcceptable(URL(string: "ftp://example.com/x")!, isE2E: true))
        #expect(!UpdateAddress.isAcceptable(URL(string: "file:///etc/passwd")!, isE2E: true))
    }

    @Test func theOverrideIsOnlyHeardInATestRun() {
        let plist = "https://api.github.com/repos/ValonHajredini/super-explorer/releases/latest"
        let override = URL(string: "http://127.0.0.1:5000/feed")!
        #expect(UpdateAddress.feed(infoValue: plist, override: override, isE2E: false)?.absoluteString == plist)
        #expect(UpdateAddress.feed(infoValue: plist, override: override, isE2E: true) == override)
        #expect(UpdateAddress.feed(infoValue: plist, override: nil, isE2E: true)?.absoluteString == plist)
        #expect(UpdateAddress.feed(infoValue: nil, override: nil, isE2E: false) == nil)
        #expect(UpdateAddress.feed(infoValue: "http://example.com/feed", override: nil, isE2E: false) == nil)
        #expect(UpdateAddress.feed(infoValue: plist, override: URL(string: "http://example.com/x")!, isE2E: true) == nil)
    }
}
