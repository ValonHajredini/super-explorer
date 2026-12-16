import Foundation
import UniformTypeIdentifiers

// The pure rules of the preview pane (Hap's `previewWidth.ts`, `ui.previewVisible`, the renderer scoring and the copy of the
// cards). Everything here is decided without a window so `CoreTests` can pin it; `Features/Preview` only shows the result.

/// What the preview pane remembers between launches (settings namespace `preview`).
public struct PreviewSettings: Codable, Equatable, Sendable {
    public static let namespace = "preview"

    /// The user's wish (⇧⌘P). The pane can still be away because the active pane's view previews the selection itself.
    public var visible: Bool
    /// The width the user dragged the pane to; `nil` = never chosen, so the default for the window applies.
    public var width: Double?

    public init(visible: Bool = true, width: Double? = nil) {
        self.visible = visible
        self.width = width
    }

    // A file written by an older / newer build (a missing key) must not reset the other value.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        width = try c.decodeIfPresent(Double.self, forKey: .width)
    }
}

/// The preview pane has ONE width (Hap's Q2.2): what is selected never changes it, so a list never reflows under the pointer
/// between the two clicks of a double-click. Only the window and the user's own drag move it.
public enum PreviewWidth {
    /// Default in a roomy window.
    public static let standard: Double = 300
    /// Default in a narrow window or with four panes, so the panes stay usable.
    public static let compact: Double = 260
    /// The user can drag the pane's edge between `minimum` and `maximum(windowWidth:)`.
    public static let minimum: Double = 240
    /// The widest the pane may be: this share of the window (the sidebar at its narrowest and `narrowestList` keep their room,
    /// so in a small window the pane may get less).
    public static let maximumShare: Double = 0.75

    /// While the pane is open the list may be squeezed down to this (one column of a split tab keeps its own minimum), so the pane
    /// can reach `maximumShare` of the window with the sidebar showing. With the pane away the list keeps its normal minimum.
    public static let narrowestList: Double = 160

    /// The widest the pane can be in a window this wide.
    public static func maximum(windowWidth: Double) -> Double { max(minimum, (windowWidth * maximumShare).rounded(.down)) }
    /// A window narrower than this (points) gets the compact default.
    public static let narrowWindow: Double = 1100

    /// How much window the pane needs: the sidebar (at its narrowest), one column of the list and the pane at its narrowest.
    public static func roomNeeded(sidebar: Double, contentMinimum: Double) -> Double { sidebar + contentMinimum + minimum }
    /// How much more than `roomNeeded` a window needs before a pane that stepped aside comes back (so it does not flicker
    /// while a window edge is dragged across the line).
    public static let roomHysteresis: Double = 24

    /// Does a window this wide have room for the pane? A pane that cannot fit steps aside (as it does for the column view) instead
    /// of keeping the window from being made narrow: AppKit would hold the window at the pane's minimum.
    public static func windowHasRoom(windowWidth: Double, needed: Double, paneIsOut: Bool) -> Bool {
        paneIsOut ? windowWidth >= needed + roomHysteresis : windowWidth >= needed
    }

    /// The window is being dragged narrower and would leave the pane no room: AppKit holds a window at the smallest size its
    /// content allows, so the pane must already be gone when the drag reaches it (the proposed width never goes below `needed`).
    public static func dragLeavesNoRoom(proposed: Double, current: Double, needed: Double) -> Bool {
        proposed < current && proposed <= needed
    }

    /// The width when the user has not chosen one.
    public static func defaultWidth(windowWidth: Double, paneCount: Int = 1) -> Double {
        windowWidth < narrowWindow || paneCount >= 4 ? compact : standard
    }

    /// A saved / dragged width brought into its range; `available` is the most the window leaves the pane.
    public static func clamp(_ width: Double, windowWidth: Double, available: Double = .infinity) -> Double {
        let upper = max(minimum, min(maximum(windowWidth: windowWidth), available))
        return min(upper, max(minimum, width)).rounded()
    }

