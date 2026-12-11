import Foundation

/// Reads and writes a file's Finder tags — the blocking file-system part (callers run it off the main thread).
/// Never throws at the caller: a file whose tags cannot be read for sure is reported (`.unreadable`) and never rewritten.
public enum TagStorage {
    /// The extended attribute Finder, Spotlight and `URLResourceValues.tagNames` share.
    public static let attribute = "com.apple.metadata:_kMDItemUserTags"

    public enum Raw: Sendable, Equatable {
        /// The file's tag strings (`[]` = untagged).
        case tags([String])
        /// The attribute is there but is not a list of strings, or reading it failed: leave the file alone.
        case unreadable
    }

    public static func readRaw(_ url: URL) -> Raw {
        let path = url.path
        var size = getxattr(path, attribute, nil, 0, 0, 0)
        if size < 0 { return errno == ENOATTR ? .tags([]) : .unreadable }
        if size == 0 { return .tags([]) }
        var buffer = [UInt8](repeating: 0, count: size)
        size = getxattr(path, attribute, &buffer, buffer.count, 0, 0)
        if size < 0 { return errno == ENOATTR ? .tags([]) : .unreadable }
        guard let list = try? PropertyListSerialization.propertyList(from: Data(buffer.prefix(size)), options: [], format: nil) as? [String]
        else { return .unreadable }
        return .tags(list)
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
    public static func change(_ url: URL, _ edit: ([String]) -> [String]) -> Change {
        guard case .tags(let before) = readRaw(url) else { return .failed }
        let after = edit(before)
        if after == before { return .done(before) }
        return write(after, to: url) ? .done(after) : .failed
    }

    /// Make `raws` the file's tags. The system's setter does it first (it also keeps the file's legacy colour label in step, which
    /// Finder and older software read); it writes the standard names with their colour index and every other name with `\n0`, so what
    /// it wrote is compared with `raws` and, when a custom tag lost its colour, the exact strings are written back.
    @discardableResult
    public static func write(_ raws: [String], to url: URL) -> Bool {
        var target = url
        var values = URLResourceValues()
        values.tagNames = raws.map(TagCodec.name(ofRaw:))
        let viaSystem = (try? target.setResourceValues(values)) != nil
        if viaSystem, case .tags(let written) = readRaw(url), written == raws { return true }
        if raws.isEmpty { return viaSystem }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: raws, format: .binary, options: 0) else { return viaSystem }
        let stored = data.withUnsafeBytes { setxattr(url.path, attribute, $0.baseAddress, $0.count, 0, 0) } == 0
        return stored || viaSystem
    }
}
