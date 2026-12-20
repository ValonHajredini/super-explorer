import Foundation
import Synchronization

/// Everything the two computers keep so that a transfer whose line broke can go on (NB6, rule book §13).
public enum SuperDropResume {
    /// After this long without contact both sides say so and ask the person (§13.8).
    public static let contactLimit: TimeInterval = 24 * 60 * 60
    /// A held transfer whose last contact is older than this is removed at launch whatever the person chose (§13.5).
    public static let keepLimit: TimeInterval = 30 * 24 * 60 * 60
    /// A `ping` goes out this often once the transfer is accepted; a line that has been silent for `deadSeconds` is dead (§13.2).
    public static let pingSeconds: Double = 5
    public static let deadSeconds: Double = 15
    /// The least time between two attempts to reach the other computer for one transfer, and the waits between them (§13.7).
    public static let minimumRetrySeconds: Double = 5
    public static let backoffSeconds: [Double] = [5, 10, 20, 40, 60]
    /// The record of progress is replaced at the latest after this many seconds / bytes of data (§13.5).
    public static let recordSeconds: Double = 5
    public static let recordBytes: Int64 = 32 * 1024 * 1024

    /// The wait before attempt number `attempt` (0 = the first retry), in seconds.
    public static func retryDelay(attempt: Int) -> Double {
        let table = backoffSeconds
        return attempt < table.count ? table[attempt] : table[table.count - 1]
    }

    /// The sender's progress after a `have` (§13.4 rule 5): the sizes of the file entries before `next` that count (the caller leaves out folders, links and skipped files: pass 0 for them), plus `at`.
    public static func bytesAfterHave(sizes: [Int64], next: Int, at: Int64) -> Int64 {
        var total: Int64 = 0
        for index in sizes.indices where index < next { total = total &+ sizes[index] }
        return total &+ at
    }

    /// Whole seconds since `contact` that are past the limit? `limit` is shortened by tests.
    public static func isExpired(contact: Date, now: Date, limit: TimeInterval = contactLimit) -> Bool { now.timeIntervalSince(contact) >= limit }
}

/// What the receiver writes once, when the person says yes (`list.json` in the holder): the offer and the list as they came, so a restart can build the same list again.
public struct SuperDropSavedList: Codable, Equatable, Sendable {
    public var version = 1
    public var id: String
    /// The sender's ID text (`XXXXXXXX-…`).
    public var peer: String
    public var peerName: String
    public var peerOS: String
    public var destination: String
    /// The `offer` message and the `list` parts, as the control JSON the sender sent.
    public var offer: String
    public var parts: [String]
    public var created: Double

    public init(id: String, peer: String, peerName: String, peerOS: String, destination: String, offer: String, parts: [String], created: Double) {
        self.id = id
        self.peer = peer
        self.peerName = peerName
        self.peerOS = peerOS
        self.destination = destination
        self.offer = offer
        self.parts = parts
        self.created = created
    }
}

/// What the receiver replaces now and then while data arrives (`resume.json`): how far the transfer is on disk (§13.5).
public struct SuperDropProgress: Codable, Equatable, Sendable {
    public var version = 1
    public var id: String
    /// The list index of the first file entry that is not whole and checked (or the number of entries).
    public var next: Int
    /// How many of that file's own bytes are on disk.
    public var at: Int64
    /// List indices of the files that will not be taken (§13.6).
    public var skipped: [Int]
    /// `[index, size]`: the files whose size was changed by a `change` (§13.6).
    public var sizes: [[Int64]]
    /// The last contact with the sender, seconds since 1970.
    public var contact: Double
    /// `paused`, `noContact`: what the person has been told. Informational; `paused` after any write.
    public var state: String

    public init(id: String, next: Int, at: Int64, skipped: [Int] = [], sizes: [[Int64]] = [], contact: Double, state: String = "paused") {
        self.id = id
        self.next = next
        self.at = at
        self.skipped = skipped
        self.sizes = sizes
        self.contact = contact
        self.state = state
    }
}

