import Foundation

/// The size of the work a transfer is going to do — only there to give the progress bar a total ("1.2 GB of 4.8 GB"), so it is cheap by
/// construction: one `lstat`-level walk that runs next to the copy and **gives up** (`nil`: the bar stays indeterminate) once it has
/// used its time or entry budget, or when the transfer is cancelled. Symbolic links are counted as links, never followed. Never throws.
public enum TransferMeasure {
    public struct Measure: Sendable, Equatable {
        /// Bytes the copy will write.
        public var bytes: Int64 = 0
        /// Regular files and links (what `TransferTracker.Snapshot.filesDone` counts).
        public var files = 0

        public init(bytes: Int64 = 0, files: Int = 0) {
            self.bytes = bytes
            self.files = files
        }
    }

    /// Past this long the walk stops: a folder with a million files is not worth a long pre-walk.
    public static let defaultBudget: TimeInterval = 1.5
    public static let defaultMaxEntries = 300_000

    private struct GiveUp: Error {}

    /// Measure `sources`. In a `.move`, an item on the destination's own disk (`destinationDevice`) is renamed, not copied, so it costs
    /// nothing. `isCancelled` is asked often; `now` is the clock (a test can drive it).
    public static func measure(
        _ sources: [URL], mode: PasteMode, destinationDevice: dev_t?, budget: TimeInterval = defaultBudget,
        maxEntries: Int = defaultMaxEntries, isCancelled: () -> Bool = { false },
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) -> Measure? {
        let deadline = now() + budget
        var total = Measure()
        var seen = 0

        func check() throws {
            if isCancelled() || now() > deadline || seen > maxEntries { throw GiveUp() }
        }

        func walk(_ path: String) throws {
            try check()
            guard let directory = opendir(path) else { return }  // unreadable: the copy will say so; count what could be read
            defer { closedir(directory) }
            let descriptor = dirfd(directory)
            var folders: [String] = []
            while let entry = readdir(directory) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                seen += 1
                if seen > maxEntries || seen % 512 == 0 { try check() }
                var kind = entry.pointee.d_type
                var size: Int64 = 0
                if kind == UInt8(DT_REG) || kind == UInt8(DT_UNKNOWN) {
                    var info = stat()
                    if fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                        if kind == UInt8(DT_UNKNOWN) { kind = Self.kind(of: info) }
                        size = Int64(info.st_size)
                    } else {
                        continue  // gone meanwhile
                    }
                }
                switch kind {
                case UInt8(DT_DIR): folders.append(name)
                case UInt8(DT_REG):
                    total.bytes += size
                    total.files += 1
                case UInt8(DT_LNK): total.files += 1
                default: break  // a socket, a pipe: the copy refuses it
                }
            }
            for folder in folders { try walk(path + "/" + folder) }
        }

        do {
            for source in Self.unique(sources) {
                try check()
                guard let info = FileSystem.linkInfo(source) else { continue }  // gone: the paste reports it
                seen += 1
                if mode == .move, let destinationDevice, info.st_dev == destinationDevice { continue }  // a rename
                if FileSystem.isDirectory(info) {
                    try walk(source.path)
                } else {
                    if FileSystem.isRegular(info) { total.bytes += Int64(info.st_size) }
                    total.files += 1
                }
            }
        } catch {
            return nil
        }
        return total
    }

    private static func kind(of info: stat) -> UInt8 {
        if FileSystem.isDirectory(info) { return UInt8(DT_DIR) }
        if FileSystem.isSymlink(info) { return UInt8(DT_LNK) }
        if FileSystem.isRegular(info) { return UInt8(DT_REG) }
        return UInt8(DT_UNKNOWN)
    }

    private static func unique(_ urls: [URL]) -> [URL] { FileOperations.unique(urls) }
}
