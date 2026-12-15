import Darwin
import Foundation

/// Which file this is, whatever it is called: the device and the inode. A renamed item keeps it.
public struct GetInfoFileID: Sendable, Hashable {
    public let device: Int32
    public let inode: UInt64
    public init(device: Int32, inode: UInt64) {
        self.device = device
        self.inode = inode
    }
}

/// Everything Get Info's General, Name & Extension and Sharing & Permissions sections say about one item, read in one go off the main
/// thread. A plain value: the window re-reads it whenever the item changes on disk and shows the new one.
public struct GetInfoFacts: Sendable, Equatable {
    public var url: URL
    /// The file's name as it is on disk, extension included (Finder's Name & Extension field).
    public var name: String
    /// "PDF document", "Folder", "Alias" — the words Finder's Kind says.
    public var kind: String
    public var contentType: String?
    /// A real folder you can enter — not a package, not a link.
    public var isDirectory: Bool
    /// A folder with a package extension (`Foo.app`): a file to the user, a folder to the disk.
    public var isPackage: Bool
    public var isSymlink: Bool
    /// What a link points at (as written), for the "Original" line.
    public var linkDestination: String?
    public var isApplication: Bool
    /// An app's version ("1.2.3"), for the line Finder adds to an application's General section.
    public var version: String?
    /// Bytes of the file's data (`st_size`); meaningless for a folder, whose size is counted by walking it.
    public var logicalSize: Int64
    /// What the file occupies on the disk (`st_blocks`).
    public var allocatedSize: Int64
    public var created: Date?
    public var modified: Date?
    /// The time of the last read, from the file system: what is left when Spotlight has no "last opened" date.
    public var accessed: Date?
    public var ownerID: UInt32
    public var ownerName: String?
    public var groupID: UInt32
    public var groupName: String?
    /// The permission bits (`0o644`).
    public var mode: UInt16
    /// The "Locked" checkbox (the `uchg` flag).
    public var isLocked: Bool
    public var hasHiddenExtension: Bool
    public var hasExtension: Bool
    public var volumeName: String?
    /// The names of the item's Finder tags, in the order Finder keeps them (no colours: those are the tags story's).
    public var tagNames: [String]
    public var fileID: GetInfoFileID

    /// Size is counted by walking: a folder or a package, and not a link to one.
    public var needsWalk: Bool { (isDirectory || isPackage) && !isSymlink }

    /// "Document.pdf" → "Document": the name without its extension (a folder has none that matters).
    public var baseName: String { isDirectory ? name : (name as NSString).deletingPathExtension }
}

public enum GetInfoReader {
    /// The facts about the item at `url`, or `nil` when it is not there (any more). Blocking; never throws.
    public static func read(_ url: URL, user: GetInfoPermissions.User = .current) -> GetInfoFacts? {
        let path = url.path
        var link = stat()
        guard lstat(path, &link) == 0 else { return nil }
        let isSymlink = link.st_mode & S_IFMT == S_IFLNK
        let isDirectoryOnDisk = link.st_mode & S_IFMT == S_IFDIR
        let name = PathUtil.normalize(path) == "/" ? rootName(url) : url.lastPathComponent
        let isPackage = isDirectoryOnDisk && Packages.isPackageName(name)

        var keys: Set<URLResourceKey> = [
            .localizedTypeDescriptionKey, .contentTypeKey, .isApplicationKey, .hasHiddenExtensionKey, .isUserImmutableKey,
            .volumeNameKey,
        ]
        // a fresh URL: a `URL` caches the resource values it has read, and this is called again for the same item as it changes
        let fresh = URL(fileURLWithPath: path, isDirectory: isDirectoryOnDisk)
        if TagStorage.systemMayRead(fresh) { keys.insert(.tagNamesKey) }
        let values = try? fresh.resourceValues(forKeys: keys)
        let kind: String = {
            if isDirectoryOnDisk, !isPackage { return values?.localizedTypeDescription ?? Kinds.kind(forName: name, isDirectory: true) }
            let said = values?.localizedTypeDescription.flatMap { $0.isEmpty ? nil : $0 }
            return said ?? Kinds.kind(forName: name, isDirectory: false, isPackage: isPackage)
        }()

        let isApplication = values?.isApplication ?? Packages.isApplication(name: name, isPackage: isPackage)
        var version: String?
        if isApplication, isPackage, let info = Bundle(url: fresh)?.infoDictionary {
            version = (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String)
        }
        let hasExtension = !isDirectoryOnDisk || isPackage ? !Kinds.ext(of: name).isEmpty : false

        return GetInfoFacts(
            url: url, name: name, kind: kind, contentType: values?.contentType?.identifier,
            isDirectory: isDirectoryOnDisk && !isPackage, isPackage: isPackage, isSymlink: isSymlink,
            linkDestination: isSymlink ? (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) : nil,
            isApplication: isApplication, version: version,
            logicalSize: Int64(link.st_size), allocatedSize: Int64(link.st_blocks) * 512,
            created: date(link.st_birthtimespec), modified: date(link.st_mtimespec), accessed: date(link.st_atimespec),
            ownerID: link.st_uid, ownerName: userName(link.st_uid), groupID: link.st_gid, groupName: groupName(link.st_gid),
            mode: UInt16(link.st_mode & 0o7777), isLocked: values?.isUserImmutable ?? false,
            hasHiddenExtension: values?.hasHiddenExtension ?? false, hasExtension: hasExtension, volumeName: values?.volumeName,
            tagNames: values?.tagNames ?? [], fileID: GetInfoFileID(device: link.st_dev, inode: link.st_ino))
    }

    /// The name Finder gives `/`: its volume's ("Macintosh HD").
    private static func rootName(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "/"
    }

    private static func date(_ spec: timespec) -> Date? {
        guard spec.tv_sec != 0 || spec.tv_nsec != 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(spec.tv_sec) + TimeInterval(spec.tv_nsec) / 1_000_000_000)
    }

    /// The account name of a user id (`nil` for a number the system does not know).
    public static func userName(_ uid: UInt32) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        guard getpwuid_r(uid, &record, &buffer, buffer.count, &result) == 0, let result else { return nil }
        return String(cString: result.pointee.pw_name)
    }

    public static func groupName(_ gid: UInt32) -> String? {
        var buffer = [CChar](repeating: 0, count: 1024)
        var record = group()
        var result: UnsafeMutablePointer<group>?
        guard getgrgid_r(gid, &record, &buffer, buffer.count, &result) == 0, let result else { return nil }
        return String(cString: result.pointee.gr_name)
    }
}

extension GetInfoPermissions.User {
    /// The person running the app: their user id and every group they belong to.
    public static var current: GetInfoPermissions.User {
        var groups = Set<UInt32>([getgid()])
        let count = getgroups(0, nil)
        if count > 0 {
            var list = [gid_t](repeating: 0, count: Int(count))
            let got = getgroups(count, &list)
            if got > 0 { for gid in list.prefix(Int(got)) { groups.insert(gid) } }
        }
        return GetInfoPermissions.User(uid: getuid(), gids: groups)
    }
}
