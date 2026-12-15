import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// **The picture viewer's rules (X17), without a window.** Which files are pictures, the sequence the viewer steps through (built from
/// what the pane shows and what was selected when "Open" was chosen), stepping with no wrap at the ends, "3 of 12", what to show when
/// the folder changes under the viewer, which neighbours to decode ahead, and how big the window opens.
public enum PictureKinds {
    /// A picture the viewer shows: a file (never a folder or a package) the preview pane's image renderer draws too.
    public static func isPicture(_ entry: FileEntry) -> Bool {
        !entry.isDirectoryOnDisk && PreviewKinds.isImage(contentType: entry.contentTypeIdentifier, ext: entry.ext)
    }

    /// The same for a bare URL (a link's original, a file named in an Open request): the file's extension says what it is.
    public static func isPicture(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return PreviewKinds.isImage(contentType: UTType(filenameExtension: ext)?.identifier, ext: ext)
    }

    /// The pictures among `entries`, in their order (the pane's: its sort, hidden files, filters).
    public static func pictures(in entries: [FileEntry]) -> [URL] {
        entries.filter(isPicture).map(\.url)
    }
}

/// What the viewer shows a file as: a picture (anything the system calls an image — every camera RAW, HEIC, AVIF, WebP, SVG, PSD …) or a
/// video (anything the system calls a movie). Audio, PDFs, text, folders and packages are neither: the viewer steps over them.
public enum ViewerItemKind: String, Sendable, Equatable {
    case picture, video
}

/// **Which files are in the viewer's sequence** (pictures and videos, interleaved in the pane's order).
public enum ViewerKinds {
    public static func kind(of entry: FileEntry) -> ViewerItemKind? {
        guard !entry.isDirectoryOnDisk else { return nil }
        if PreviewKinds.isImage(contentType: entry.contentTypeIdentifier, ext: entry.ext) { return .picture }
        return PreviewMediaKinds.kind(contentType: entry.contentTypeIdentifier, ext: entry.ext, size: entry.size) == .video ? .video : nil
    }

    /// The same for a bare URL (a link's original, a file named in an Open request): the extension says what it is. `size` matters only
    /// for `.mts` (a camcorder's clip is over a megabyte, a TypeScript module is not).
    public static func kind(url: URL, size: Int64? = nil) -> ViewerItemKind? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        let type = UTType(filenameExtension: ext)?.identifier
        if PreviewKinds.isImage(contentType: type, ext: ext) { return .picture }
        return PreviewMediaKinds.kind(contentType: type, ext: ext, size: size) == .video ? .video : nil
    }

    /// The viewer's items among `entries`, in their order (the pane's: its sort, hidden files, filters).
    public static func items(in entries: [FileEntry]) -> [URL] {
        entries.filter { kind(of: $0) != nil }.map(\.url)
    }

    /// The text of a video tile's duration badge in the filmstrip ("0:02", "1:02:03").
    public static func durationBadge(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return PreviewMediaFormat.duration(seconds)
    }
}

/// The pictures (and videos) the viewer steps through, and which one is on show.
public struct ImageSequence: Equatable, Sendable {
    public private(set) var items: [URL]
    public private(set) var index: Int

    /// What a folder change did to the picture on show.
    public enum Change: Equatable, Sendable {
        /// The same picture, the same place.
        case unchanged
        /// The same picture, somewhere else in the list (or under another name).
        case kept
        /// The picture on show went away: this one is shown instead.
        case moved(to: URL)
        /// No picture is left.
        case closed
    }

    public init?(items: [URL], current: URL) {
        guard !items.isEmpty else { return nil }
        self.items = items
        self.index = items.firstIndex(of: current) ?? 0
    }

    // MARK: opening

    /// The sequence for "Open" on `opened` (the pictures the user opened, the one to show first): with several pictures the viewer
    /// steps through exactly those (in the pane's order), with one it steps through every picture the pane shows. `displayed` are
    /// the pane's pictures in order. A picture the pane does not show (an alias's original, a hidden file) is the only one, or
    /// follows the others.
    public static func opening(_ opened: [URL], displayed: [URL]) -> ImageSequence? {
        guard let first = opened.first else { return nil }
        if opened.count > 1 {
            let chosen = Set(opened)
            var items = displayed.filter(chosen.contains)
            let shown = Set(items)
            items += opened.filter { !shown.contains($0) }
            return ImageSequence(items: items, current: items[0])
        }
        return displayed.contains(first) ? ImageSequence(items: displayed, current: first) : ImageSequence(items: [first], current: first)
    }

    // MARK: reading

    public var current: URL { items[index] }
    public var count: Int { items.count }
    public var canStepBack: Bool { index > 0 }
    public var canStepForward: Bool { index < items.count - 1 }

    /// "3 of 12" — the window's subtitle.
    public var positionLabel: String { Self.positionLabel(position: index + 1, count: items.count) }

    public static func positionLabel(position: Int, count: Int) -> String {
        String(localized: "\(position) of \(count)")
    }

    // MARK: stepping (no wrap)

    /// Move `delta` pictures; stops at either end. Returns whether the picture on show changed.
    @discardableResult
    public mutating func step(_ delta: Int) -> Bool { jump(toIndex: index + delta) }

