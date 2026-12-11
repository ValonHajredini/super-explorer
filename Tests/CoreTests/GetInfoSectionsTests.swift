import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Get Info · sections")
struct GetInfoSectionsTests {
    private func facts(_ name: String, folder: Bool = false, app: Bool = false, link: Bool = false, path: String? = nil) -> GetInfoFacts {
        var f = GetInfoFacts(
            url: URL(fileURLWithPath: path ?? "/tmp/\(name)"), name: name, kind: "x", contentType: nil, isDirectory: folder, isPackage: app,
            isSymlink: link, linkDestination: nil, isApplication: app, version: nil, logicalSize: 0, allocatedSize: 0, created: nil,
            modified: nil, accessed: nil, ownerID: 501, ownerName: "me", groupID: 20, groupName: "staff", mode: 0o644, isLocked: false,
            hasHiddenExtension: false, hasExtension: true, volumeName: nil, tagNames: [], fileID: .init(device: 1, inode: 1))
        f.isDirectory = folder
        return f
    }

    @Test func titlesAreFinders() {
        #expect(GetInfoSection.allCases.map(\.title) == ["General", "More Info", "Name & Extension", "Comments", "Open with", "Preview", "Sharing & Permissions"])
    }

    @Test func aFileShowsEverythingItHasSomethingFor() {
        let all = GetInfoSection.shown(for: facts("a.txt"), hasMoreInfo: true, hasPreview: true)
        #expect(all == GetInfoSection.allCases)
        let bare = GetInfoSection.shown(for: facts("a.txt"), hasMoreInfo: false, hasPreview: false)
        #expect(bare == [.general, .nameAndExtension, .comments, .openWith, .permissions])
    }

    @Test func aFolderOrAnAppOpensItself() {
        let folder = GetInfoSection.shown(for: facts("Docs", folder: true), hasMoreInfo: false, hasPreview: true)
        #expect(!folder.contains(.openWith) && !folder.contains(.preview))
        let app = GetInfoSection.shown(for: facts("Foo.app", app: true), hasMoreInfo: false, hasPreview: false)
        #expect(!app.contains(.openWith))
        let link = GetInfoSection.shown(for: facts("alias", link: true), hasMoreInfo: false, hasPreview: false)
        #expect(!link.contains(.openWith))
    }

    @Test func theStartupDiskCannotBeRenamedOrCommented() {
        let root = GetInfoSection.shown(for: facts("Macintosh HD", folder: true, path: "/"), hasMoreInfo: false, hasPreview: false)
        #expect(root == [.general, .permissions])
    }

    @Test func commentsAndOpenWithStartClosed() {
        let state = GetInfoSectionState()
        for section in GetInfoSection.allCases {
            #expect(state.isOpen(section) == (section != .comments && section != .openWith), "\(section)")
        }
    }

    @Test func aChoiceIsRememberedAndTheDefaultIsNotStored() throws {
        var state = GetInfoSectionState()
        state.set(.comments, open: true)
        state.set(.general, open: false)
        #expect(state.isOpen(.comments) && !state.isOpen(.general))
        #expect(state.overrides == ["comments": true, "general": false])
        // putting a section back to its default forgets it
        state.set(.comments, open: false)
        #expect(state.overrides == ["general": false])
        // it survives the settings file
        let data = try JSONEncoder().encode(state)
        let back = try JSONDecoder().decode(GetInfoSectionState.self, from: data)
        #expect(back == state && !back.isOpen(.general))
        // a file from a version that stored nothing (or something else) reads as "all defaults"
        let empty = try JSONDecoder().decode(GetInfoSectionState.self, from: Data("{}".utf8))
        #expect(empty == GetInfoSectionState())
        let junk = try JSONDecoder().decode(GetInfoSectionState.self, from: Data(#"{"overrides": 7}"#.utf8))
        #expect(junk == GetInfoSectionState())
    }

    @Test func aSummaryShowsOnlyGeneral() {
        #expect(GetInfoSection.summary == [.general])
    }
}
