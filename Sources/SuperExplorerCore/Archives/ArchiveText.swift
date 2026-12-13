import Foundation

/// The words of archives: what the preview says when an archive can't be read, why an extraction was refused, the header and the
/// "and N more" note. Every phrase goes through `String(localized:)`; numbers and sizes come from the system's formatters.
public enum ArchiveText {
    /// The preview's plain message for an archive it can't list (`PreviewMessage`).
    public static func previewMessage(for error: ZipError) -> String {
        switch error {
        case .notAZip: String(localized: "This isn’t a ZIP archive, or it is damaged.")
        case .multiPart: String(localized: "This archive is split into several files, which can’t be read.")
        case .tooManyEntries: String(localized: "This archive holds too many items to be listed.")
        case .unreadable: String(localized: "This archive can’t be read.")
        default: String(localized: "This archive can’t be read. It may be damaged.")
        }
    }

    /// The second line of the alert when an extraction did not happen: what is wrong, in a sentence.
    public static func sentence(for error: ZipError) -> String {
        switch shortened(error) {
        case .notAZip: String(localized: "It isn’t a ZIP archive, or it is damaged.")
        case .damaged(let what): String(localized: "The archive is damaged: \(what).")
        case .encrypted(let name): String(localized: "“\(name)” is password-protected, which can’t be extracted here.")
        case .unsupportedMethod(_, let name): String(localized: "“\(name)” is packed in a way that can’t be extracted here.")
        case .unsafe(let name, let reason):
            switch reason {
            case .absolutePath, .parentTraversal, .nulByte:
                String(localized: "“\(name)” would be written outside the folder it is extracted into, so nothing was extracted.")
            case .linkPointsOut(let target):
                String(localized: "“\(name)” is a link to “\(target)”, outside the extracted folder, so nothing was extracted.")
            case .writesThroughLink:
                String(localized: "“\(name)” would be written through a link, so nothing was extracted.")
            }
        case .multiPart: String(localized: "The archive is split into several files, which can’t be extracted.")
        case .tooManyEntries: String(localized: "The archive holds too many items.")
        case .notEnoughSpace(let needed, let available):
            String(localized: "It needs \(Formatting.formatSize(needed)) and the disk has \(Formatting.formatSize(max(0, available))) free.")
        case .unreadable(let why): String(localized: "The archive can’t be read (\(why)).")
        case .cannotWrite(let name, let why, _): String(localized: "“\(name)” couldn’t be written: \(why).")
        }
    }

    /// Names and link targets come from the archive and can be 64 KB long: an alert shows the start and the end.
    static func short(_ text: String) -> String {
        text.count > 120 ? "\(text.prefix(60))…\(text.suffix(50))" : text
    }

    private static func shortened(_ error: ZipError) -> ZipError {
        switch error {
        case .damaged(let what): .damaged(short(what))
        case .encrypted(let name): .encrypted(short(name))
        case .unsupportedMethod(let method, let name): .unsupportedMethod(method: method, entry: short(name))
        case .unsafe(let name, .linkPointsOut(let target)): .unsafe(entry: short(name), reason: .linkPointsOut(target: short(target)))
        case .unsafe(let name, let reason): .unsafe(entry: short(name), reason: reason)
        case .cannotWrite(let name, let why, let full): .cannotWrite(entry: short(name), message: why, diskFull: full)
        default: error
        }
    }

    /// The line over the list: "214 items".
    public static func itemsLabel(_ total: Int) -> String { Formatting.itemCount(total) }

    /// The note under a list that was cut at its limit: "and 2,345 more".
    public static func moreNote(shown: Int, total: Int) -> String? {
        guard total > shown else { return nil }
        let more = (total - shown).formatted(.number)
        return String(localized: "and \(more) more")
    }

    /// The line under the list while nothing is selected: "804 KB unpacked · 301 KB packed".
    public static func totals(size: UInt64, packed: UInt64) -> String {
        String(localized: "\(Formatting.formatSize(Int64(clamping: size))) unpacked · \(Formatting.formatSize(Int64(clamping: packed))) packed")
    }

    /// The label over the list.
    public static var listHeader: String { String(localized: "Inside the archive (not extracted)") }

    /// The facts of a selected row: "804 KB · packed 301 KB · modified 4 Dec 2026 at 10:12".
    public static func details(size: UInt64, packed: UInt64, isFolder: Bool, itemCount: Int, modified: Date?, now: Date = Date()) -> String {
        var parts: [String] = []
        if isFolder {
            parts.append(Formatting.itemCount(itemCount))
            parts.append(Formatting.formatSize(Int64(clamping: size)))
        } else {
            parts.append(Formatting.formatSize(Int64(clamping: size)))
            if packed != size { parts.append(String(localized: "packed \(Formatting.formatSize(Int64(clamping: packed)))")) }
        }
        if let modified { parts.append(Formatting.formatDate(modified, now: now)) }
        return parts.joined(separator: " · ")
    }
}