/// What a held transfer is, read back: everything the receiver needs to answer a `resume`.
public struct SuperDropHeld: Sendable, Equatable {
    public var holder: SuperDropHolder
    public var saved: SuperDropSavedList
    public var progress: SuperDropProgress
    public var peer: SuperDropID
    public var offer: SuperDropOffer
    /// The list as agreed, sizes changed by `progress.sizes`.
    public var list: SuperDropList
    public var destination: URL

    public static func == (a: SuperDropHeld, b: SuperDropHeld) -> Bool { a.saved == b.saved && a.progress == b.progress && a.holder == b.holder }
}

/// Where the receiver stands, worked out from the record and the disk: what it reports in `have` (§13.4).
public struct SuperDropReconciled: Equatable, Sendable {
    public var next: Int
    public var at: Int64
    public var filesDone: Int
    /// The stream bytes of the files that are whole, plus `at`.
    public var bytes: Int64
    /// The stream bytes the whole transfer will hold (the list's, minus the files that are skipped).
    public var expected: Int64
}

/// The files of a held transfer: written once (`list.json`) and replaced atomically (`resume.json`), both inside the holder folder, so removing the holder removes them.
public enum SuperDropResumeFiles {
    public static let listName = "list.json"
    public static let progressName = "resume.json"

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    /// Write `data` to `url` so that a reader sees the old file or the new one, never half of it: a temporary file, `fsync`, then a rename.
    @discardableResult
    public static func replaceAtomically(_ data: Data, at url: URL) -> Bool {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        var ok = true
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    ok = false
                    return
                }
                offset += written
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        if ok { ok = rename(temporary.path, url.path) == 0 }
        if !ok { unlink(temporary.path) }
        return ok
    }

    public static func writeList(_ list: SuperDropSavedList, in holder: URL) -> Bool {
        guard let data = try? encoder().encode(list) else { return false }
        return replaceAtomically(data, at: holder.appendingPathComponent(listName))
    }

    public static func writeProgress(_ progress: SuperDropProgress, in holder: URL) -> Bool {
        guard let data = try? encoder().encode(progress) else { return false }
        return replaceAtomically(data, at: holder.appendingPathComponent(progressName))
    }

    /// A damaged, missing or too big file reads as nil (such a holder cannot continue: §13.5).
    private static func read<T: Decodable>(_ type: T.Type, _ name: String, in holder: URL) -> T? {
        let url = holder.appendingPathComponent(name)
        guard let info = FileSystem.linkInfo(url), FileSystem.isRegular(info), info.st_size < 512 * 1024 * 1024,
            let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public static func readProgress(in holder: URL) -> SuperDropProgress? {
        guard let progress: SuperDropProgress = read(SuperDropProgress.self, progressName, in: holder), progress.version == 1 else { return nil }
        return progress
    }

    public static func readList(in holder: URL) -> SuperDropSavedList? {
        guard let saved: SuperDropSavedList = read(SuperDropSavedList.self, listName, in: holder), saved.version == 1 else { return nil }
        return saved
    }

    /// Does this working folder belong to a transfer that may still go on (§13.5)? A valid record, a computer ID, and a contact that is not older than the limit.
    public static func keeps(holder: URL, now: Date = Date()) -> Bool {
        guard let saved = readList(in: holder), let progress = readProgress(in: holder), progress.id == saved.id, SuperDropID.parse(saved.peer) != nil else { return false }
        return now.timeIntervalSince(Date(timeIntervalSince1970: progress.contact)) < SuperDropResume.keepLimit
    }

    /// Build the held transfer back from its folder. `nil` = it cannot continue (a damaged record, a list that does not add up).
    public static func load(holder folder: URL, rules: SuperDropNameRules = .mac) -> SuperDropHeld? {
        guard let saved = readList(in: folder), let progress = readProgress(in: folder), progress.id == saved.id, let peer = SuperDropID.parse(saved.peer),
            let operation = operation(ofHolderNamed: folder.lastPathComponent)
        else { return nil }
        let destination = URL(fileURLWithPath: saved.destination, isDirectory: true)
        guard let (offer, list) = rebuild(saved: saved, sizes: progress.sizes, rules: rules, destinationLength: rules.length(destination.path)) else { return nil }
        let holder = SuperDropHolder(operation: operation, folder: folder, items: folder.appendingPathComponent("items", isDirectory: true))
        return SuperDropHeld(holder: holder, saved: saved, progress: progress, peer: peer, offer: offer, list: list, destination: destination)
    }

    /// The operation id inside a working folder's name (`.se-copy-<uuid>-<8>`).
    public static func operation(ofHolderNamed name: String) -> String? {
        guard StagingLedger.isHolderName(name) else { return nil }
        return String(name.dropFirst(StagingLedger.prefix.count).prefix(36))
    }

    /// The offer and the list from the control JSON that was saved; the sizes the person's `change` altered are put on top. `nil` when anything is not what it was.
    public static func rebuild(saved: SuperDropSavedList, sizes: [[Int64]], rules: SuperDropNameRules, destinationLength: Int) -> (SuperDropOffer, SuperDropList)? {
        guard case .success(.offer(let offer)) = SuperDropMessages.decode(Data(saved.offer.utf8)), offer.id == saved.id else { return nil }
        var list = SuperDropList(offer: offer, rules: rules, destinationLength: destinationLength)
        for text in saved.parts {
            guard case .success(.list(let id, let part, let entries, let last)) = SuperDropMessages.decode(Data(text.utf8)), id == saved.id,
                list.add(part: part, entries: entries, last: last) == nil
            else { return nil }
        }
        guard list.isComplete else { return nil }
        for pair in sizes where pair.count == 2 {
            guard let index = Int(exactly: pair[0]) else { return nil }
            list.changeSize(ofEntry: index, to: pair[1])
        }
        return (offer, list)
    }

    /// Work out what is on disk (§13.4): the files before `progress.next` must be there with the listed size, else the first one that is not is where it goes on; the
    /// file at `next` keeps as many bytes as the record says **and** the disk has (never more than its own bytes). Reads the sizes with `lstat`; never opens anything.
    public static func reconcile(list: SuperDropList, progress: SuperDropProgress, items: URL) -> SuperDropReconciled {
        let skipped = Set(progress.skipped)
        var next = max(0, min(progress.next, list.entries.count))
        var done = 0
        var bytes: Int64 = 0
        var expected: Int64 = 0
        var index = 0
        var firstMissing: Int?
        for entry in list.entries {
            defer { index += 1 }
            guard entry.isFile, !skipped.contains(index) else { continue }
            expected += entry.streamSize
            guard firstMissing == nil else { continue }
            if index < next {
                if size(of: entry, in: items) == entry.size {
                    done += 1
                    bytes += entry.streamSize
                } else {
                    firstMissing = index
                }
            }
        }
        var at: Int64 = 0
        if let firstMissing {
            next = firstMissing
        } else {
            // the first file entry at or after `next`
            while next < list.entries.count, !list.entries[next].isFile || skipped.contains(next) { next += 1 }
            if next < list.entries.count {
                let entry = list.entries[next]
                let onDisk = size(of: entry, in: items) ?? 0
                at = max(0, min(progress.at, entry.size, onDisk))
            }
        }
        if firstMissing != nil {
            // the files after the first missing one are not counted as done: recount
            done = 0
            bytes = 0
            var i = 0
            for entry in list.entries {
                defer { i += 1 }
                guard entry.isFile, !skipped.contains(i), i < next else { continue }
                done += 1
                bytes += entry.streamSize
            }
        }
        return SuperDropReconciled(next: next, at: at, filesDone: done, bytes: bytes + at, expected: expected)
    }

    private static func size(of entry: SuperDropList.Entry, in items: URL) -> Int64? {
        var path = items.path
        for component in entry.diskComponents { path += "/" + component }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int64(info.st_size)
    }
}

