import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

/// File icons for rows. Folders, packages, apps and links (`FileEntry.hasPathIcon`) have icons of their own
/// (`NSWorkspace.icon(forFile:)`, cached by path — for an alias or a symbolic link that icon already carries the small arrow
/// badge); ordinary files share the icon of their content type (cached by type), so scrolling a 10,000-file folder
/// asks the disk for nothing per row.
final class IconProvider {
    private var byPath: [String: NSImage] = [:]
    private var byType: [String: NSImage] = [:]
    private let pathCapacity = 2000

    /// The icon for a listing entry, sized for a row.
    func icon(for entry: FileEntry, size: CGFloat = Metrics.rowIconSize) -> NSImage {
        // by path: folders, packages and links (a link's icon carries the alias arrow, which only the path icon has — C1)
        if entry.hasPathIcon {
            return pathIcon(entry.url.path, size: size)
        }
        let typeKey = "\(entry.contentTypeIdentifier ?? "ext:\(entry.ext)")@\(Int(size))"
        if let cached = byType[typeKey] { return cached }
        let type = entry.contentTypeIdentifier.flatMap { UTType($0) } ?? UTType(filenameExtension: entry.ext) ?? .data
        let image = sized(NSWorkspace.shared.icon(for: type), size)
        byType[typeKey] = image
        return image
    }

    /// The icon of a folder / file at `path` (sidebar favorites…).
    func pathIcon(_ path: String, size: CGFloat) -> NSImage {
        let key = "\(path)@\(Int(size))"
        if let cached = byPath[key] { return cached }
        if byPath.count >= pathCapacity { byPath.removeAll(keepingCapacity: true) }
        let image = sized(NSWorkspace.shared.icon(forFile: path), size)
        byPath[key] = image
        return image
    }

    private func sized(_ image: NSImage, _ size: CGFloat) -> NSImage {
        let copy = (image.copy() as? NSImage) ?? image
        copy.size = NSSize(width: size, height: size)
        return copy
    }
}
