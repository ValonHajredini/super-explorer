import Foundation

// Save As… (SV1): a copy of one item under the name and place the user chose in the system's save panel, with the tags they
// chose. Unlike every other operation of `FileOperations` it may REPLACE something — only when the caller says the user confirmed
// it (`replacing`), and even then the old item is not destroyed: it goes to the Trash, and ⌘Z brings it back.

/// What a Save As did.
public struct SaveAsResult: Sendable, Equatable {
    /// The copy: `from` the original, `to` where it was saved. `nil` when nothing was saved.
    public var copy: JournalItem?
    /// What was there under the chosen name and is now in the Trash: `from` its place, `to` where the Trash put it.
    public var replaced: JournalItem?
    public var failures: [FileOpFailure] = []
    /// The copy was saved, but the tags the user chose could not be written on it.
    public var tagsFailed = false
    /// The user cancelled the transfer before the copy landed: nothing changed.
    public var cancelled = false

    public init() {}

    /// The items of the `.saveAs` journal entry (empty when nothing was saved): what was replaced, then the copy.
    public var journalItems: [JournalItem] {
        guard let copy else { return [] }
        return [replaced, copy].compactMap { $0 }
    }
}

/// Why an item must not be saved at a place. Each would destroy or swallow the original.
public enum SaveAsRefusal: Sendable, Equatable {
    /// The chosen place IS the original (also under another spelling of its name).
    case itself
    /// A folder would be copied into itself.
    case folderIntoItself
    /// Replacing the folder at the chosen place would send the original to the Trash with it.
    case holdsOriginal

    public func sentence(for name: String) -> String {
        switch self {
        case .itself: return String(localized: "“\(name)” can’t be saved onto itself. Choose another name or folder.")
        case .folderIntoItself: return String(localized: "The folder “\(name)” can’t be saved inside itself.")
        case .holdsOriginal: return String(localized: "That folder contains “\(name)”, so it can’t be replaced by it.")
        }
    }
}

public enum SaveAsRules {
    /// Why `source` may not be saved as `destination`, or `nil` when it may. Looks at the disk (identity, not spelling).
    public static func refusal(source: URL, destination: URL) -> SaveAsRefusal? {
        let source = source.fileNormalized
        let destination = destination.fileNormalized
        if source.path == destination.path { return .itself }
        guard let original = FileSystem.linkInfo(source) else { return nil }
        let occupant = FileSystem.linkInfo(destination)
        if let occupant {
            if FileSystem.sameNode(occupant, original) { return .itself }
        }
        // the copy of a symbolic link is a link with the same text: what it goes through on the way to its target must stay
        if FileSystem.isSymlink(original), let occupant, let refusal = linkRefusal(source, replacing: occupant) { return refusal }
        if FileSystem.isDirectory(original), FileSystem.isSameOrInside(destination.parentFolder, of: original) { return .folderIntoItself }
        if let occupant, FileSystem.isDirectory(occupant), FileSystem.isSameOrInside(source.parentFolder, of: occupant) { return .holdsOriginal }
        return nil
    }

    /// Saving the link `link` over `occupant`: `.itself` when the link goes through (or ends at) it — the copy would take that
    /// place and point back at itself, and the original would loop — `.holdsOriginal` when a step of the way is inside it.
    private static func linkRefusal(_ link: URL, replacing occupant: stat) -> SaveAsRefusal? {
        var current = link
        for _ in 0..<32 {  // the system's own limit of links in a row
            guard let text = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else { return nil }
            current = URL(fileURLWithPath: text.hasPrefix("/") ? text : current.deletingLastPathComponent().path + "/" + text)
            guard let step = FileSystem.linkInfo(current) else { return nil }
            if FileSystem.sameNode(step, occupant) { return .itself }
            if FileSystem.isDirectory(occupant), FileSystem.isSameOrInside(current.deletingLastPathComponent(), of: occupant) {
                return .holdsOriginal
            }
        }
        return nil
    }

    /// Is something at `destination` (which the save panel would have asked about)?
    public static func isTaken(_ destination: URL) -> Bool { FileSystem.exists(destination) }

    /// `destination` in the spelling of `folders`, when its folder is one of them. The save panel answers with its own spelling
    /// (`/tmp/x` for `/private/tmp/x`), which no listing, selection or history entry of the app would recognise.
    public static func respelled(_ destination: URL, like folders: [URL]) -> URL {
        let parent = destination.deletingLastPathComponent()
        guard let info = FileSystem.info(parent) else { return destination.fileNormalized }
        for folder in folders {
            if let other = FileSystem.info(folder), FileSystem.sameNode(info, other) {
                return folder.appendingPathComponent(destination.lastPathComponent).fileNormalized
            }
        }
        return destination.fileNormalized
    }

    /// The tag strings the copy should hold when the user chose `chosen` and it holds `current` (the original's, copied along);
    /// `nil` = leave them as they are. A name the original already had keeps its exact string, so its colour survives.
    public static func tags(current: [String], chosen: [FinderTag]) -> [String]? {
        let have = Set(current.map { TagNames.fold(TagCodec.name(ofRaw: $0)) })
        let want = Set(chosen.map { TagNames.fold($0.name) })
        if have == want { return nil }
        var seen = Set<String>()
        return chosen.compactMap { tag in
            guard seen.insert(TagNames.fold(tag.name)).inserted else { return nil }
            return current.first { TagNames.same(TagCodec.name(ofRaw: $0), tag.name) } ?? TagCodec.raw(tag)
        }
    }
}

