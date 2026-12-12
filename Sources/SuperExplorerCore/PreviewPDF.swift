import Foundation
import UniformTypeIdentifiers

// The pure rules of the PDF preview (Hap's E4.8: `pdfModel.ts`, `useFind.ts`): which files are PDFs, the words of the page label and the
// find counter, where the strip of page thumbnails goes, the find state machine and the zoom steps. `Features/PreviewPDF` only shows them.

public enum PDFPreview {
    /// Is this a PDF the renderer should show? The system's type when it gave one (`com.adobe.pdf`), else the extension.
    public static func isPDF(contentType: String?, ext: String) -> Bool {
        if let id = contentType, let type = UTType(id), type.conforms(to: .pdf) { return true }
        return ext.lowercased() == "pdf"
    }

    /// A file up to this size is read into memory once (off the main thread) and the document is made from those bytes: nothing the
    /// document does later touches the file, so a PDF that is rewritten in place (LaTeX, a build script) can never pull the pages out from
    /// under the viewer (a mapped file that shrinks is a bus error). A bigger file is read lazily by PDFKit, page by page — it is never read whole.
    public static let inMemoryLimit: Int64 = 48 * 1024 * 1024

    // MARK: words

    /// "Page 2 of 12".
    public static func pageLabel(page: Int, count: Int) -> String {
        String(localized: "Page \(clampPage(page, count: count)) of \(max(count, 1))")
    }

    /// A page number (1-based) inside 1 … count (1 for an empty document).
    public static func clampPage(_ page: Int, count: Int) -> Int {
        min(max(1, page), max(1, count))
    }

    // MARK: which page is "current"

    /// Where a page lies in the viewport, top to bottom (any one vertical axis: the rule only compares lengths).
    public struct PageExtent: Equatable, Sendable {
        public var page: Int
        public var top: Double
        public var bottom: Double
        public init(page: Int, top: Double, bottom: Double) {
            self.page = page
            self.top = top
            self.bottom = bottom
        }
    }

    /// The page the "Page N of M" label names after a scroll or a jump (Hap's `currentPageAt`): the page we are on while it is fully in
    /// view, otherwise the one that fills most of the view (the first of two equals) — so at the very end of a document the last page wins
    /// over the sliver of the one above it, and a short page does not lose "current" to the next one just because the view is tall.
    /// `extents` are the pages that touch the viewport, in page order.
    public static func currentPage(current: Int, extents: [PageExtent], viewTop: Double, viewBottom: Double, count: Int) -> Int {
        var best: Int?
        var bestShown = 0.0
        for extent in extents {
            let shown = min(extent.bottom, viewBottom) - max(extent.top, viewTop)
            guard shown > 0 else { continue }
            if extent.page == current, extent.top >= viewTop - 1, extent.bottom <= viewBottom + 1 { return current }
            if shown > bestShown {
                best = extent.page
                bestShown = shown
            }
        }
        return clampPage(best ?? current, count: count)
    }

    // MARK: links

    /// The one kind of link a click in the preview may open: a web address. `nil` = the link does nothing.
    /// A PDF is shown in the pane, never followed, so everything a document can hang on a link is refused — `file:` (opens or runs what
    /// is on this Mac), `javascript:`, `mailto:`, `tel:`, an app's own scheme (`x-apple.systempreferences:`, `ms-word:`…), a relative
    /// address (it would resolve against the file) — and so is a web address that is not what it reads as: one with a name or password
    /// before the host (`https://apple.com@evil.example/` goes to evil.example) or with no host at all. What is left is handed to the
    /// default browser, which is the place built for untrusted addresses.
    public static func webLink(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = components.host, !host.isEmpty else { return nil }
        guard components.user == nil, components.password == nil else { return nil }
        guard url.absoluteString.utf8.count <= maxLinkLength else { return nil }
        return url
    }

    /// A web address longer than this is not opened (a browser's own limit is in this region; a megabyte of "address" is not a link).
    public static let maxLinkLength = 8192

