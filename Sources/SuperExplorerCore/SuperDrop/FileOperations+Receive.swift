import Foundation

/// The working place of one transfer that arrives over Super Drop (NB2, NB4): a hidden `.se-copy-<operation>-…` folder inside the
/// destination (F1's staging, written in the `StagingLedger`, so a run that dies half-way is cleaned up at the next launch) holding
/// the folder `items`, in which the whole tree is built (each top-level item under its cleaned name). Nothing shows in the destination
/// under an item's name until every file of the transfer is whole and checked (all or nothing).
public struct SuperDropHolder: Sendable, Equatable {
    public let operation: String
    /// The hidden folder.
    public let folder: URL
    /// The folder inside it that the tree is written to.
    public let items: URL
}

extension FileOperations {
    /// Make the working folder and the empty tree folder in it. Throws when the destination cannot be written.
    public func beginReceive(in destination: URL) throws -> SuperDropHolder {
        let operation = beginStaging(in: [destination])
        let folder = destination.appendingPathComponent(StagingLedger.holderName(operation: operation), isDirectory: true)
        do {
            try FileSystem.makeDirectoryExclusively(folder)
            let items = folder.appendingPathComponent("items", isDirectory: true)
            try FileSystem.makeDirectoryExclusively(items)
            return SuperDropHolder(operation: operation, folder: folder, items: items)
        } catch {
            endStaging(operation)
            throw error
        }
    }

    /// The whole tree is built and checked: give each top-level item its name in `destination` — the first free one ("a.pdf",
    /// "a 2.pdf"; a folder "Photos", "Photos 2") — by an exclusive rename, so nothing that is there is ever replaced. Returns where each
    /// item landed, in order. **All or nothing:** when one fails, the ones that landed are removed again (they are ours, just made).
    public func landReceived(_ holder: SuperDropHolder, tops: [(name: String, isFolder: Bool)], in destination: URL) throws -> [URL] {
        var landed: [URL] = []
        do {
            for top in tops {
                let source = holder.items.appendingPathComponent(top.name, isDirectory: top.isFolder)
                let url = try land(source, in: destination, nameAt: { top.isFolder ? SuperDropReceiving.numberedFolder(top.name, $0) : SuperDropReceiving.numbered(top.name, $0) })
                landed.append(url)
            }
        } catch {
            for url in landed { Self.removeTree(url) }
            throw error
        }
        return landed
    }

    /// The transfer is over, whatever way: take the working folder (and whatever is still in it) away and clear the ledger.
    public func endReceive(_ holder: SuperDropHolder) {
        Self.removeTree(holder.folder)
        endStaging(holder.operation)
    }
}