/// The receiving computer's memory of the transfers it holds (§13.4): who may continue which one. Thread-safe; the app and the login helper each own one.
public final class SuperDropReceiveBook: Sendable {
    /// NB8 (§15.2): the transfers that take extra lines, and who may join them.
    public let lines = SuperDropLaneRegistry()
    /// What a `resume` is answered with.
    public enum Answer: Sendable {
        /// The transfer is held for this computer: go on.
        case proceed(SuperDropHeld)
        /// No such transfer for this computer (§13.4 rule 1): `error unknown`, nothing is said of why.
        case unknown
        /// This process is not the one that holds it (the helper, with the app's transfer): the sender stays paused and tries again.
        case later
        /// The transfer was finished: answered `saved`.
        case saved
    }

    private struct State {
        var held: [String: SuperDropHeld] = [:]
        var finished: [String] = []
        /// Transfers another process of this user holds (the helper does not take them over).
        var elsewhere: Set<String> = []
        /// The login helper cannot tell which transfers the app holds (§13.4): for it an unknown id may be the app's — `later`, not `unknown`.
        var unknownIsLater = false
        /// Closes the line that now carries each transfer: the newest valid resume wins (§13.7).
        var closers: [String: @Sendable () -> Void] = [:]
    }

    private let state = Mutex(State())
    private let finishedFile: URL?
    public static let finishedLimit = 200

