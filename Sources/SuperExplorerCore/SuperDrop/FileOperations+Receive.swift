import Foundation

/// The working place of one file that arrives over Super Drop (NB2): a hidden `.se-copy-<operation>-…` folder inside the destination
/// (F1's staging, written in the `StagingLedger`, so a run that dies half-way is cleaned up at the next launch) holding the one file
/// being written. Nothing shows in the folder under the file's name until it is whole and checked.
public struct SuperDropHolder: Sendable, Equatable {
    public let operation: String
    /// The hidden folder.
    public let folder: URL
    /// The file inside it that the pieces are written to.
    public let file: URL
}

extension FileOperations {
    /// Make the working folder and the empty file in it. Throws when the destination cannot be written.
    public func beginReceive(in destination: URL) throws -> SuperDropHolder {
        let operation = beginStaging(in: [destination])
        let folder = destination.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
        do {
            try FileSystem.makeDirectoryExclusively(folder)
            let file = folder.appendingPathComponent("incoming")
            try FileSystem.makeFileExclusively(file)
            return SuperDropHolder(operation: operation, folder: folder, file: file)
        } catch {
            endStaging(operation)
            throw error
        }
    }

    /// The file is whole and checked: give it its name in `destination` — the first free one ("a.pdf", "a 2.pdf"…), by an exclusive
    /// rename, so nothing that is there is ever replaced. Returns the file's URL.
    public func landReceived(_ holder: SuperDropHolder, name: String, in destination: URL) throws -> URL {
        try land(holder.file, in: destination, nameAt: { SuperDropReceiving.numbered(name, $0) })
    }

    /// The transfer is over, whatever way: take the working folder (and whatever is still in it) away and clear the ledger.
    public func endReceive(_ holder: SuperDropHolder) {
        Self.removeTree(holder.folder)
        endStaging(holder.operation)
    }
}
