import Foundation

/// How a set of items is archived: where the archive goes and what it is called (Finder's rules).
public enum CompressPlan {
    /// The name of an archive of several items, as in Finder.
    public static let multiName = "Archive.zip"

    /// The items to put in: each once, and none that is inside another one of the list (it is in the archive with its folder).
    public static func sources(_ urls: [URL]) -> [URL] {
        let unique = FileOperations.unique(urls)
        let all = Set(unique.map { PathUtil.normalize($0.path) })
        return unique.filter { url in
            var parent = (PathUtil.normalize(url.path) as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if all.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    /// `Folder.zip` / `a.txt.zip` for one item, `Archive.zip` for several (numbered when taken: `Archive 2.zip`).
    public static func archiveName(_ sources: [URL]) -> String {
        sources.count == 1 ? "\(sources[0].lastPathComponent).zip" : multiName
    }
}

extension FileOperations {
    /// Compress `urls` into a ZIP beside the first of them (I2; Hap's E2.6). Never overwrites: the archive is built in a hidden
    /// working folder and renamed onto the first free name by one exclusive rename, so a half-built archive never shows under its
    /// name; a failure or a cancel leaves nothing. Blocking.
    ///
    /// The archive is made by `/usr/bin/ditto`, as Finder's Compress makes it: extended attributes, tags and resource forks go
    /// into `__MACOSX/` entries, links stay links. One folder or file is archived where it is; several items (or a link, which
    /// `ditto` would follow) are first cloned side by side into the working folder, so they sit at the top level of the archive.
    ///
    /// What lands is `JournalItem(from: nil, to: archive)`: record it as `.compress` (undo sends the archive to the Trash).
    public func compress(_ urls: [URL], transfer: TransferTracker? = nil) -> OperationResult {
        var result = OperationResult()
        let sources = CompressPlan.sources(urls)
        guard let first = sources.first else { return result }

        var kinds: [stat] = []
        var names = Set<String>()
        for source in sources {
            guard let info = FileSystem.linkInfo(source) else {
                result.failures.append(FileOpFailure(url: source, reason: .notFound))
                return result
            }
            guard names.insert(Self.comparable(source.lastPathComponent)).inserted else {
                let words = "Two of the items are both called “\(source.lastPathComponent)”."
                result.failures.append(FileOpFailure(url: source, reason: .other(words)))
                return result
            }
            kinds.append(info)
        }

        let destination = first.parentFolder
        let wanted = CompressPlan.archiveName(sources)
        let operation = beginStaging(in: [destination])
        defer { endStaging(operation) }
        let holder = destination.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
        do {
            try FileSystem.makeDirectoryExclusively(holder)
        } catch {
            result.failures.append(FileOpFailure(url: first, error: error))
            return result
        }
        defer { Self.removeTree(holder) }

        do {
            try transfer?.throwIfCancelled()
            let built = holder.appendingPathComponent("archive.zip")
            var arguments = ["-c", "-k", "--sequesterRsrc"]
            if sources.count == 1, !FileSystem.isSymlink(kinds[0]) {
                // `--keepParent` makes the folder itself the top of the archive; with a file it would add the file's folder
                if FileSystem.isDirectory(kinds[0]) { arguments.append("--keepParent") }
                arguments += [first.path, built.path]
            } else {
                let contents = holder.appendingPathComponent("contents", isDirectory: true)
                try FileSystem.makeDirectoryExclusively(contents)
                for source in sources {
                    transfer?.setCurrent(source.lastPathComponent)
                    let target = contents.appendingPathComponent(source.lastPathComponent)
                    if let transfer { try copyWatched(source, target, transfer) } else { try copy(source, target) }
                }
                arguments += [contents.path, built.path]
            }
            transfer?.setCurrent(wanted)
            try Self.runArchiver(compressTool, arguments, transfer: transfer)
            try transfer?.throwIfCancelled()
            let landed = try land(built, in: destination, nameAt: { FileNaming.pasteName(wanted, isDirectory: false, n: $0) })
            result.items.append(JournalItem(from: nil, to: landed))
        } catch is TransferCancelled {
            result.cancelled = true
        } catch let error as ArchiverError {
            result.failures.append(FileOpFailure(url: first, reason: Self.reason(archiverSaid: error.message)))
        } catch {
            result.failures.append(FileOpFailure(url: first, error: error))
        }
        return result
    }

    private struct ArchiverError: Error {
        /// What the tool wrote to its error output.
        var message: String
    }

    /// Plain words for what the archiver said: its own lines name paths inside the hidden working folder.
    private static func reason(archiverSaid said: String) -> FileOpFailure.Reason {
        let said = said.lowercased()
        if said.contains("no space left") { return .diskFull }
        if said.contains("permission denied") || said.contains("operation not permitted") { return .permissionDenied }
        if said.contains("read-only file system") { return .readOnlyVolume }
        return .other("The archive couldn’t be made.")
    }

    /// Run the archiver (an argument array, never a shell line) and wait; a cancel ends it by its own pid.
    private static func runArchiver(_ tool: URL, _ arguments: [String], transfer: TransferTracker?) throws {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        // a file, not a pipe: nothing can fill up and stall the tool
        let errors = FileManager.default.temporaryDirectory.appendingPathComponent("se-compress-\(UUID().uuidString.prefix(8)).err")
        FileManager.default.createFile(atPath: errors.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try? FileHandle(forWritingTo: errors)
        process.standardError = handle ?? FileHandle.nullDevice
        defer {
            try? handle?.close()
            try? FileManager.default.removeItem(at: errors)
        }
        try process.run()
        let pid = process.processIdentifier
        let token = transfer?.onCancel { kill(pid, SIGTERM) }
        process.waitUntilExit()
        if let token { transfer?.removeCancelHandler(token) }
        try transfer?.throwIfCancelled()
        guard process.terminationStatus == 0 else {
            let said = ((try? Data(contentsOf: errors)) ?? Data()).prefix(4_096)
            throw ArchiverError(message: String(decoding: said, as: UTF8.self))
        }
    }
}