    /// `finishedFile`: where the ids of finished transfers are kept (so `saved` is answered after a restart too); `nil` = in memory only.
    public init(finishedFile: URL? = nil) {
        self.finishedFile = finishedFile
        if let finishedFile, let data = try? Data(contentsOf: finishedFile), let ids = try? JSONDecoder().decode([String].self, from: data) {
            state.withLock { $0.finished = Array(ids.suffix(Self.finishedLimit)) }
        }
    }

    public func add(_ held: SuperDropHeld) { state.withLock { $0.held[held.saved.id] = held } }

    public func held(id: String) -> SuperDropHeld? { state.withLock { $0.held[id] } }

    public var all: [SuperDropHeld] { state.withLock { Array($0.held.values) }.sorted { $0.saved.created < $1.saved.created } }

    /// The new progress of a held transfer (kept in memory next to the file).
    public func update(id: String, _ change: (inout SuperDropProgress) -> Void) {
        state.withLock {
            guard var held = $0.held[id] else { return }
            change(&held.progress)
            $0.held[id] = held
        }
    }

    /// The list of a held transfer changed (a `change`).
    public func setList(id: String, _ list: SuperDropList) {
        state.withLock {
            guard var held = $0.held[id] else { return }
            held.list = list
            $0.held[id] = held
        }
    }

    /// Forget a transfer that is over (finished, cancelled, removed): the holder is the caller's to remove.
    public func remove(id: String) {
        state.withLock {
            $0.held[id] = nil
            $0.closers[id] = nil
        }
    }

    /// A transfer was finished: `saved` is its answer from now on.
    public func markFinished(id: String, peer: SuperDropID) {
        let ids: [String] = state.withLock {
            $0.held[id] = nil
            $0.closers[id] = nil
            $0.finished.removeAll { $0.hasPrefix(id + " ") }
            $0.finished.append(id + " " + peer.string)
            if $0.finished.count > Self.finishedLimit { $0.finished.removeFirst($0.finished.count - Self.finishedLimit) }
            return $0.finished
        }
        if let finishedFile, let data = try? JSONEncoder().encode(ids) {
            try? FileManager.default.createDirectory(at: finishedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: finishedFile, options: .atomic)
        }
    }

    /// For the login helper: an id this process does not hold is answered `later` (the app may hold it), never `unknown` (§13.4).
    public func answerUnknownAsLater(_ on: Bool = true) { state.withLock { $0.unknownIsLater = on } }

    public func noteElsewhere(_ ids: [String]) { state.withLock { $0.elsewhere.formUnion(ids) } }

    /// The answer to `resume {id}` on a line whose certificate showed `peer`. **Only the computer the transfer was agreed with may continue it** (§13.4 rule 1): every
    /// other ID gets the answer a transfer that never existed would get.
    public func answer(id: String, peer: SuperDropID) -> Answer {
        state.withLock {
            if let held = $0.held[id] { return held.peer == peer ? .proceed(held) : .unknown }
            if $0.finished.contains(id + " " + peer.string) { return .saved }
            if $0.elsewhere.contains(id) || $0.unknownIsLater { return .later }
            return .unknown
        }
    }

