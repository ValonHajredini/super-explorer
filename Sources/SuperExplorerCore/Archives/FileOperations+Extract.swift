import Foundation

extension FileOperations {
    /// Unpack the ZIP archive `archive` into a NEW folder inside `folder` (P4). Never overwrites: the result is made in a hidden working
    /// folder next to where it will go and renamed onto the first free name (`fonts`, `fonts 2`, `fonts 3` …) by one exclusive rename —
    /// the same guarantee as a paste, so a taken name is never touched and a half-written folder never shows. A failed or cancelled
    /// extraction removes its working folder and leaves nothing. `transfer` counts what is unpacked and stops it (`cancelled`).
    ///
    /// What lands is `JournalItem(from: archive, to: new folder)`: record it as `.extract` (undo sends the folder to the Trash).
    /// Refused as a whole, before anything is written: an entry that would land outside the folder, a link that points out, a
    /// password, an unknown method, too little free space (`ZipExtractor.plan`).
    public func extract(_ archive: URL, into folder: URL, transfer: TransferTracker? = nil) -> OperationResult {
        var result = OperationResult()
        let destination = folder.fileNormalized
        guard let destInfo = FileSystem.info(destination), FileSystem.isDirectory(destInfo) else {
            result.failures.append(FileOpFailure(url: archive, reason: FileSystem.exists(destination) ? .notAFolder : .notFound))
            return result
        }
        guard let info = FileSystem.info(archive), FileSystem.isRegular(info) else {
            result.failures.append(FileOpFailure(url: archive, reason: .notFound))
            return result
        }
        let operation = beginStaging(in: [destination])
        defer { endStaging(operation) }
        var holder: URL?
        defer { if let holder { Self.removeTree(holder) } }
        do {
            let source = try ZipFileSource(url: archive)
            let plan = try ZipExtractor.plan(source, archiveName: archive.lastPathComponent, tracker: transfer)
            try Self.requireRoom(plan.totalBytes, in: destination)
            try transfer?.throwIfCancelled()

            let working = destination.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
            try FileSystem.makeDirectoryExclusively(working)
            holder = working
            let staged = try ZipExtractor.write(
                plan, from: source, into: working, tracker: transfer, quarantine: ZipExtractor.quarantine(of: archive))
            try transfer?.throwIfCancelled()
            let landed = try land(staged, in: destination, nameAt: { FileNaming.pasteName(plan.folderName, isDirectory: true, n: $0) })
            result.items.append(JournalItem(from: archive, to: landed))
        } catch is TransferCancelled {
            result.cancelled = true
        } catch let error as ZipError {
            result.failures.append(FileOpFailure(url: archive, reason: Self.reason(for: error)))
        } catch {
            result.failures.append(FileOpFailure(url: archive, error: error))
        }
        return result
    }

    private static func reason(for error: ZipError) -> FileOpFailure.Reason {
        switch error {
        case .notEnoughSpace, .cannotWrite(_, _, diskFull: true): .diskFull
        default: .other(ArchiveText.sentence(for: error))
        }
    }

    /// The files will take `bytes` once unpacked: refuse before writing when the volume has less free (APFS gives "available for
    /// important usage", what Finder says is free). A volume that does not say is believed.
    static func requireRoom(_ bytes: UInt64, in folder: URL) throws {
        guard bytes > 0 else { return }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // "for important usage" (what Finder shows as free) is 0 on a volume that is not APFS — a USB stick, a network share: the plain
        // number then
        let important = values?.volumeAvailableCapacityForImportantUsage ?? 0
        let free = important > 0 ? important : values?.volumeAvailableCapacity.map(Int64.init)
        guard let free, free >= 0 else { return }
        if bytes > UInt64(free) { throw ZipError.notEnoughSpace(needed: Int64(clamping: bytes), available: free) }
    }
}