extension FileOperations {
    /// Copy `source` to exactly `destination` (name included), then give the copy the tags `tags` (`nil` = the original's, as the
    /// copy has them). The original is never touched.
    ///
    /// The copy is made under the hidden working folder first, so a failure or a cancel leaves whatever is at `destination` alone.
    /// Only then, and only when `replacing` (the user confirmed it in the save panel), what is there goes to the Trash and the copy
    /// takes its name; without `replacing` a taken name fails and nothing is changed.
    public func saveAs(_ source: URL, to destination: URL, replacing: Bool, tags: [FinderTag]?, transfer: TransferTracker? = nil) -> SaveAsResult {
        var result = SaveAsResult()
        let source = source.fileNormalized
        let destination = destination.fileNormalized
        let folder = destination.parentFolder
        let name = destination.lastPathComponent
        func fail(_ url: URL, _ reason: FileOpFailure.Reason) -> SaveAsResult {
            result.failures.append(FileOpFailure(url: url, reason: reason))
            return result
        }

        guard FileSystem.exists(source) else { return fail(source, .notFound) }
        guard let folderInfo = FileSystem.info(folder), FileSystem.isDirectory(folderInfo) else {
            return fail(destination, FileSystem.exists(folder) ? .notAFolder : .notFound)
        }
        // the save panel writes a "/" the user typed as ":" (as Finder does), so a colon is a right name here
        if let problem = FileNaming.problem(with: name), problem != .containsColon {
            return fail(destination, .other(problem.message(for: name)))
        }
        if let refusal = SaveAsRules.refusal(source: source, destination: destination) {
            return fail(source, .other(refusal.sentence(for: source.lastPathComponent)))
        }
        if let occupant = FileSystem.linkInfo(destination) {
            guard replacing else { return fail(destination, .nameTaken) }
            if let why = trashRefusal(destination, info: occupant) { return fail(destination, .refused(why)) }
        }
        if transfer?.isCancelled == true {
            result.cancelled = true
            return result
        }

        let operation = beginStaging(in: [folder])
        defer { endStaging(operation) }
        let holder = folder.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
        do {
            try FileSystem.makeDirectoryExclusively(holder)
        } catch {
            return fail(destination, FileOpFailure.Reason(error: error))
        }
        defer { Self.removeTree(holder) }
        let staged = holder.appendingPathComponent(name)
        let copy = copier(for: transfer)
        do {
            try copy(source, staged)
        } catch is TransferCancelled {
            result.cancelled = true
            return result
        } catch {
            return fail(source, FileOpFailure.Reason(error: error))
        }
        if transfer?.isCancelled == true {
            result.cancelled = true
            return result
        }
        if let tags { result.tagsFailed = !Self.apply(tags, to: staged) }

        // the old item makes way only now, with the finished copy waiting
        if FileSystem.exists(destination) {
            guard replacing else { return fail(destination, .nameTaken) }
            do {
                // under the name it has there (`a.txt` for a chosen `A.txt`), which is the name ⌘Z gives back
                let there = folder.appendingPathComponent(PathInput.asSpelledOnDisk(destination).lastPathComponent).fileNormalized
                result.replaced = JournalItem(from: there, to: try trasher.trash(there))
            } catch {
                return fail(destination, .other(String(localized: "It couldn’t be moved to the Trash, so it wasn’t replaced.")))
            }
        }
        do {
            result.copy = JournalItem(from: source, to: try land(staged, at: destination, source: source, tags: tags, copy: copy, result: &result))
        } catch {
            putBack(&result)
            if error is TransferCancelled {
                result.cancelled = true
                return result
            }
            return fail(destination, FileOpFailure.Reason(error: error))
        }
        return result
    }

    /// The finished copy takes the name — never over anything (the old item is gone by now).
    private func land(
        _ staged: URL, at destination: URL, source: URL, tags: [FinderTag]?, copy: (URL, URL) throws -> Void, result: inout SaveAsResult
    ) throws -> URL {
        do {
            try moveWithoutReplacing(staged, destination)
            return destination
        } catch let error as POSIXError where error.code == .EACCES || error.code == .EPERM {
            // a locked item, a read-only folder, an ACL that denies delete: see `copyBesideAndLand`
            let name = destination.lastPathComponent
            if let landed = try? landLifting(staged, in: destination.parentFolder, nameAt: { _ in name }) { return landed }
            try copyStraight(source, to: destination, copy: copy)
            if let tags { result.tagsFailed = !Self.apply(tags, to: destination) }
            return destination
        }
    }

    /// The copy could not take the name after the old item had gone to the Trash: bring the old one back. When even that fails it
    /// stays in the Trash and `result.replaced` says so (the app records it, so ⌘Z can restore it).
    private func putBack(_ result: inout SaveAsResult) {
        guard let replaced = result.replaced, let original = replaced.from, let trashed = replaced.to else { return }
        if (try? moveWithoutReplacing(trashed, original)) != nil { result.replaced = nil }
    }

    /// Write the chosen tags on an item we made. A symbolic link is left alone: writing "its" tags would change what it points at.
    /// A lock the copy brought along is lifted for the write and put back.
    static func apply(_ tags: [FinderTag], to item: URL) -> Bool {
        guard let info = FileSystem.linkInfo(item), !FileSystem.isSymlink(info) else { return true }
        guard case .tags(let current) = TagStorage.readRaw(item) else { return false }
        guard let wanted = SaveAsRules.tags(current: current, chosen: tags) else { return true }
        let mode = info.st_mode & 0o7777
        let readOnly = (mode & 0o200) == 0
        let locked = (info.st_flags & UInt32(UF_IMMUTABLE)) != 0
        if locked { lchflags(item.path, info.st_flags & ~UInt32(UF_IMMUTABLE)) }
        if readOnly { chmod(item.path, mode | 0o200) }
        defer {
            if readOnly { chmod(item.path, mode) }
            if locked { lchflags(item.path, info.st_flags) }
        }
        return TagStorage.write(wanted, to: item)
    }
}