    /// A new line carries transfer `id` (§13.7): `close` lets go of it when a still newer one takes over.
    /// Returns what lets go of the line that carried it before, if there was one: the caller runs it, outside any lock.
    public func takeOver(id: String, close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        state.withLock {
            let old = $0.closers[id]
            $0.closers[id] = close
            return old
        }
    }

    public func detach(id: String) { state.withLock { $0.closers[id] = nil } }
}

// MARK: the sending side keeps what it needs to continue (NB6, §13.6 and §13.7)

/// What a file was when the list was made, and what it is now (§13.6): size, modification time (ns) and file identity.
public struct SuperDropStamp: Equatable, Sendable {
    public var size: Int64
    public var mtimeNs: Int64
    public var device: Int64
    public var inode: UInt64

    public static func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) &* 1_000_000_000 &+ Int64(time.tv_nsec) }

    /// The stamp of the regular file at `path` (not following a link); `nil` = gone, not a regular file, or unreadable.
    public static func read(_ path: String) -> SuperDropStamp? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return SuperDropStamp(size: Int64(info.st_size), mtimeNs: nanoseconds(info.st_mtimespec), device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }
}

/// The rule of §13.6, pure: has the file changed since the list was made? A stamp that was never taken (`mtimeNs` 0 and `inode` 0) is judged by its size alone.
public enum SuperDropChangeRule {
    public static func changed(listed: SuperDropStamp, now: SuperDropStamp) -> Bool {
        if listed.size != now.size { return true }
        if listed.mtimeNs == 0, listed.inode == 0 { return false }
        return listed.mtimeNs != now.mtimeNs || listed.device != now.device || listed.inode != now.inode
    }
}

/// An outgoing transfer written down, so that it can continue after this app was quit (§13.9): the list as it went out (control JSON), where each item is on disk, and the stamps.
public struct SuperDropOutgoingRecord: Codable, Equatable, Sendable {
    public struct Top: Codable, Equatable, Sendable {
        public var source: String
        public var wireName: String
        public var isFolder: Bool
    }
    public struct Item: Codable, Equatable, Sendable {
        public var top: Int
        public var diskRelative: String?
        public var mtimeNs: Int64
        public var device: Int64
        public var inode: UInt64
    }

    public var version = 1
    public var id: String
    /// The ID (text) of the computer it was agreed with.
    public var peer: String
    public var peerName: String
    public var offer: String
    public var parts: [String]
    public var tops: [Top]
    public var items: [Item]
    /// File sizes that changed since the list went out (list index, size): §13.6.
    public var sizes: [[Int64]] = []
    /// List indices the receiver said it will not take (§13.6).
    public var skipped: [Int] = []
    public var created: Double
    /// Last time the other computer was heard from (seconds since 1970): the 24 hours count from here (§13.8).
    public var contact: Double
    /// How many bytes had been sent when the record was written (the paused row's bar after a restart; not a wire value).
    public var bytes: Int64?
    /// Written when the offer went out, before any answer (§13.3): the receiver has not been seen to accept. Cleared once it did (nil = accepted).
    public var unanswered: Bool?

    public static func make(manifest: SuperDropManifest, offer: SuperDropOffer, peer: SuperDropID, peerName: String, unanswered: Bool = false, now: Date = Date()) -> SuperDropOutgoingRecord {
        SuperDropOutgoingRecord(
            id: offer.id, peer: peer.string, peerName: peerName,
            offer: String(decoding: SuperDropMessages.encode(.offer(offer)), as: UTF8.self),
            parts: manifest.parts(id: offer.id).map { String(decoding: SuperDropMessages.encode($0), as: UTF8.self) },
            tops: manifest.tops.map { Top(source: $0.source, wireName: $0.wireName, isFolder: $0.isFolder) },
            items: manifest.entries.map { Item(top: $0.top, diskRelative: $0.diskRelative, mtimeNs: $0.mtimeNs, device: $0.device, inode: $0.inode) },
            created: now.timeIntervalSince1970, contact: now.timeIntervalSince1970, unanswered: unanswered ? true : nil)
    }

