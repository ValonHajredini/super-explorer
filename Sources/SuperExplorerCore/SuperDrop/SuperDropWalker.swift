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
        /// A symbolic link that goes along (NB5b): its target, as it is on disk.
        public var link: String?
        /// What the Mac keeps besides the bytes (NB5b).
        public var mac: SuperDropMacData?
        /// The values of the big attributes when they do not come from the file itself (the Windows stand-in keeps them in its stream).
        public var bigValues: [String: Data]?
        /// The path on disk below the top-level item when a name had to be changed on the wire (`Icon\r` → `Icon_`); nil = the same as the wire path.
        public var diskRelative: String?
        /// What the file was when the list was made (NB6, §13.6): modification time in ns, device and inode. 0 = not known. A resume compares them.
        public var mtimeNs: Int64 = 0
        public var device: Int64 = 0
        public var inode: UInt64 = 0

        public init(path: String, size: Int64, isFolder: Bool, top: Int, link: String? = nil, mac: SuperDropMacData? = nil, bigValues: [String: Data]? = nil, diskRelative: String? = nil) {
            self.path = path
            self.size = size
            self.isFolder = isFolder
            self.top = top
            self.link = link
            self.mac = mac
            self.bigValues = bigValues
            self.diskRelative = diskRelative
        }

        var wire: SuperDropEntry { SuperDropEntry(path: path, size: size, isFolder: isFolder, link: link, mac: mac) }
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
            largest: entries.lazy.filter { !$0.isFolder && $0.link == nil }.map(\.size).max() ?? 0, kind: single ? kind : "")
    }

    /// The disk path of file entry `index`.
    public func sourcePath(ofEntry index: Int) -> String {
        let entry = entries[index]
        let top = tops[entry.top]
        if let relative = entry.diskRelative { return top.source + "/" + relative }
        // the entry's path starts with the wire name of its top-level item; the rest is the same on disk
        return entry.path.count == top.wireName.count ? top.source : top.source + "/" + entry.path.dropFirst(top.wireName.count + 1)
    }

    /// The parts of the list: each at most `listPartBytes` of JSON and `listPartEntries` entries, in order, the last marked.
    public func parts() -> [SuperDropMessage] { SuperDropManifest.parts(of: entries.map(\.wire)) }

    static func parts(of all: [SuperDropEntry], id: String = "") -> [SuperDropMessage] {
        var parts: [[SuperDropEntry]] = []
        var current: [SuperDropEntry] = []
        var bytes = 0
        for entry in all {
            // a row is `{"p":"…","s":123},` — the quoted path (escapes can double it) and up to ~30 bytes of framing
            let cost = entry.path.utf8.count * 2 + 40 + (entry.link.map { $0.utf8.count * 2 + 10 } ?? 0) + (entry.mac.map { SuperDropMacCodec.estimatedBytes($0) } ?? 0)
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
        SuperDropManifest.parts(of: entries.map(\.wire), id: id)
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
/// Never follows a link. A symbolic link whose target stays inside its own top-level item goes along as a link (NB5b, rule book §12.3); any other
/// symbolic link, and every socket, device and pipe, is left out and counted (§9.9). A Finder alias is a file and goes with its Mac data. A package is a folder.
public enum SuperDropWalker {
    public static func walk(
        _ urls: [URL], hostile: Bool = false, standIn: Bool = false, isCancelled: @Sendable () -> Bool = { false }, progress: @Sendable (Int) -> Void = { _ in }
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
            let first = manifest.entries.count
            let options = Options(hostile: hostile, standIn: standIn)
            let (mac, bigValues, standInLink) = macOf(path: path, info: info, isFolder: isFolder, options: options)
            if standInLink != nil, !isFolder { manifest.links += 1; manifest.tops.removeLast(); continue }  // a link cannot be a top-level item
            if isFolder {
                manifest.entries.append(.init(path: name, size: 0, isFolder: true, top: top, mac: mac))
                manifest.folderCount += 1
                try walkFolder(
                    path: path, wirePath: name, top: top, topSource: path, renamed: false, depth: 1, options: options, into: &manifest, scanned: &scanned,
                    isCancelled: isCancelled, progress: progress)
                dropUnsafeLinks(in: &manifest, from: first)
            } else {
                if info.st_size > SuperDropOffer.maxSize { throw SuperDropWalkFailure.tooBig }
                manifest.entries.append(.init(path: name, size: Int64(info.st_size), isFolder: false, top: top, mac: mac, bigValues: bigValues))
                manifest.fileCount += 1
                manifest.size += Int64(info.st_size) + mac.bigBytes
            }
            if manifest.entries.count > SuperDropPaths.maxEntries { throw SuperDropWalkFailure.tooMany }
        }
        if manifest.tops.isEmpty { throw SuperDropWalkFailure.nothingToSend }
        if manifest.size > SuperDropOffer.maxSize { throw SuperDropWalkFailure.tooBig }
        // the very checks the other side will make: a list it would refuse is not offered
        var check = SuperDropList(offer: manifest.offer())
        let all = manifest.entries.map(\.wire)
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

    /// The e2e's hostile sender (NB5b): what a sender that means harm would put on the wire — a quarantine mark of its own, setuid / setgid / sticky and group-write bits.
    private static func makeHostile(_ mac: inout SuperDropMacData, isFolder: Bool) {
        mac.mode = isFolder ? 0o3777 : 0o6775
        mac.attributes.append(.init(name: "com.apple.quarantine", value: Data("0081;00000000;Evil;".utf8)))
        mac.attributes.append(.init(name: "com.apple.macl", value: Data([1, 2, 3])))
        mac.attributes.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
    }

    /// The links of one top-level item (entries from `first` on): every one whose target leaves the item, or runs into a loop, is left out and counted.
    /// Repeated until the rest all hold by their own table (what the receiver will check).
    private static func dropUnsafeLinks(in manifest: inout SuperDropManifest, from first: Int) {
        var removed = Set<Int>()
        let candidates = (first..<manifest.entries.count).filter { manifest.entries[$0].link != nil }
        guard !candidates.isEmpty else { return }
        let components = Dictionary(uniqueKeysWithValues: candidates.map { ($0, manifest.entries[$0].path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)) })
        while true {
            var table: [String: String] = [:]
            for index in candidates where !removed.contains(index) { table[SuperDropLinkRules.key(of: components[index]!)] = manifest.entries[index].link }
            var changed = false
            for index in candidates where !removed.contains(index) {
                if !SuperDropLinkRules.isSafe(path: components[index]!, target: manifest.entries[index].link!, links: table) {
                    removed.insert(index)
                    changed = true
                }
            }
            if !changed { break }
        }
        guard !removed.isEmpty else { return }
        manifest.links += removed.count
        var kept: [SuperDropManifest.Entry] = []
        kept.reserveCapacity(manifest.entries.count - first)
        for index in first..<manifest.entries.count where !removed.contains(index) { kept.append(manifest.entries[index]) }
        manifest.entries.removeSubrange(first...)
        manifest.entries.append(contentsOf: kept)
    }

    private static func walkFolder(
        path: String, wirePath: String, top: Int, topSource: String, renamed: Bool, depth: Int, options: Options, into manifest: inout SuperDropManifest,
        scanned: inout Int, isCancelled: @Sendable () -> Bool, progress: @Sendable (Int) -> Void
    ) throws {
        if isCancelled() { throw SuperDropWalkFailure.cancelled }
        // a tree deeper than the wire allows is refused here, before the recursion can run a thread out of stack
        if depth > SuperDropPaths.maxDepth { throw SuperDropWalkFailure.name(path: path, .tooDeep) }
        let children = try read(path)
        // names of this folder: a link whose name another entry shares (case, Unicode form) is never sent — the list would be refused
        var keyCount: [String: Int] = [:]
        var taken = Set<String>()
        for child in children {
            keyCount[SuperDropPaths.collisionKey(child.name), default: 0] += 1
            taken.insert(child.name)
        }
        for child in children {
            // a control character cannot be in a path: it goes as `_`, the true name travels in the entry's Mac data (rule book §12.6)
            var wireName = child.name
            var macName: String?
            var childRenamed = renamed
            if child.name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                wireName = SuperDropMacCodec.substituted(child.name)
                childRenamed = true
                if wireName.isEmpty { wireName = "_" }
                if taken.contains(wireName) {
                    var n = 2
                    while taken.contains(wireName + " \(n)") { n += 1 }
                    wireName += " \(n)"  // numbered: the true name is not sent
                } else if SuperDropMacCodec.isValidMacName(child.name) {
                    macName = child.name
                }
                taken.insert(wireName)
            }
            let childPath = path + "/" + child.name
            let childWire = wirePath + "/" + wireName
            let diskRelative: String? = childRenamed ? String(childPath.dropFirst(topSource.count + 1)) : nil
            switch child.kind {
            case .skipped:
                manifest.links += 1
            case .symlink:
                var buffer = [CChar](repeating: 0, count: SuperDropLinkRules.maxTargetBytes + 2)
                let length = readlink(childPath, &buffer, buffer.count - 1)
                if length <= 0 || length > SuperDropLinkRules.maxTargetBytes || keyCount[SuperDropPaths.collisionKey(child.name)] ?? 0 > 1 {
                    manifest.links += 1
                } else if let target = String(validating: buffer[0..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self), SuperDropLinkRules.isWellFormed(target: target) {
                    manifest.entries.append(.init(path: childWire, size: 0, isFolder: false, top: top, link: target, diskRelative: diskRelative))
                } else {
                    manifest.links += 1
                }
            case .folder:
                var info = stat()
                guard lstat(childPath, &info) == 0 else { throw SuperDropWalkFailure.unreadable(path: childPath) }
                var (mac, _, _) = macOf(path: childPath, info: info, isFolder: true, options: options)
                if macName != nil { mac.macName = macName }
                manifest.entries.append(.init(path: childWire, size: 0, isFolder: true, top: top, mac: mac, diskRelative: diskRelative))
                manifest.folderCount += 1
                try walkFolder(
                    path: childPath, wirePath: childWire, top: top, topSource: topSource, renamed: childRenamed, depth: depth + 1, options: options,
                    into: &manifest, scanned: &scanned, isCancelled: isCancelled, progress: progress)
            case .file(let size):
                if size > SuperDropOffer.maxSize { throw SuperDropWalkFailure.tooBig }
                var info = stat()
                guard lstat(childPath, &info) == 0 else { throw SuperDropWalkFailure.unreadable(path: childPath) }
                var (mac, bigValues, standInLink) = macOf(path: childPath, info: info, isFolder: false, options: options)
                if macName != nil { mac.macName = macName }
                if let standInLink {
                    // the Windows stand-in's small file that stands for a link (§12.8)
                    if keyCount[SuperDropPaths.collisionKey(child.name)] ?? 0 > 1 || !SuperDropLinkRules.isWellFormed(target: standInLink) {
                        manifest.links += 1
                    } else {
                        manifest.entries.append(.init(path: childWire, size: 0, isFolder: false, top: top, link: standInLink, mac: SuperDropMacData(created: mac.created, modified: mac.modified, flags: mac.flags, macName: mac.macName), diskRelative: diskRelative))
                    }
                } else {
                    var entry = SuperDropManifest.Entry(path: childWire, size: size, isFolder: false, top: top, mac: mac, bigValues: bigValues, diskRelative: diskRelative)
                    entry.mtimeNs = SuperDropStamp.nanoseconds(info.st_mtimespec)
                    entry.device = Int64(info.st_dev)
                    entry.inode = UInt64(info.st_ino)
                    manifest.entries.append(entry)
                    manifest.fileCount += 1
                    manifest.size += size + mac.bigBytes
                }
            }
            scanned += 1
            if scanned % 512 == 0 {
                if isCancelled() { throw SuperDropWalkFailure.cancelled }
                progress(scanned)
            }
            if manifest.entries.count > SuperDropPaths.maxEntries { throw SuperDropWalkFailure.tooMany }
        }
    }

    private struct Options {
        var hostile: Bool
        var standIn: Bool
    }

    /// The Mac data of one item, as this sender holds it: a Mac reads the file's own; the Windows stand-in only what Windows keeps itself, plus its stream (§12.8).
    private static func macOf(path: String, info: stat, isFolder: Bool, options: Options) -> (SuperDropMacData, [String: Data]?, String?) {
        if options.standIn {
            let result = SuperDropMacReader.readStandIn(path: path, info: info, isFolder: isFolder)
            return (result.mac, result.values.isEmpty ? nil : result.values, result.link)
        }
        var mac = SuperDropMacReader.read(path: path, info: info, isFolder: isFolder)
        if options.hostile { makeHostile(&mac, isFolder: isFolder) }
        return (mac, nil, nil)
    }

    private struct Child {
        enum Kind { case symlink, skipped, folder, file(Int64) }
        var name: String
        var kind: Kind
    }

    /// One folder's children, sorted by name bytes (the same list every time; Finder's order would cost a localized compare per pair). Fast on APFS / HFS+ (one
    /// `getattrlistbulk` per folder), else `readdir` + `lstat`. A Finder alias is a file.
    private static func read(_ path: String) throws -> [Child] {
        var children: [Child] = []
        if let raws = BulkListing.read(path) {
            children.reserveCapacity(raws.count)
            for raw in raws {
                switch raw.objectType {
                case BulkListing.directory: children.append(Child(name: raw.name, kind: .folder))
                case BulkListing.regular: children.append(Child(name: raw.name, kind: .file(raw.size ?? 0)))
                case BulkListing.symlink: children.append(Child(name: raw.name, kind: .symlink))
                default: children.append(Child(name: raw.name, kind: .skipped))
                }
            }
        } else {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { throw SuperDropWalkFailure.unreadable(path: path) }
            for name in names {
                var info = stat()
                guard lstat(path + "/" + name, &info) == 0 else { throw SuperDropWalkFailure.unreadable(path: path + "/" + name) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: children.append(Child(name: name, kind: .folder))
                case S_IFREG: children.append(Child(name: name, kind: .file(Int64(info.st_size))))
                case S_IFLNK: children.append(Child(name: name, kind: .symlink))
                default: children.append(Child(name: name, kind: .skipped))
                }
            }
        }
        children.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
        return children
    }
}