    /// A press and a release this close together (points) are a click; further apart the pointer was dragged, and a drag opens nothing.
    public static let clickSlop: Double = 4

    public static func isClick(downX: Double, downY: Double, upX: Double, upY: Double) -> Bool {
        abs(upX - downX) <= clickSlop && abs(upY - downY) <= clickSlop
    }

    // MARK: PDFKit's own context menu

    /// What a line of PDFKit's context menu does, by the name of its action. PDFKit offers far more than the preview may do: on text
    /// that merely READS like an address, a path, a mail address or a phone number it adds Open Link, Open With, Quick Look Link / File,
    /// Compose Email, Add to Contacts, FaceTime — and "Open Link" opens whatever the text says (`file:`, `smb:`, an app's own scheme).
    /// So the menu keeps only the lines known to be harmless and drops everything else, including lines a later macOS adds:
    /// Copy / Copy Link, Look Up and Translate, Search with Google (a web search for the selected words, in the browser), the zoom lines
    /// and Next / Previous Page. (The display modes go too: the preview is always one continuous column.)
    public static let allowedMenuActions: Set<String> = [
        "copy:", "copyLink:",
        "_rvMenuItemAction", "_searchInGoogle:",
        "zoomIn:", "zoomOut:", "_setActualSize:", "_setAutoSize:",
        "goToNextPage:", "goToPreviousPage:",
    ]

    /// One line of a menu, as far as the filter cares: a divider, or a line with the name of its action (`nil` = it has none, a submenu).
    public enum MenuLine: Equatable, Sendable {
        case separator
        case action(String?)
    }

    /// The lines of PDFKit's menu the preview keeps (their positions in `lines`): the allowed actions, with the dividers tidied — none
    /// first, none last, never two in a row. An empty answer = show no menu.
    public static func keptMenuLines(_ lines: [MenuLine]) -> [Int] {
        var kept: [Int] = []
        var pendingSeparator: Int?
        for (index, line) in lines.enumerated() {
            switch line {
            case .separator:
                if !kept.isEmpty { pendingSeparator = index }
            case .action(let name):
                guard let name, allowedMenuActions.contains(name) else { continue }
                if let separator = pendingSeparator { kept.append(separator) }
                pendingSeparator = nil
                kept.append(index)
            }
        }
        return kept
    }

    // MARK: the strip of thumbnails

    /// What the user chose for the strip of page thumbnails (View ▸ Show / Hide Page Thumbnails, settings namespace `preview-pdf`);
    /// `nil` = nothing chosen yet, so the pane's width decides.
    public struct Settings: Codable, Equatable, Sendable {
        public static let namespace = "preview-pdf"
        public var thumbnails: Bool?
        public init(thumbnails: Bool? = nil) { self.thumbnails = thumbnails }
    }

    /// The renderer is this wide or wider (points) and the strip of thumbnails has room left of the page. A 300 pt pane (the default)
    /// gives the renderer 268; the narrowest (240 pt) 208, where a strip would leave a page too narrow to read, so the strip steps aside
    /// there (PDFKit's thumbnail view only lays out in a column on macOS — there is no horizontal strip to fall back on).
    public static let thumbnailsMinimumWidth: Double = 250
    /// How far past the line the width has to go before the strip comes or goes again (so a drag across the line does not flicker).
    public static let thumbnailsHysteresis: Double = 12

    /// Is the strip on screen? The user's choice wins; without one the width decides (with a little memory of what it was).
    public static func showsThumbnails(width: Double, choice: Bool?, previous: Bool? = nil) -> Bool {
        if let choice { return choice }
        guard width > 0 else { return previous ?? true }
        switch previous {
        case true?: return width >= thumbnailsMinimumWidth - thumbnailsHysteresis
        case false?: return width >= thumbnailsMinimumWidth + thumbnailsHysteresis
        case nil: return width >= thumbnailsMinimumWidth
        }
    }

