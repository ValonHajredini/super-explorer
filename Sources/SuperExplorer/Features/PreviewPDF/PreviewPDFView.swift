import AppKit
import PDFKit
import SuperExplorerCore

/// The `PDFView` of the preview pane. A PDF is shown here, never run and never followed: PDFKit has no JavaScript, and this view refuses
/// what a document asks of it. A press on a link never reaches PDFKit — the view answers it itself:
/// - a **click** (press and release in one place, on the same link) on a link to a **web address** (`PDFPreview.webLink`: http / https
///   with a host and nothing hidden before it) hands that address to `onWebLink` — the controller passes it to the default browser;
/// - every other link does nothing and is counted in `blockedActions`: a `file:` address, `javascript:`, an app's own scheme, a jump to
///   another page or another file, a Launch or a named action (Print…), and so does any action PDFKit is asked to perform for an
///   annotation (`perform(_:)`).
/// Nothing opens without that click: not when the document opens, not on hover, not from the keyboard.
/// It also gives Page Up / Page Down the meaning "previous / next page" (PDFKit would scroll by a screenful, which in a narrow pane is
/// about two pages).
final class PreviewPDFView: PDFView {
    /// Links and actions that were refused (test state; also what a hostile PDF's link adds up to).
    private(set) var blockedActions = 0
    /// Page Up (−1) / Page Down (+1) were pressed while the view has the keyboard.
    var onPageKey: ((Int) -> Void)?
    /// The user clicked a link to this web address.
    var onWebLink: ((URL) -> Void)?

    /// The link under a press that is still down, and where the press was (view coordinates).
    private var pressed: (annotation: PDFAnnotation, point: NSPoint)?

    // MARK: links and actions

    /// The annotation at this point of the view that would DO something when clicked (a link, a jump, an action), if there is one.
    private func activeAnnotation(atViewPoint point: NSPoint) -> PDFAnnotation? {
        guard document != nil, let page = page(for: point, nearest: false), let annotation = page.annotation(at: convert(point, to: page)),
            Self.isActive(annotation)
        else { return nil }
        return annotation
    }

    static func isActive(_ annotation: PDFAnnotation) -> Bool {
        annotation.action != nil || annotation.destination != nil || annotation.url != nil
            || annotation.type == "Link" || annotation.type == "/Link"
    }

    /// The address a link annotation points at (PDFKit gives it as the annotation's own `url` or as its URL action).
    static func address(of annotation: PDFAnnotation) -> URL? {
        annotation.url ?? (annotation.action as? PDFActionURL)?.url
    }

    private static func isPress(_ event: NSEvent?) -> Bool {
        switch event?.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: true
        default: false
        }
    }

    /// A press on a link never reaches PDFKit's own document view: the view takes it itself. Only presses are taken — a scroll or a
    /// pinch with the pointer over a link still goes where it always went (a page that is one big link must still scroll).
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, hit !== self, Self.isPress(NSApp.currentEvent), activeAnnotation(atViewPoint: convert(point, from: superview)) != nil
        else { return hit }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let annotation = activeAnnotation(atViewPoint: point) else {
            pressed = nil
            super.mouseDown(with: event)
            return
        }
        pressed = (annotation, point)
        window?.makeFirstResponder(self)
    }

    override func mouseDragged(with event: NSEvent) {
        if pressed == nil { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let pressed else {
            super.mouseUp(with: event)
            return
        }
        self.pressed = nil
        let point = convert(event.locationInWindow, from: nil)
        // a click is a press and a release in one place, on the same link; anything else (a drag across it) is not one
        guard PDFPreview.isClick(downX: pressed.point.x, downY: pressed.point.y, upX: point.x, upY: point.y),
            activeAnnotation(atViewPoint: point) === pressed.annotation
        else { return }
        if let url = PDFPreview.webLink(Self.address(of: pressed.annotation)) {
            onWebLink?(url)
        } else {
            blockedActions += 1
        }
    }

    /// The secondary and the other buttons do nothing on a link (and there is no "Open Link" / "Copy Link" menu on one).
    override func rightMouseDown(with event: NSEvent) {
        if activeAnnotation(atViewPoint: convert(event.locationInWindow, from: nil)) == nil { super.rightMouseDown(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if activeAnnotation(atViewPoint: convert(event.locationInWindow, from: nil)) == nil { super.otherMouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        activeAnnotation(atViewPoint: convert(event.locationInWindow, from: nil)) == nil ? super.menu(for: event) : nil
    }

    /// PDFKit calls this for an annotation's action (Print, Find, a jump, an address…); the preview performs none. The one way an
    /// address opens is the click above.
    override func perform(_ action: PDFAction) { blockedActions += 1 }

    /// A request PDFKit made of the delegate for the document (a link it handled itself, Print, Find, Go to Page, another PDF) was refused.
    func refused() { blockedActions += 1 }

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
