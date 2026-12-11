import Foundation

/// What the selection adds up to (the status bar's "1 selected (3.2 GB)").
public struct SelectionSummary: Sendable, Equatable {
    /// Selected files (a symlink counts as the file it is; Finder sizes the link itself).
    public var files = 0
    /// Selected folders and packages — the things whose size needs a walk (FS1).
    public var folders = 0
    /// Bytes of the selected files.
    public var fileBytes: Int64 = 0
    /// Bytes of the selected folders FS1 has measured (0 while there is no FS1 or nothing is measured).
    public var folderBytes: Int64 = 0
    /// Folders nobody has measured (yet): their size is not in `totalBytes`.
    public var unmeasuredFolders = 0
    /// The first `sampleLimit` unmeasured folders: what the status bar asks FS1 to measure.
    public var unmeasuredSample: [URL] = []
    public static let sampleLimit = 200
    /// Selected paths the pane's listing does not hold (yet) — counted in "N selected", not in any size.
    public var unlisted = 0

    public init() {}

    public var totalBytes: Int64 { fileBytes + folderBytes }
    /// Something with a size is selected (files, or a folder that has been measured).
    public var hasKnownSize: Bool { files > 0 || folders > unmeasuredFolders }
    /// Every selected folder is in the total.
    public var isComplete: Bool { unmeasuredFolders == 0 }
}

/// What a folder weighs, as far as anyone knows. **The seam FS1 (folder sizes) fills**: it registers one source
/// (`StatusBarSeams.folderSizes`) and the status bar adds the measured folders to the selection's total.
public protocol FolderSizeSource: Sendable {
    /// The measured size of everything inside `folder`; `nil` while it has not been measured. Called from a background
    /// thread, once per selected folder: answer from memory, never walk the disk here.
    func measuredSize(of folder: URL) -> Int64?
    /// The status bar would like these folders measured (at most 200 of the selection, visible ones first). Start the
    /// walks if you have not, then post `StatusBarSeams.folderSizesDidChange` as results come in. Called on the main thread.
    func requestMeasurement(of folders: [URL])
}

extension FolderSizeSource {
    public func requestMeasurement(of folders: [URL]) {}
}

public enum SelectionSize {
    /// Adds up the selected entries: `selection` is what the pane has selected, `entries` what it lists. Pure and
    /// thread-safe — the app runs it off the main thread for a big selection, and `isCancelled` (polled every few thousand
    /// entries) lets a newer selection stop an older one. Returns `nil` when cancelled.
    public static func summarize(
        selection: [URL], entries: [FileEntry], folderSize: (URL) -> Int64? = { _ in nil },
        isCancelled: () -> Bool = { false }
    ) -> SelectionSummary? {
        var summary = SelectionSummary()
        if selection.isEmpty { return summary }
        let wanted = Set(selection)
        var found = 0
        for (index, entry) in entries.enumerated() {
            if index & 0x7FF == 0, isCancelled() { return nil }
            guard wanted.contains(entry.url) else { continue }
            found += 1
            if entry.isDirectoryOnDisk {
                summary.folders += 1
                if let size = folderSize(entry.url) {
                    summary.folderBytes += max(0, size)
                } else {
                    summary.unmeasuredFolders += 1
                    if summary.unmeasuredSample.count < SelectionSummary.sampleLimit { summary.unmeasuredSample.append(entry.url) }
                }
            } else {
                summary.files += 1
                summary.fileBytes += max(0, entry.size ?? 0)
            }
            if found == wanted.count { break }
        }
        summary.unlisted = max(0, wanted.count - found)
        return summary
    }
}
