import AppKit
import PDFKit
import SuperExplorerCore

/// "Find in PDF" for one document. PDFKit does the searching on a thread of its own (`beginFindString`) and reports each match as it
/// is found, so the main thread only collects selections; `PDFFindState` (Core) decides what the counter says and where "next" goes.
/// A new query, an empty field and a new document all cancel the search that is running (`cancelFindString`), and the owner cancels
/// when the document goes away — a search never outlives the PDF it was reading.
final class PDFFinder: NSObject, PDFDocumentDelegate {
    private(set) var state = PDFFindState()
    /// The matches found so far, in the order PDFKit found them (page order).
    private(set) var matches: [PDFSelection] = []
    /// Called after every change of `state` / `matches`.
    var onChange: (() -> Void)?
    private weak var document: PDFDocument?

    /// Look for `query` in `document` (an empty one just clears).
    func search(_ query: String, in document: PDFDocument) {
        cancel(notify: false)
        state.start(query)
        guard state.isActive else {
            onChange?()
            return
        }
        self.document = document
        document.delegate = self
        document.beginFindString(PDFFindState.normalized(query), withOptions: .caseInsensitive)
        onChange?()
    }

    /// Stop whatever is running and forget the query and its matches.
    func cancel(notify: Bool = true) {
        if let document, document.isFinding { document.cancelFindString() }
        document = nil
        matches = []
        state.clear()
        if notify { onChange?() }
    }

    /// The match the counter is on, after moving one forward (wrapping round); `nil` when there is none.
    func next() -> PDFSelection? {
        guard let index = state.next() else { return nil }
        onChange?()
        return matches[index]
    }

    func previous() -> PDFSelection? {
        guard let index = state.previous() else { return nil }
        onChange?()
        return matches[index]
    }

    var current: PDFSelection? { state.current.flatMap { matches.indices.contains($0) ? matches[$0] : nil } }

    // MARK: PDFDocumentDelegate (PDFKit calls these on the main thread while it searches on its own)

    func didMatchString(_ instance: PDFSelection) {
        guard state.found() else {
            document?.cancelFindString()  // past the cap: stop reading
            onChange?()
            return
        }
        instance.color = .findHighlightColor
        matches.append(instance)
        onChange?()
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        // the end of a search that was cancelled for a new one arrives after the new one began: that one is still reading
        guard document?.isFinding != true else { return }
        state.finish()
        onChange?()
    }
}
