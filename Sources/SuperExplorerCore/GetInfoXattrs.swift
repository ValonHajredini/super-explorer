import Darwin
import Foundation

/// Why one of Get Info's small writes (a comment, an app for this file, the lock, the permissions) did not happen, in plain words.
public struct GetInfoWriteFailure: Error, Sendable, Equatable {
    /// `errno`.
    public let code: Int32

    public init(code: Int32) { self.code = code }

    public var sentence: String {
        switch code {
        case EACCES, EPERM: String(localized: "You don’t have permission to change this item.")
        case EROFS: String(localized: "The disk is read-only.")
        case ENOTSUP, ENOATTR: String(localized: "This disk can’t keep that information.")
        case ENOENT: String(localized: "The item is no longer there.")
        case ENOSPC, EDQUOT: String(localized: "The disk is full.")
        default: String(localized: "It couldn’t be changed (error \(code)).")
        }
    }
}

/// Reading and writing one extended attribute — the place macOS keeps what Finder shows in Get Info that is not in the file's
/// data: the comment, the app chosen for one file, the tags. Blocking file system calls: off the main thread.
public enum GetInfoXattr {
    /// The attribute's bytes; `nil` when the item has none (or cannot be asked).
    public static func read(_ name: String, at url: URL) -> Data? {
        let path = url.path
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        if size == 0 { return Data() }
        var buffer = [UInt8](repeating: 0, count: size)
        let got = buffer.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return got >= 0 ? Data(buffer.prefix(got)) : nil
    }

    /// Writes the attribute; `nil` removes it (no attribute is not a failure).
    @discardableResult
    public static func write(_ data: Data?, name: String, at url: URL) -> GetInfoWriteFailure? {
        let path = url.path
        guard let data else {
            if removexattr(path, name, XATTR_NOFOLLOW) != 0, errno != ENOATTR { return GetInfoWriteFailure(code: errno) }
            return nil
        }
        let result = data.withUnsafeBytes { setxattr(path, name, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
        return result == 0 ? nil : GetInfoWriteFailure(code: errno)
    }

    /// A property list (the attributes Finder writes are binary plists) read as a value.
    static func plist(_ name: String, at url: URL) -> Any? {
        guard let data = read(name, at: url), !data.isEmpty else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }

    static func writePlist(_ value: Any?, name: String, at url: URL) -> GetInfoWriteFailure? {
        guard let value else { return write(nil, name: name, at: url) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else {
            return GetInfoWriteFailure(code: EINVAL)
        }
        return write(data, name: name, at: url)
    }
}

/// The comment of Finder's Get Info (`kMDItemFinderComment`): a string in a binary property list in an extended attribute — what Finder
/// writes next to its own copy in the folder's `.DS_Store`, and what Spotlight indexes. A comment Finder wrote shows here; whether Finder's
/// window shows one written here (it may prefer its `.DS_Store` copy, which nothing but Finder writes) is a check by hand.
public enum GetInfoComment {
    public static let attribute = "com.apple.metadata:kMDItemFinderComment"

    /// The comment ("" when there is none).
    public static func read(_ url: URL) -> String {
        (GetInfoXattr.plist(attribute, at: url) as? String) ?? ""
    }

    /// Saves the comment; an empty one (or only white space) removes it, as Finder's does.
    @discardableResult
    public static func write(_ comment: String, to url: URL) -> GetInfoWriteFailure? {
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        return GetInfoXattr.writePlist(trimmed.isEmpty ? nil : comment, name: attribute, at: url)
    }
}

/// The app chosen for ONE file in Finder's Get Info ▸ Open with (`com.apple.LaunchServices.OpenWith`): LaunchServices honours it
/// whenever the file is opened. "Change All…" is something else (a default per file type, `NSWorkspace.setDefaultApplication`).
public enum GetInfoOpenWith {
    public static let attribute = "com.apple.LaunchServices.OpenWith"

    public struct Binding: Sendable, Equatable {
        public var bundleIdentifier: String
        public var path: String
        public init(bundleIdentifier: String, path: String) {
            self.bundleIdentifier = bundleIdentifier
            self.path = path
        }
    }

    public static func read(_ url: URL) -> Binding? {
        guard let dictionary = GetInfoXattr.plist(attribute, at: url) as? [String: Any] else { return nil }
        guard let id = dictionary["bundleidentifier"] as? String, let path = dictionary["path"] as? String else { return nil }
        return Binding(bundleIdentifier: id, path: path)
    }

    /// Chooses the app for this file; `nil` goes back to the type's default app (the attribute goes away).
    @discardableResult
    public static func write(_ binding: Binding?, to url: URL) -> GetInfoWriteFailure? {
        guard let binding else { return GetInfoXattr.writePlist(nil, name: attribute, at: url) }
        let dictionary: [String: Any] = ["version": 1, "bundleidentifier": binding.bundleIdentifier, "path": binding.path]
        return GetInfoXattr.writePlist(dictionary, name: attribute, at: url)
    }
}