    /// What the pane measures right now: the user's width if there is one, else the default for this window.
    public static func resolved(saved: Double?, windowWidth: Double, paneCount: Int = 1, available: Double = .infinity) -> Double {
        clamp(saved ?? defaultWidth(windowWidth: windowWidth, paneCount: paneCount), windowWidth: windowWidth, available: available)
    }
}

/// Is the pane on screen? (Hap's `hidesPreviewPane`.)
public enum PreviewPaneRules {
    /// What ⇧⌘P says: the saved wish — but a terminal needs the width, so in a tab that has one the pane stays away unless it
    /// was asked for there (and that is not saved).
    public static func wanted(userWants: Bool, terminalInTab: Bool, besideTerminal: Bool) -> Bool {
        terminalInTab ? besideTerminal : userWants
    }

    /// The user's wish, unless the active pane shows a view that previews the selection itself (the column view) — and that
    /// is not covered by an override (search results), which is a list again. ⇧⌘P is remembered for the other views.
    /// `windowHasRoom` is false in a window too narrow for sidebar + a column + the pane: it steps aside until there is room.
    public static func isShown(userWants: Bool, viewHidesPreview: Bool, overridden: Bool, windowHasRoom: Bool = true) -> Bool {
        userWants && windowHasRoom && (overridden || !viewHidesPreview)
    }
}

/// Which preview renderer wins.
public enum PreviewMatch {
    /// The index of the highest score above zero; the earlier one on a tie (contributions are sorted by `order`). `nil` = nobody claims it.
    public static func best(_ scores: [Int]) -> Int? {
        var best: Int?
        var bestScore = 0
        for (index, score) in scores.enumerated() where score > bestScore {
            best = index
            bestScore = score
        }
        return best
    }
}

/// How long the pane keeps a renderer's controller (the rule every `previewRenderers` contribution lives by).
public enum PreviewRendererLifetime {
    public enum Step: Equatable, Sendable {
        /// Nothing about the file changed: the controller stays as it is and is not asked anything (another file of the folder
        /// changing, the listing being read again, the pane being laid out are none of its business).
        case keep
        /// The same file, changed on disk: ask the controller to refresh in place (`PreviewRendering.update(entry:)`); one that
        /// cannot (or is a plain view controller) is replaced by a fresh one.
        case refresh
        /// Another file, or another renderer wins now: a fresh controller.
        case replace
    }

    /// - Parameters:
    ///   - sameRendererAndFile: the controller on screen was made by this contribution for this path.
    ///   - shown: the entry that controller was last told about; `nil` = there is none.
    public static func step(sameRendererAndFile: Bool, shown: FileEntry?, now: FileEntry) -> Step {
        guard sameRendererAndFile, let shown else { return .replace }
        return changedOnDisk(shown, now) ? .refresh : .keep
    }

    /// "Changed on disk" is a new size or modification date — not the access time, which reading the file for its preview may
    /// move (a renderer must never be restarted by its own read).
    public static func changedOnDisk(_ a: FileEntry, _ b: FileEntry) -> Bool {
        a.size != b.size || a.modified != b.modified
    }
}

/// Which files the image renderer draws.
public enum PreviewKinds {
    /// Used when the system gave no type (an entry made by hand); a listing always carries one.
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico", "icns", "heic", "heif", "tif", "tiff", "avif",
    ]

    public static func isImage(contentType: String?, ext: String) -> Bool {
        if let id = contentType, let type = UTType(id), type.conforms(to: .image) { return true }
        return imageExtensions.contains(ext.lowercased())
    }
}

/// The words of the cards: a title block under the preview and the multi-selection summary.
public enum PreviewText {
    /// "3 items" / "1 item" — the same words and number format as the status bar.
    public static func itemsLabel(_ count: Int) -> String { Formatting.itemCount(count) }

    /// The line under the name: "PNG image · 2 KB", "Folder · 3 items" (just "Folder" while the count is unknown), "Application".
    public static func subtitle(kind: String, isFolder: Bool, isPackage: Bool, size: Int64?, itemCount: Int?) -> String {
        if isFolder { return itemCount.map { String(localized: "\(kind) · \(itemsLabel($0))") } ?? kind }
        if isPackage { return kind }
        guard let size else { return kind }
        return String(localized: "\(kind) · \(Formatting.formatSize(size))")
    }

