import Foundation

/// What the sender has made of the person's selection before it asks (NB4, rule book §9.3 and §9.9): the offer (a summary), and the list of
/// everything that goes — folders before what they hold — with where each file is on disk. Pure value; built off the main thread by
/// `SuperDropWalker`.
public struct SuperDropManifest: Sendable {
    public struct Entry: Sendable, Equatable {
        /// The path on the wire (the first component is the top-level item's wire name).
        public var path: String
        public var size: Int64
        public var isFolder: Bool
        /// Which selected item it is below.
        public var top: Int
    }

    /// One selected item: where it is on disk and the name it goes under.
    public struct Top: Sendable, Equatable {
        public var source: String
        public var wireName: String
        public var isFolder: Bool
    }

    public var tops: [Top]
    public var entries: [Entry]
    public var links: Int
    public var fileCount: Int
    public var folderCount: Int
    public var size: Int64

    public func offer(id: String = SuperDropOffer.makeID(), kind: String = "") -> SuperDropOffer {
        let items = tops.prefix(SuperDropOffer.maxItems).map { SuperDropOfferItem(name: $0.wireName, isFolder: $0.isFolder) }
        let single = tops.count == 1 && !tops[0].isFolder
        return SuperDropOffer(
            id: id, count: fileCount, folders: folderCount, size: size, top: tops.count, items: Array(items), links: links,
            largest: entries.lazy.filter { !$0.isFolder }.map(\.size).max() ?? 0, kind: single ? kind : "")
    }

    /// The disk path of file entry `index`.
    public func sourcePath(ofEntry index: Int) -> String {
        let entry = entries[index]
        let top = tops[entry.top]
        // the entry's path starts with the wire name of its top-level item; the rest is the same on disk
        return entry.path.count == top.wireName.count ? top.source : top.source + "/" + entry.path.dropFirst(top.wireName.count + 1)
    }

    /// The parts of the list: each at most `listPartBytes` of JSON and `listPartEntries` entries, in order, the last marked.
    public func parts() -> [SuperDropMessage] { SuperDropManifest.parts(of: entries.map { SuperDropEntry(path: $0.path, size: $0.size, isFolder: $0.isFolder) }) }

    static func parts(of all: [SuperDropEntry], id: String = "") -> [SuperDropMessage] {
        var parts: [[SuperDropEntry]] = []
        var current: [SuperDropEntry] = []
        var bytes = 0
        for entry in all {
            // a row is `{"p":"…","s":123},` — the quoted path (escapes can double it) and up to ~30 bytes of framing
            let cost = entry.path.utf8.count * 2 + 40
            if !current.isEmpty, bytes + cost > SuperDropMessages.listPartBytes || current.count >= SuperDropMessages.listPartEntries {
                parts.append(current)
                current = []
                bytes = 0
            }
            current.append(entry)
            bytes += cost
        }
        if !current.isEmpty { parts.append(current) }
        return parts.enumerated().map { index, entries in
            .list(id: id, part: index, entries: entries, last: index == parts.count - 1)
        }
    }

    /// The parts of the list with the transfer's id filled in.
    public func parts(id: String) -> [SuperDropMessage] {
        SuperDropManifest.parts(of: entries.map { SuperDropEntry(path: $0.path, size: $0.size, isFolder: $0.isFolder) }, id: id)
    }
}

/// Why the selection cannot be offered (the person is told in words; nothing is sent).
public enum SuperDropWalkFailure: Error, Equatable, Sendable {
    case cancelled
    /// Nothing to send (all links, or empty selection).
    case nothingToSend
    case unreadable(path: String)
    case tooMany
    case tooBig
    /// A name cannot go over the wire: a nested name over 240 bytes, a path too deep or long, or two names that would become one on the other side.
    case name(path: String, SuperDropPaths.Refusal)
}

