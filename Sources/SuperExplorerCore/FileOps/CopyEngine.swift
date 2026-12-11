import Foundation

/// THE place where bytes are copied. Every copy of the app — paste, duplicate, the copy half of a move across disks, and
/// later drag and drop — goes through `copy(from:to:)`, so one story (TR1: progress and Cancel) can change how copying is done
/// without touching any caller.
///
/// What it keeps, measured on this macOS (see `CopyEngineTests`): `FileManager.copyItem` is built on `copyfile(3)` with
/// `COPYFILE_ALL`, i.e. what Finder keeps — data, Finder tags (`com.apple.metadata:_kMDItemUserTags`) and every other extended
/// attribute, resource forks, quarantine, ACLs, the hidden flag, creation and modification dates, permissions — and on APFS a
/// copy of a file is a `clonefile` (instant, no extra space). Symlinks are copied as links. So there is no `copyfile` code
/// here: the system's own call already does what Finder does.
public enum CopyEngine {
    /// Copy `source` (a file, a folder with everything in it, a package, a link) to `destination`, which must NOT exist.
    public static func copy(from source: URL, to destination: URL) throws {
        try FileManager.default.copyItem(at: source, to: destination)
    }
}