    /// Several items selected: "3 items" and their total size ("folder sizes not included" when a folder is among them — a
    /// folder's size needs a walk, which is FS1's job).
    public static func multiple(count: Int, filesSize: Int64, hasFolders: Bool) -> (title: String, subtitle: String) {
        let size = Formatting.formatSize(filesSize)
        return (itemsLabel(count), hasFolders ? String(localized: "\(size) · folder sizes not included") : size)
    }
}

/// What the size line of a selection of several needs: the files' total and whether folders are among them ("2.4 MB · folder
/// sizes not included"). One pass over the selection — so a big one (⌘A in a folder of 100,000 files) is summed off the main thread.
public struct PreviewSelectionSize: Equatable, Sendable {
    /// Up to this many entries are summed on the main thread, at once; a bigger selection off it (the line waits for the sum).
    public static let inlineLimit = 2_000

    public var filesSize: Int64
    public var hasFolders: Bool

    public init(filesSize: Int64, hasFolders: Bool) {
        self.filesSize = filesSize
        self.hasFolders = hasFolders
    }

    public init(of entries: [FileEntry]) {
        var size: Int64 = 0
        var folders = false
        for entry in entries {
            if entry.isDirectoryOnDisk { folders = true } else { size += entry.size ?? 0 }
        }
        self.init(filesSize: size, hasFolders: folders)
    }
}

/// The words of the launcher's card in the pane (LB1's "Apps for this folder", Hap's `LauncherPreview`).
public enum PreviewLauncherText {
    public static func heading() -> String { String(localized: "Apps for this folder") }

    /// "This folder has its own apps: Terminal, Xcode." / "Uses the launcher from **home**: Terminal." — `bold` is the part of `text`
    /// shown in bold (the folder the set lives on), `nil` for none.
    public static func summary(isInherited: Bool, sourceName: String, appNames: [String]) -> (text: String, bold: String?) {
        let names = appNames.isEmpty ? String(localized: "no apps") : appNames.joined(separator: ", ")
        if isInherited { return (String(localized: "Uses the launcher from \(sourceName): \(names)."), sourceName) }
        return (String(localized: "This folder has its own apps: \(names)."), nil)
    }

    /// The link under it: "Set apps just for Projects…".
    public static func setUp(folderName: String) -> String { String(localized: "Set apps just for \(folderName)…") }
}

/// Rows of the info list come from several features (Created / Modified / Where from the pane, Tags from the tag feature,
/// Size from FS1). Two rows with the same label collapse into the one with the highest priority that has a value, so a
/// feature replaces a placeholder row without any registration-order games.
public struct InfoRowCandidate<Value> {
    public var label: String
    public var order: Int
    public var priority: Int
    public var value: Value?

    public init(label: String, order: Int, priority: Int = 0, value: Value?) {
        self.label = label
        self.order = order
        self.priority = priority
        self.value = value
    }
}

public enum InfoRowMerge {
    /// One row per label (the highest priority with a value wins; the first of equals), ordered by the winner's `order`.
    public static func merge<Value>(_ candidates: [InfoRowCandidate<Value>]) -> [(label: String, value: Value)] {
        var winners: [(index: Int, candidate: InfoRowCandidate<Value>)] = []
        for (index, candidate) in candidates.enumerated() where candidate.value != nil {
            if let existing = winners.firstIndex(where: { $0.candidate.label == candidate.label }) {
                if candidate.priority > winners[existing].candidate.priority { winners[existing] = (index, candidate) }
            } else {
                winners.append((index, candidate))
            }
        }
        winners.sort { a, b in
            a.candidate.order != b.candidate.order ? a.candidate.order < b.candidate.order : a.index < b.index
        }
        return winners.compactMap { w in w.candidate.value.map { (w.candidate.label, $0) } }
    }
}
