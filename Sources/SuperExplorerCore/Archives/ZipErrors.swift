import Foundation

/// Why an archive can't be read or extracted. Plain values, never shown raw: `ArchiveText` puts them in words.
public enum ZipError: Error, Sendable, Equatable {
    /// No end-of-central-directory record: not a ZIP, or cut off.
    case notAZip
    /// A record is out of place or contradicts another (the table of contents or an entry's data).
    case damaged(String)
    /// An entry that is password-protected.
    case encrypted(String)
    /// An entry packed with a method this reader does not know (anything but stored and deflate).
    case unsupportedMethod(method: UInt16, entry: String)
    /// An entry that would land outside the folder it is extracted into, or reach through a link (zip-slip). Nothing is written.
    case unsafe(entry: String, reason: ZipUnsafeReason)
    /// A multi-disk (split) archive.
    case multiPart
    /// More entries than the reader will hold in memory.
    case tooManyEntries(Int)
    /// The unpacked archive would not fit on the destination's volume.
    case notEnoughSpace(needed: Int64, available: Int64)
    /// The file could not be read (an `errno`'s words).
    case unreadable(String)
    /// Something could not be written while extracting (a name too long, a read-only folder, a full disk).
    case cannotWrite(entry: String, message: String, diskFull: Bool)
}

/// What is wrong with an entry that the extraction refuses.
public enum ZipUnsafeReason: Error, Sendable, Equatable {
    /// `/etc/passwd`: an absolute path.
    case absolutePath
    /// `../evil`, `a/../../evil`: leaves the destination.
    case parentTraversal
    /// A NUL in the name (a C string would stop there).
    case nulByte
    /// A symbolic link whose target is absolute, or reaches outside the destination, or goes through another link.
    case linkPointsOut(target: String)
    /// An entry that would be written through a symbolic link the archive itself made (`link -> dir`, then `link/file`).
    case writesThroughLink
}
