import Foundation
import Synchronization

/// Which measured folders a batch of changes concerns (X28): the folders somebody asked the size of, kept where the watcher's queue can read
/// them.
///
/// An install or a checkout changes thousands of folders at once, and nearly all of them lead to the same one with a size: the project somebody
/// is in. Asking that for each of them on the main thread, once per folder above it, held it 0.3 s for a batch of 4,000 — with a batch every
/// 0.4 s. So a batch is reduced where it arrives: every path is looked at once, however many changes lie below it, and the main thread hears
/// of the few folders whose size is out of date, or of nothing at all.
public final class MeasuredFolders: Sendable {
    private let folders = Mutex<[String: URL]>([:])

    public init() {}

    public var count: Int { folders.withLock { $0.count } }

    public func insert(_ folder: URL) {
        folders.withLock { $0[folder.path] = folder }
    }

    /// Keep these and forget the rest.
    public func replace(with kept: some Sequence<URL>) {
        let new = Dictionary(kept.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        folders.withLock { $0 = new }
    }

    /// The nearest measured folder at or above each place where something changed, each of them once.
    public func nearest(above places: some Sequence<String>) -> [URL] {
        let known = folders.withLock { $0 }
        guard !known.isEmpty else { return [] }
        var looked = Set<Substring>()
        var found: [URL] = []
        for place in places {
            for path in PathUtil.upwards(from: place) {
                guard looked.insert(path).inserted else { break }  // from here on up everything was looked at
                if let folder = known[String(path)] {
                    found.append(folder)
                    break
                }
            }
        }
        return found
    }

    /// Everything below `root` may have changed (the system lost track): all the measured folders in it, and the nearest one above it.
    public func all(in root: String) -> [URL] {
        let roots: Set<String> = [root]
        let inside = folders.withLock { $0 }.filter { PathUtil.lies($0.key, atOrBelow: roots) }.map(\.value)
        return inside + nearest(above: [root])
    }
}

extension PathUtil {
    /// `path` and every folder above it up to `/`, the nearest first. Only the text is read: nothing is asked of the disk.
    public static func upwards(from path: String) -> Upwards { Upwards(path) }

    public struct Upwards: Sequence, IteratorProtocol {
        private var next_: Substring?
        init(_ path: String) { next_ = path.isEmpty ? nil : path[...] }

        public mutating func next() -> Substring? {
            guard let path = next_ else { return nil }
            // (by bytes: a name that begins with a combining accent makes "/" part of a longer character)
            if path == "/" {
                next_ = nil
            } else if let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")) {
                next_ = slash == path.startIndex ? "/" : path[..<slash]
            } else {
                next_ = nil
            }
            return path
        }
    }

    /// The folder `path` lies in (`/` for `/` itself), read from the text alone.
    public static func parent(of path: String) -> String {
        var up = upwards(from: path)
        _ = up.next()
        return up.next().map(String.init) ?? path
    }

    /// Is `path` one of `folders`, or inside one of them? (normalised paths)
    public static func lies(_ path: String, atOrBelow folders: Set<String>) -> Bool {
        upwards(from: path).contains { folders.contains(String($0)) }
    }
}