    /// The manifest and the offer again, with the sizes that changed since applied. `nil` = the record does not hold together.
    public func restore() -> (manifest: SuperDropManifest, offer: SuperDropOffer)? {
        guard case .success(.offer(let offer)) = SuperDropMessages.decode(Data(self.offer.utf8)), offer.id == id else { return nil }
        var wire: [SuperDropEntry] = []
        for part in parts {
            guard case .success(.list(let listID, _, let entries, _)) = SuperDropMessages.decode(Data(part.utf8)), listID == id else { return nil }
            wire += entries
        }
        guard wire.count == items.count else { return nil }
        var entries: [SuperDropManifest.Entry] = []
        for (index, entry) in wire.enumerated() {
            let item = items[index]
            guard tops.indices.contains(item.top) else { return nil }
            var made = SuperDropManifest.Entry(path: entry.path, size: entry.size, isFolder: entry.isFolder, top: item.top, link: entry.link, mac: entry.mac, diskRelative: item.diskRelative)
            made.mtimeNs = item.mtimeNs
            made.device = item.device
            made.inode = item.inode
            entries.append(made)
        }
        for pair in sizes where pair.count == 2 {
            guard let index = Int(exactly: pair[0]), entries.indices.contains(index) else { return nil }
            entries[index].size = pair[1]
        }
        let manifest = SuperDropManifest(
            tops: tops.map { SuperDropManifest.Top(source: $0.source, wireName: $0.wireName, isFolder: $0.isFolder) }, entries: entries, links: offer.links,
            fileCount: offer.count, folderCount: offer.folders, size: offer.size)
        return (manifest, offer)
    }
}

/// The folder of outgoing records: `<user data>/superdrop/outgoing/<id>.json`, replaced atomically.
public struct SuperDropOutgoingFiles: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    private func file(_ id: String) -> URL { folder.appendingPathComponent("\(id).json") }

    @discardableResult
    public func write(_ record: SuperDropOutgoingRecord) -> Bool {
        guard record.id.count == 32, record.id.allSatisfy({ $0.isHexDigit }) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(record) else { return false }
        return SuperDropResumeFiles.replaceAtomically(data, at: file(record.id))
    }

    public func remove(id: String) { try? FileManager.default.removeItem(at: file(id)) }

    public func load(id: String) -> SuperDropOutgoingRecord? {
        guard let data = try? Data(contentsOf: file(id)), let record = try? JSONDecoder().decode(SuperDropOutgoingRecord.self, from: data), record.id == id else { return nil }
        return record
    }

    /// Every record that reads; a damaged file is removed.
    public func loadAll() -> [SuperDropOutgoingRecord] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var records: [SuperDropOutgoingRecord] = []
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            if let record = load(id: id) { records.append(record) } else { try? FileManager.default.removeItem(at: file(id)) }
        }
        return records.sorted { $0.created < $1.created }
    }
}

// MARK: launch (§13.5)

extension SuperDropReceiveBook {
    /// At launch, once, off the main thread: sweep the ledger as always, except that a working folder with a valid record of a paused transfer stays and is taken into the book.
    /// Everything else a run left behind is removed. Answers what was removed and what was recovered. While this runs, an id the book does not know is answered `later`, never `unknown`.
    @discardableResult
    public func recover(ledger: StagingLedger, rules: SuperDropNameRules = .mac, now: Date = Date(), keepUnknownAsLater: Bool = false) -> (removed: [URL], recovered: [SuperDropHeld]) {
        answerUnknownAsLater(true)
        var recovered: [SuperDropHeld] = []
        let result = ledger.sweep { holder in
            guard SuperDropResumeFiles.keeps(holder: holder, now: now), let held = SuperDropResumeFiles.load(holder: holder, rules: rules) else { return false }
            recovered.append(held)
            return true
        }
        for held in recovered {
            add(held)
            ledger.adopt(holder: held.holder.folder)
        }
        answerUnknownAsLater(keepUnknownAsLater)
        return (result.removed, recovered)
    }
}
