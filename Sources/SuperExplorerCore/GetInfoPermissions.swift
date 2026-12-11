import Foundation

/// What Finder's "Sharing & Permissions" section says: three classes of people (the owner, the owner's group, everyone else),
/// each with one of Finder's privilege names, and the one line on top — "You can read and write". Pure: the rules read mode bits,
/// the app side asks the system for the numbers.
public enum GetInfoPrivilege: Sendable, Hashable, CaseIterable {
    case readWrite
    case readOnly
    case writeOnly
    case none

    /// Finder's popup wording. Write only is a Drop Box on a folder (`-wx`), plain "Write only" on a file.
    public func title(isFolder: Bool) -> String {
        switch self {
        case .readWrite: String(localized: "Read & Write")
        case .readOnly: String(localized: "Read only")
        case .writeOnly: isFolder ? String(localized: "Write only (Drop Box)") : String(localized: "Write only")
        case .none: String(localized: "No Access")
        }
    }

    /// The line above the rows: what the person using the Mac may do with this item.
    public var youCanLine: String {
        switch self {
        case .readWrite: String(localized: "You can read and write")
        case .readOnly: String(localized: "You can only read")
        case .writeOnly: String(localized: "You can only write")
        case .none: String(localized: "You have no access")
        }
    }

    /// The choices Finder offers in a class's popup: all four for a folder, three for a file (a file is never a Drop Box).
    public static func choices(isFolder: Bool) -> [GetInfoPrivilege] {
        isFolder ? [.readWrite, .readOnly, .writeOnly, .none] : [.readWrite, .readOnly, .none]
    }

    /// The choices of a class whose privilege is `current` now: a file that is write-only already (`-w-`, set in a shell) keeps that
    /// line in its pop-up, so the pop-up can show what the file has.
    public static func choices(isFolder: Bool, current: GetInfoPrivilege) -> [GetInfoPrivilege] {
        let base = choices(isFolder: isFolder)
        return base.contains(current) ? base : allCases.filter { base.contains($0) || $0 == current }
    }
}

/// Owner, group or everyone — the rows of the section, top to bottom.
public enum GetInfoPermissionClass: String, Sendable, CaseIterable {
    case owner, group, everyone

    /// The bit position of the class's `rwx` triplet inside a mode (`0o700`, `0o070`, `0o007`).
    var shift: UInt16 {
        switch self {
        case .owner: 6
        case .group: 3
        case .everyone: 0
        }
    }
}

/// One row of the section.
public struct GetInfoPermissionRow: Sendable, Equatable, Identifiable {
    public var id: String { permissionClass.rawValue }
    public let permissionClass: GetInfoPermissionClass
    /// "valon (Me)", "staff", "everyone".
    public let name: String
    public let privilege: GetInfoPrivilege
}

public enum GetInfoPermissions {
    /// The person using the Mac, as the rules need them.
    public struct User: Sendable, Equatable {
        public var uid: UInt32
        public var gids: Set<UInt32>
        public init(uid: UInt32, gids: Set<UInt32>) {
            self.uid = uid
            self.gids = gids
        }
    }

    /// The privilege of one class in `mode` (only the read and write bits count; execute is not a Finder privilege).
    public static func privilege(in mode: UInt16, for permissionClass: GetInfoPermissionClass) -> GetInfoPrivilege {
        let bits = (mode >> permissionClass.shift) & 0o7
        let (read, write) = (bits & 0o4 != 0, bits & 0o2 != 0)
        switch (read, write) {
        case (true, true): return .readWrite
        case (true, false): return .readOnly
        case (false, true): return .writeOnly
        case (false, false): return .none
        }
    }

    /// What `user` may do: root may do anything with a file's contents; the owner is judged by the owner bits only (even when the
    /// group or everyone has more — the same rule `open(2)` applies), a member of the group by the group bits, anyone else by the last
    /// three. ACLs are not read (Finder would say "custom access").
    public static func access(of user: User, ownerID: UInt32, groupID: UInt32, mode: UInt16) -> GetInfoPrivilege {
        if user.uid == 0 { return .readWrite }
        if user.uid == ownerID { return privilege(in: mode, for: .owner) }
        if user.gids.contains(groupID) { return privilege(in: mode, for: .group) }
        return privilege(in: mode, for: .everyone)
    }

    /// `mode` with `permissionClass` set to `privilege`. A folder keeps its execute bit exactly when the class may do something
    /// (`r-x`, `rwx`, `-wx`) — without it nobody could enter the folder; a file keeps whatever execute bit it had (a script stays a script).
    /// The set-id and sticky bits are left alone.
    public static func setting(
        _ privilege: GetInfoPrivilege, for permissionClass: GetInfoPermissionClass, in mode: UInt16, isFolder: Bool
    ) -> UInt16 {
        let shift = permissionClass.shift
        let keepExecute = (mode >> shift) & 0o1
        var bits: UInt16 = 0
        switch privilege {
        case .readWrite: bits = 0o6
        case .readOnly: bits = 0o4
        case .writeOnly: bits = 0o2
        case .none: bits = 0
        }
        // "No Access" is `---` for both; anything else keeps the folder enterable / the file's execute bit as it was
        if privilege != .none { bits |= isFolder ? 0o1 : keepExecute }
        return (mode & ~(0o7 << shift)) | (bits << shift)
    }

    /// The three rows. `ownerName` / `groupName` come from the system (`nil` = the number is all anyone knows).
    public static func rows(
        mode: UInt16, ownerID: UInt32, ownerName: String?, groupID: UInt32, groupName: String?, user: User
    ) -> [GetInfoPermissionRow] {
        let owner = ownerName ?? String(ownerID)
        let ownerLabel = user.uid == ownerID ? String(localized: "\(owner) (Me)") : owner
        return [
            GetInfoPermissionRow(permissionClass: .owner, name: ownerLabel, privilege: privilege(in: mode, for: .owner)),
            GetInfoPermissionRow(permissionClass: .group, name: groupName ?? String(groupID), privilege: privilege(in: mode, for: .group)),
            GetInfoPermissionRow(permissionClass: .everyone, name: String(localized: "everyone"), privilege: privilege(in: mode, for: .everyone)),
        ]
    }

    /// May the person change these privileges? Only on their own items, and not while the item is locked (`uchg` blocks `chmod`).
    /// Changing someone else's item needs an administrator — Finder's lock — which this window does not do.
    public static func canChange(user: User, ownerID: UInt32, isLocked: Bool) -> Bool {
        user.uid == ownerID && !isLocked
    }

    /// The octal text of a mode's permission bits ("644"), what `ls -l` and Finder's "Other" popup hint at; used in tooltips.
    public static func octal(_ mode: UInt16) -> String {
        String(mode & 0o777, radix: 8).leftPadded(to: 3)
    }
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String {
        count >= width ? self : String(repeating: "0", count: width - count) + self
    }
}
