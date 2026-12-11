import AppKit
import PDFKit

/// The `PDFView` of the preview pane. A PDF is shown here, never run: PDFKit has no JavaScript, and this view also refuses to act on what a
/// document asks of it — a click on a link (an address, a jump to another page, a named action such as Print) does nothing, and so does an
/// action PDFKit is asked to perform for an annotation. Hap's rule (E4.8): the preview pane shows a document, it does not follow it; "Open"
/// is one button away for anyone who wants the real thing.
/// It also gives Page Up / Page Down the meaning "previous / next page" (PDFKit would scroll by a screenful, which in a narrow pane is
/// about two pages).
final class PreviewPDFView: PDFView {
    /// Clicks and actions that were swallowed (test state; also what a hostile PDF's link adds up to).
    private(set) var blockedActions = 0
    /// Page Up (−1) / Page Down (+1) were pressed while the view has the keyboard.
    var onPageKey: ((Int) -> Void)?

    // MARK: links and actions

    /// Does an annotation sit at this point of the view that would DO something when clicked (a link, a jump, an action)?
    private func actionAnnotation(atViewPoint point: NSPoint) -> Bool {
        guard document != nil, let page = page(for: point, nearest: false), let annotation = page.annotation(at: convert(point, to: page)) else {
            return false
        }
        return Self.isActive(annotation)
    }

    static func isActive(_ annotation: PDFAnnotation) -> Bool {
        annotation.action != nil || annotation.destination != nil || annotation.url != nil
            || annotation.type == "Link" || annotation.type == "/Link"
    }

    /// A press on a link never reaches PDFKit's own document view: the view answers it itself and does nothing.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, hit !== self, actionAnnotation(atViewPoint: convert(point, from: superview)) else { return hit }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        blockedActions += 1
        window?.makeFirstResponder(self)
    }

    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}

    /// No "Open Link" / "Copy Link" menu on a link.
    override func menu(for event: NSEvent) -> NSMenu? {
        actionAnnotation(atViewPoint: convert(event.locationInWindow, from: nil)) ? nil : super.menu(for: event)
    }

    /// PDFKit calls this for an annotation's action (Print, Find, a jump…); the preview performs none.
    override func perform(_ action: PDFAction) { blockedActions += 1 }

    // MARK: keys

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, let key = event.specialKey, key == .pageDown || key == .pageUp {
            onPageKey?(key == .pageDown ? 1 : -1)
        } else {
            super.keyDown(with: event)
        }
    }
}