/// Walks the person's selection (files and folders) into a manifest. **Blocking** — call it off the main thread; checks `isCancelled` often.
/// Never follows a link (symbolic links, Finder aliases and special files are left out and counted, rule book §9.9); a package is a folder.
public enum SuperDropWalker {
    public static func walk(
        _ urls: [URL], isCancelled: @Sendable () -> Bool = { false }, progress: @Sendable (Int) -> Void = { _ in }
    ) throws -> SuperDropManifest {
        var manifest = SuperDropManifest(tops: [], entries: [], links: 0, fileCount: 0, folderCount: 0, size: 0)
        var wireKeys = Set<String>()
        var scanned = 0
        for url in urls {
            if isCancelled() { throw SuperDropWalkFailure.cancelled }
            let path = url.standardizedFileURL.path
            var info = stat()
            guard lstat(path, &info) == 0 else { throw SuperDropWalkFailure.unreadable(path: path) }
            let type = info.st_mode & S_IFMT
            let isFolder = type == S_IFDIR
            if type != S_IFREG && !isFolder { manifest.links += 1; continue }  // a symbolic link, a socket, a device…
            if !isFolder, FileLinks.hasAliasFlag(atPath: path) { manifest.links += 1; continue }  // a Finder alias
            // the wire name of the top-level item: a name the receiver would clean the same way, numbered when two items share one
            // (a control character cannot travel: the list refuses it, so the name is sent without)
            var raw = String(String.UnicodeScalarView(url.lastPathComponent.unicodeScalars.filter { $0.properties.generalCategory != .control }))
            if raw.isEmpty { raw = "File" }
            var number = 1
            var name = ""
            while true {
                let candidate = isFolder ? SuperDropReceiving.numberedFolder(raw, number) : SuperDropReceiving.numbered(raw, number)
                if wireKeys.insert(SuperDropPaths.collisionKey(candidate)).inserted {
                    name = candidate
                    break
                }
                number += 1
            }
            let top = manifest.tops.count
            manifest.tops.append(.init(source: path, wireName: name, isFolder: isFolder))
            if isFolder {
                manifest.entries.append(.init(path: name, size: 0, isFolder: true, top: top))
                manifest.folderCount += 1
                try walkFolder(path: path, wirePath: name, top: top, depth: 1, into: &manifest, scanned: &scanned, isCancelled: isCancelled, progress: progress)
            } else {
                if info.st_size > SuperDropOffer.maxSize { throw SuperDropWalkFailure.tooBig }
                manifest.entries.append(.init(path: name, size: Int64(info.st_size), isFolder: false, top: top))
                manifest.fileCount += 1
                manifest.size += Int64(info.st_size)
            }
            if manifest.entries.count > SuperDropPaths.maxEntries { throw SuperDropWalkFailure.tooMany }
        }
        if manifest.tops.isEmpty { throw SuperDropWalkFailure.nothingToSend }
        if manifest.size > SuperDropOffer.maxSize { throw SuperDropWalkFailure.tooBig }
        // the very checks the other side will make: a list it would refuse is not offered
        var check = SuperDropList(offer: manifest.offer())
        let all = manifest.entries.map { SuperDropEntry(path: $0.path, size: $0.size, isFolder: $0.isFolder) }
        var index = 0
        while index < all.count {
            if isCancelled() { throw SuperDropWalkFailure.cancelled }
            let end = min(all.count, index + SuperDropMessages.listPartEntries)
            if let refusal = check.add(part: index / SuperDropMessages.listPartEntries, entries: Array(all[index..<end]), last: end == all.count) {
                // the entry the check stopped at is the one after the last it accepted
                throw SuperDropWalkFailure.name(path: all[min(check.entries.count, all.count - 1)].path, refusal)
            }
            index = end
        }
        return manifest
    }

    private static func walkFolder(
        path: String, wirePath: String, top: Int, depth: Int, into manifest: inout SuperDropManifest, scanned: inout Int,
        isCancelled: @Sendable () -> Bool, progress: @Sendable (Int) -> Void
    ) throws {
        if isCancelled() { throw SuperDropWalkFailure.cancelled }
        // a tree deeper than the wire allows is refused here, before the recursion can run a thread out of stack
        if depth > SuperDropPaths.maxDepth { throw SuperDropWalkFailure.name(path: path, .tooDeep) }
        let children = try read(path)
        for child in children {
            let childWire = wirePath + "/" + child.name
            switch child.kind {
            case .link:
                manifest.links += 1
            case .folder:
                manifest.entries.append(.init(path: childWire, size: 0, isFolder: true, top: top))
                manifest.folderCount += 1
                try walkFolder(
                    path: path + "/" + child.name, wirePath: childWire, top: top, depth: depth + 1, into: &manifest, scanned: &scanned,
                    isCancelled: isCancelled, progress: progress)
            case .file(let size):
                if size > SuperDropOffer.maxSize { throw SuperDropWalkFailure.tooBig }
                manifest.entries.append(.init(path: childWire, size: size, isFolder: false, top: top))
                manifest.fileCount += 1
                manifest.size += size
            }
            scanned += 1
            if scanned % 512 == 0 {
                if isCancelled() { throw SuperDropWalkFailure.cancelled }
                progress(scanned)
            }
            if manifest.entries.count > SuperDropPaths.maxEntries { throw SuperDropWalkFailure.tooMany }
        }
    }

    private struct Child {
        enum Kind { case link, folder, file(Int64) }
        var name: String
        var kind: Kind
    }

    /// One folder's children, sorted by name bytes (the same list every time; Finder's order would cost a localized compare per pair). Fast on APFS / HFS+ (one
    /// `getattrlistbulk` per folder, which also says which files are aliases), else `readdir` + `lstat`.
    private static func read(_ path: String) throws -> [Child] {
        var children: [Child] = []
        if let raws = BulkListing.read(path) {
            children.reserveCapacity(raws.count)
            for raw in raws {
                switch raw.objectType {
                case BulkListing.directory: children.append(Child(name: raw.name, kind: .folder))
                case BulkListing.regular:
                    if raw.finderFlags & BulkListing.aliasFinderFlag != 0 {
                        children.append(Child(name: raw.name, kind: .link))
                    } else {
                        children.append(Child(name: raw.name, kind: .file(raw.size ?? 0)))
                    }
                default: children.append(Child(name: raw.name, kind: .link))
                }
            }
        } else {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { throw SuperDropWalkFailure.unreadable(path: path) }
            for name in names {
                var info = stat()
                guard lstat(path + "/" + name, &info) == 0 else { throw SuperDropWalkFailure.unreadable(path: path + "/" + name) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: children.append(Child(name: name, kind: .folder))
                case S_IFREG:
                    children.append(Child(name: name, kind: FileLinks.hasAliasFlag(atPath: path + "/" + name) ? .link : .file(Int64(info.st_size))))
                default: children.append(Child(name: name, kind: .link))
                }
            }
        }
        children.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
        return children
    }
}
