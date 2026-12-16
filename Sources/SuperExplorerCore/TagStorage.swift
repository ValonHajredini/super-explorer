import Foundation

/// Reads and writes a file's Finder tags — the blocking file-system part (callers run it off the main thread).
/// Never throws at the caller: a file whose tags cannot be read for sure is reported (`.unreadable`) and never rewritten.
public enum TagStorage {
    /// The extended attribute Finder, Spotlight and `URLResourceValues.tagNames` share.
    public static let attribute = "com.apple.metadata:_kMDItemUserTags"

    public enum Raw: Sendable, Equatable {
        /// The file's tag strings (`[]` = untagged).
        case tags([String])
        /// The attribute is there but is not a list of strings, is beyond any real list of tags, or reading it failed:
        /// leave the file alone.
        case unreadable
    }

    /// The most an attribute of tags may be. A property list can name one long string thousands of times, so a few kilobytes
    /// from a disk image or a share would otherwise become gigabytes of names when a folder is listed.
    static let maxAttributeSize = 1 << 20
    static let maxTags = 500
    static let maxTagLength = 1_024

    public static func readRaw(_ url: URL) -> Raw { readRaw(url, options: 0) }

    /// Whether the system's own `tagNames` may be asked about this item: it copies every name the attribute lists, so it
    /// is not asked where `readRaw` refuses — neither for the item nor, if it is a symbolic link, for what it points at.
    public static func systemMayRead(_ url: URL) -> Bool {
        readRaw(url, options: 0) != .unreadable && readRaw(url, options: XATTR_NOFOLLOW) != .unreadable
    }

    private static func readRaw(_ url: URL, options: Int32) -> Raw {
        let path = url.path
        var size = getxattr(path, attribute, nil, 0, 0, options)
        if size < 0 { return errno == ENOATTR ? .tags([]) : .unreadable }
        if size == 0 { return .tags([]) }
        if size > maxAttributeSize { return .unreadable }
        var buffer = [UInt8](repeating: 0, count: size)
        size = getxattr(path, attribute, &buffer, buffer.count, 0, options)
        if size < 0 { return errno == ENOATTR ? .tags([]) : .unreadable }
        // counted as Foundation objects, which share a repeated name, before any of it is copied into a Swift string
        guard let list = try? PropertyListSerialization.propertyList(from: Data(buffer.prefix(size)), options: [], format: nil) as? NSArray,
            list.count <= maxTags, list.allSatisfy({ ($0 as? NSString).map { $0.length <= maxTagLength } ?? false })
        else { return .unreadable }
        return .tags(list.compactMap { $0 as? String })
    }

    /// The tags of one file as Finder would show them (colours as the file says; the app's `TagColorBook` fills the blanks).
    public static func read(_ url: URL) -> [FinderTag] {
        guard case .tags(let raws) = readRaw(url) else { return [] }
        return raws.map(TagCodec.parse)
    }

    /// The tags of every file in `urls` that has any; untagged and unreadable files are left out of the answer.
    public static func readMany(_ urls: [URL]) -> [URL: [FinderTag]] {
        var out: [URL: [FinderTag]] = [:]
        for url in urls {
            let tags = read(url)
            if !tags.isEmpty { out[url] = tags }
        }
        return out
    }

    public enum Change: Sendable, Equatable {
        /// The file now holds these strings (what it already held when the edit changed nothing).
        case done([String])
        /// Nothing was written: the tags could not be read for sure, or the write was refused.
        case failed
    }

    /// Read the file's tag strings, let `edit` change them, write the result. `edit` gets the strings as they are on disk.
    public static func change(_ url: URL, _ edit: ([String]) -> [String]) -> Change { changeKeepingBefore(url, edit).change }

    /// `change`, also answering the strings the file held before (`nil` when they could not be read) — what an undo puts back.
    public static func changeKeepingBefore(_ url: URL, _ edit: ([String]) -> [String]) -> (before: [String]?, change: Change) {
        guard case .tags(let before) = readRaw(url) else { return (nil, .failed) }
        let after = edit(before)
        if after == before { return (before, .done(before)) }
        return (before, write(after, to: url) ? .done(after) : .failed)
    }

    public enum Restore: Sendable, Equatable {
        /// The file holds the wanted strings now (it may have held them already).
        case done
        /// The file's tags were changed since (by the user, Finder, another app), or the file is not there any more: left alone.
        case changedSince
        /// The tags could not be read for sure, or the write was refused.
        case failed
    }

    /// Undo / redo of a tag edit: make `wanted` the file's tags, but only while it still holds `expected` (what the edit left) —
    /// a file whose tags changed since is left alone, as U1 leaves an item that changed since its operation.
    public static func restore(_ url: URL, expected: [String], wanted: [String]) -> Restore {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return .changedSince }  // gone (moved away behind our back, deleted)
        guard case .tags(let current) = readRaw(url) else { return .failed }
        if current == wanted { return .done }
        guard current == expected else { return .changedSince }
        return write(wanted, to: url) ? .done : .failed
    }

    /// Make `raws` the file's tags. The system's setter does it first (it also keeps the file's legacy colour label in step, which
    /// Finder and older software read); it writes the standard names with their colour index and every other name with `\n0`, so what
    /// it wrote is compared with `raws` and, when a custom tag lost its colour, the exact strings are written back.
    ///
    /// Taking the last tag off removes the attribute itself (measured on macOS 27.2: the setter leaves an EMPTY list behind, 42 bytes
    /// that still name the file in `xattr -l` and in every copy); the setter has already cleared the legacy label by then.
    @discardableResult
    public static func write(_ raws: [String], to url: URL) -> Bool {
        var target = url
        let names = raws.map(TagCodec.name(ofRaw:))
        let viaSystem: Bool
        if #available(macOS 26, *) {
            var values = URLResourceValues()
            values.tagNames = names
            viaSystem = (try? target.setResourceValues(values)) != nil
        } else {
            // macOS 15: `URLResourceValues.tagNames` has no setter before 26; the Foundation key behind it writes the same tags
            viaSystem = (try? (target as NSURL).setResourceValue(names as NSArray, forKey: .tagNamesKey)) != nil
        }
        if raws.isEmpty {
            // the setter follows a symbolic link, so does this (both act on the item the link points to, as every read here does)
            guard viaSystem else { return false }
            if removexattr(url.path, attribute, 0) == 0 || errno == ENOATTR { return true }
            return readRaw(url) == .tags([])  // could not remove it: an empty list still means "no tags"
        }
        if viaSystem, case .tags(let written) = readRaw(url), written == raws { return true }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: raws, format: .binary, options: 0) else { return viaSystem }
        let stored = data.withUnsafeBytes { setxattr(url.path, attribute, $0.baseAddress, $0.count, 0, 0) } == 0
        return stored || viaSystem
    }
}