    // MARK: zoom

    /// PDFView's scale factor: 1 = actual size (a point of the page is a point on screen).
    public static let minScale: Double = 0.05
    public static let maxScale: Double = 8

    /// The next scale factor in the direction of `direction` (+1 in, −1 out): the same steps as the image preview (multiples of 25 %,
    /// 25 … 800 %), so ⌘+ / ⌘− feel the same for a picture and a page.
    public static func zoomStep(scale: Double, direction: Int) -> Double {
        ImageZoom.stepZoom(percent: scale * 100, direction: direction) / 100
    }

    public static func canZoomIn(scale: Double) -> Bool { scale * 100 < ImageZoom.maxPercent - 0.5 }
    public static func canZoomOut(scale: Double) -> Bool { scale * 100 > ImageZoom.minPercent + 0.5 }
    public static func isActualSize(scale: Double) -> Bool { abs(scale - 1) <= 0.005 }

    /// "Fit" while the page follows the pane's width, else "125%".
    public static func zoomLabel(scale: Double, isFit: Bool) -> String {
        ImageZoom.label(percent: isFit ? nil : scale * 100)
    }
}

/// The state of "Find in PDF": the query, how many matches have come in, which one is current and whether the search is still running.
/// PDFKit's find is asynchronous and reports matches one by one, so the counter grows while it runs ("1 of 3+", then "1 of 12").
public struct PDFFindState: Equatable, Sendable {
    /// Matches are collected up to this many; a PDF with more reads "1 of 2000+" and the search stops (a word like "the" in a 2,000-page
    /// book would otherwise keep every highlight of the whole book alive).
    public static let maxMatches = 2000

    public private(set) var query = ""
    public private(set) var count = 0
    /// The current match, 0-based; `nil` while there is none.
    public private(set) var current: Int?
    public private(set) var isSearching = false
    public private(set) var isCapped = false

    public init() {}

    /// Is anything being looked for? (A query of only spaces is none.)
    public var isActive: Bool { !Self.normalized(query).isEmpty }

    public static func normalized(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A new query: everything of the old one is dropped. An empty one leaves the state idle.
    public mutating func start(_ newQuery: String) {
        self = PDFFindState()
        query = newQuery
        isSearching = isActive
    }

    /// The search finds one more match. `false` = this one is past the cap: do not keep it (the search is over — `finish()` was called).
    public mutating func found() -> Bool {
        guard isSearching else { return false }
        if count >= Self.maxMatches {
            isCapped = true
            isSearching = false
            return false
        }
        count += 1
        if current == nil { current = 0 }
        return true
    }

    /// The search ended (all pages read, or cancelled by the cap).
    public mutating func finish() { isSearching = false }

    /// Back to idle (the field was cleared, the document changed).
    public mutating func clear() { self = PDFFindState() }

    /// The match after the current one, wrapping round; `nil` when there are none.
    @discardableResult public mutating func next() -> Int? {
        guard count > 0 else { return nil }
        current = ((current ?? -1) + 1) % count
        return current
    }

    /// The match before the current one, wrapping round.
    @discardableResult public mutating func previous() -> Int? {
        guard count > 0 else { return nil }
        current = ((current ?? 0) - 1 + count) % count
        return current
    }

    /// Moves to the match with this index (a click on a highlight); out of range is ignored.
    public mutating func select(_ index: Int) {
        guard (0..<count).contains(index) else { return }
        current = index
    }

    /// What the counter next to the field says: nothing while idle, "Searching…" before the first hit, "3 of 12", "No matches", and a "+"
    /// while the count can still grow or stopped at the cap.
    public var label: String {
        guard isActive else { return "" }
        guard count > 0, let current else {
            return isSearching ? String(localized: "Searching…") : String(localized: "No matches")
        }
        let growing = isSearching || isCapped
        let total = growing ? "\(count)+" : "\(count)"
        return String(localized: "\(current + 1) of \(total)")
    }
}