    @discardableResult public mutating func home() -> Bool { jump(toIndex: 0) }
    @discardableResult public mutating func end() -> Bool { jump(toIndex: items.count - 1) }

    /// Show `url` (a click in the filmstrip). A picture that is not in the sequence changes nothing.
    @discardableResult
    public mutating func jump(to url: URL) -> Bool {
        guard let target = items.firstIndex(of: url) else { return false }
        return jump(toIndex: target)
    }

    @discardableResult
    public mutating func jump(toIndex target: Int) -> Bool {
        let clamped = min(max(target, 0), items.count - 1)
        guard clamped != index else { return false }
        index = clamped
        return true
    }

    // MARK: the folder changes

    /// The folder's pictures are now `newItems` (in the order the pane would show them); `renames` are renames the app itself made.
    /// The picture on show stays on show — under its new name after a rename, in its new place after an addition. When it is gone the
    /// next picture of the old list that is still there is shown, else the one before it, else (nothing of the old list is left)
    /// whatever sits at the same place. No picture left: `.closed`, and the sequence keeps its last state.
    public mutating func apply(_ newItems: [URL], renames: [PathMove] = []) -> Change {
        guard !newItems.isEmpty else { return .closed }
        let rename = Dictionary(renames.map { ($0.from, $0.to) }, uniquingKeysWith: { _, last in last })
        func followed(_ url: URL) -> URL { rename[url] ?? url }
        let present = Set(newItems)
        let shown = followed(current)
        if present.contains(shown) {
            let target = newItems.firstIndex(of: shown) ?? 0
            let same = newItems == items && target == index
            items = newItems
            index = target
            return same ? .unchanged : .kept
        }
        // the picture on show went away: the next one of the old list that is still there, else the one before it
        let old = items.map(followed)
        let after = old[(index + 1)...].first(where: present.contains)
        let behind = old[..<index].last(where: present.contains)
        let pick = after ?? behind ?? newItems[min(index, newItems.count - 1)]
        items = newItems
        index = newItems.firstIndex(of: pick) ?? 0
        return .moved(to: items[index])
    }

    /// The folder lost these pictures, nothing else changed (a viewer over a fixed set of pictures: the ones that were selected).
    public mutating func removing(where isGone: (URL) -> Bool) -> Change {
        apply(items.filter { !isGone($0) })
    }

    // MARK: decoding ahead

    /// The pictures worth decoding before they are asked for: the next one in the direction the user is going, then the other
    /// neighbour. `lastDelta` > 0 = going forward (the first look is forward).
    public func prefetch(lastDelta: Int = 1) -> [URL] {
        let forward = index + 1 < items.count ? [items[index + 1]] : []
        let backward = index > 0 ? [items[index - 1]] : []
        return lastDelta >= 0 ? forward + backward : backward + forward
    }
}

/// How big the viewer's window opens, and what it remembers. (`SessionFrame`s are in AppKit's coordinates, like the session's.)
public enum ImageViewerLayout {
    /// The window never opens smaller than this (content size, points).
    public static let minContentSize = CGSize(width: 980, height: 480)
    /// The window opens at most this part of the screen's visible frame.
    public static let screenShare: Double = 0.8

    /// The content size a window opens at for a picture of `picture` points: the picture at 100 % when that fits, else shrunk to fit
    /// `screen`'s share, never below the minimum. `reservedHeight` is room the picture does not get (the filmstrip).
    public static func contentSize(picture: CGSize?, screen: CGSize, reservedHeight: Double = 0) -> CGSize {
        let maxWidth = max(Double(minContentSize.width), screen.width * screenShare)
        let maxHeight = max(Double(minContentSize.height), screen.height * screenShare)
        guard let picture, picture.width > 0, picture.height > 0 else {
            return CGSize(width: min(maxWidth, 900), height: min(maxHeight, 640))
        }
        let availableHeight = max(1, maxHeight - reservedHeight)
        let scale = min(1, maxWidth / Double(picture.width), availableHeight / Double(picture.height))
        let width = max(Double(minContentSize.width), (Double(picture.width) * scale).rounded())
        let height = max(Double(minContentSize.height), (Double(picture.height) * scale).rounded() + reservedHeight)
        return CGSize(width: min(width, maxWidth), height: min(height, maxHeight))
    }
}

/// What the viewer remembers between runs (settings namespace `image-viewer`): the filmstrip choice and where the window was.
public struct ImageViewerMemory: Codable, Equatable, Sendable {
    public static let namespace = "image-viewer"

    public var showsFilmstrip = true
    /// X18: the inspector (⌘I) is open.
    public var showsInspector = false
    public var frame: SessionFrame?

    public init() {}

    private enum CodingKeys: String, CodingKey { case showsFilmstrip, showsInspector, frame }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showsFilmstrip = (try? c.decodeIfPresent(Bool.self, forKey: .showsFilmstrip)) ?? true
        showsInspector = (try? c.decodeIfPresent(Bool.self, forKey: .showsInspector)) ?? false
        frame = (try? c.decodeIfPresent(SessionFrame.self, forKey: .frame)) ?? nil
    }
}
