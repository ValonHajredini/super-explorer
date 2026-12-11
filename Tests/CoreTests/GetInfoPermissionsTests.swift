import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Get Info · permissions")
struct GetInfoPermissionsTests {
    private let me = GetInfoPermissions.User(uid: 501, gids: [20, 12])

    @Test func privilegesComeFromTheReadAndWriteBits() {
        #expect(GetInfoPermissions.privilege(in: 0o644, for: .owner) == .readWrite)
        #expect(GetInfoPermissions.privilege(in: 0o644, for: .group) == .readOnly)
        #expect(GetInfoPermissions.privilege(in: 0o644, for: .everyone) == .readOnly)
        #expect(GetInfoPermissions.privilege(in: 0o600, for: .everyone) == .none)
        #expect(GetInfoPermissions.privilege(in: 0o722, for: .group) == .writeOnly)
        // execute is not a Finder privilege
        #expect(GetInfoPermissions.privilege(in: 0o711, for: .group) == .none)
        #expect(GetInfoPermissions.privilege(in: 0o755, for: .everyone) == .readOnly)
    }

    @Test func theLineOnTopFollowsTheClassTheUserIsIn() {
        // the owner is judged by the owner bits, even when the group would let them do more
        #expect(GetInfoPermissions.access(of: me, ownerID: 501, groupID: 20, mode: 0o477) == .readOnly)
        // a member of the group by the group bits
        #expect(GetInfoPermissions.access(of: me, ownerID: 0, groupID: 20, mode: 0o664) == .readWrite)
        #expect(GetInfoPermissions.access(of: me, ownerID: 0, groupID: 12, mode: 0o640) == .readOnly)
        // everyone else by the last three
        #expect(GetInfoPermissions.access(of: me, ownerID: 0, groupID: 80, mode: 0o644) == .readOnly)
        #expect(GetInfoPermissions.access(of: me, ownerID: 0, groupID: 80, mode: 0o640) == .none)
        // root can do what it likes
        #expect(GetInfoPermissions.access(of: .init(uid: 0, gids: [0]), ownerID: 501, groupID: 20, mode: 0o000) == .readWrite)
    }

    @Test func theSentencesAreFinders() {
        #expect(GetInfoPrivilege.readWrite.youCanLine == "You can read and write")
        #expect(GetInfoPrivilege.readOnly.youCanLine == "You can only read")
        #expect(GetInfoPrivilege.none.youCanLine == "You have no access")
        #expect(GetInfoPrivilege.readWrite.title(isFolder: false) == "Read & Write")
        #expect(GetInfoPrivilege.readOnly.title(isFolder: true) == "Read only")
        #expect(GetInfoPrivilege.none.title(isFolder: false) == "No Access")
        #expect(GetInfoPrivilege.writeOnly.title(isFolder: true) == "Write only (Drop Box)")
        #expect(GetInfoPrivilege.writeOnly.title(isFolder: false) == "Write only")
        // a file is never a drop box
        #expect(GetInfoPrivilege.choices(isFolder: false) == [.readWrite, .readOnly, .none])
        #expect(GetInfoPrivilege.choices(isFolder: true).count == 4)
        // a file that is write-only already keeps that line, so its pop-up can show what it has
        #expect(GetInfoPrivilege.choices(isFolder: false, current: .writeOnly) == [.readWrite, .readOnly, .writeOnly, .none])
        #expect(GetInfoPrivilege.choices(isFolder: false, current: .readOnly) == [.readWrite, .readOnly, .none])
        #expect(GetInfoPrivilege.choices(isFolder: true, current: .writeOnly).count == 4)
    }

    @Test func settingAClassKeepsTheFolderEnterableAndTheScriptExecutable() {
        // folder: r-x / rwx / -wx / ---
        #expect(GetInfoPermissions.setting(.readOnly, for: .owner, in: 0o755, isFolder: true) == 0o555)
        #expect(GetInfoPermissions.setting(.readWrite, for: .group, in: 0o700, isFolder: true) == 0o770)
        #expect(GetInfoPermissions.setting(.writeOnly, for: .everyone, in: 0o755, isFolder: true) == 0o753)
        #expect(GetInfoPermissions.setting(.none, for: .group, in: 0o755, isFolder: true) == 0o705)
        // file: only read / write change, the execute bit stays unless the class gets nothing
        #expect(GetInfoPermissions.setting(.readOnly, for: .owner, in: 0o755, isFolder: false) == 0o555)
        #expect(GetInfoPermissions.setting(.readWrite, for: .owner, in: 0o444, isFolder: false) == 0o644)
        #expect(GetInfoPermissions.setting(.none, for: .everyone, in: 0o755, isFolder: false) == 0o750)
        #expect(GetInfoPermissions.setting(.readOnly, for: .group, in: 0o600, isFolder: false) == 0o640)
        // set-id and sticky bits are not ours to touch
        #expect(GetInfoPermissions.setting(.none, for: .everyone, in: 0o1777, isFolder: true) == 0o1770)
    }

    @Test func rowsNameTheUserAsMe() {
        let rows = GetInfoPermissions.rows(mode: 0o640, ownerID: 501, ownerName: "valon", groupID: 20, groupName: "staff", user: me)
        #expect(rows.map(\.name) == ["valon (Me)", "staff", "everyone"])
        #expect(rows.map(\.privilege) == [.readWrite, .readOnly, .none])
        let others = GetInfoPermissions.rows(mode: 0o644, ownerID: 0, ownerName: "root", groupID: 80, groupName: nil, user: me)
        #expect(others.map(\.name) == ["root", "80", "everyone"])
    }

    @Test func onlyYourOwnUnlockedItemsCanBeChanged() {
        #expect(GetInfoPermissions.canChange(user: me, ownerID: 501, isLocked: false))
        #expect(!GetInfoPermissions.canChange(user: me, ownerID: 0, isLocked: false))
        #expect(!GetInfoPermissions.canChange(user: me, ownerID: 501, isLocked: true))
    }

    @Test func octalPadsToThreeDigits() {
        #expect(GetInfoPermissions.octal(0o644) == "644")
        #expect(GetInfoPermissions.octal(0o7) == "007")
        #expect(GetInfoPermissions.octal(0o100755) == "755")
    }
}
