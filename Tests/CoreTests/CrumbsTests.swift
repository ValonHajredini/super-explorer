import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Status bar · path crumbs")
struct CrumbsTests {
    @Test func aPathIsOneCrumbPerFolderFromTheVolume() {
        let crumbs = Crumbs.folders(of: PathUtil.url("/Users/me/Projects"), rootName: "Macintosh HD")
        #expect(crumbs.map(\.label) == ["Macintosh HD", "Users", "me", "Projects"])
        #expect(crumbs.map(\.url.path) == ["/", "/Users", "/Users/me", "/Users/me/Projects"])
    }

    @Test func theRootIsJustTheVolume() {
        let crumbs = Crumbs.folders(of: PathUtil.url("/"), rootName: "Macintosh HD")
        #expect(crumbs.map(\.label) == ["Macintosh HD"] && crumbs[0].url.path == "/")
    }

    @Test func aDriveStartsAtItsName() {
        let crumbs = Crumbs.folders(of: PathUtil.url("/Volumes/Samsung T7/Photos/2026"), rootName: "Macintosh HD")
        #expect(crumbs.map(\.label) == ["Samsung T7", "Photos", "2026"])
        #expect(crumbs.map(\.url.path) == ["/Volumes/Samsung T7", "/Volumes/Samsung T7/Photos", "/Volumes/Samsung T7/Photos/2026"])
        #expect(Crumbs.folders(of: PathUtil.url("/Volumes/Samsung T7"), rootName: "Macintosh HD").map(\.label) == ["Samsung T7"])
    }

    @Test func aFolderNamedVolumesElsewhereIsAnOrdinaryFolder() {
        let crumbs = Crumbs.folders(of: PathUtil.url("/Users/me/Volumes"), rootName: "Macintosh HD")
        #expect(crumbs.map(\.label) == ["Macintosh HD", "Users", "me", "Volumes"])
        // a lone /Volumes (the list of drives) is a folder of the boot volume
        #expect(Crumbs.folders(of: PathUtil.url("/Volumes"), rootName: "Macintosh HD").map(\.label) == ["Macintosh HD", "Volumes"])
    }

    @Test func namesKeepTheirOwnCharacters() {
        let crumbs = Crumbs.folders(of: PathUtil.url("/tmp/Ünï cödé/a b"), rootName: "HD")
        #expect(crumbs.map(\.label) == ["HD", "tmp", "Ünï cödé", "a b"])
        #expect(crumbs.last?.url.path == "/tmp/Ünï cödé/a b")
    }
}
