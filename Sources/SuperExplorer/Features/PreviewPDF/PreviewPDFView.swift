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
/// Nothing opens without that click: not when the document opens, not on hover, not from the keyboard, and not with the click that
/// only brings a background window forward (`acceptsFirstMouse`).
/// A **press by an assistive technology** (VoiceOver activating a link) reaches PDFKit without any event: PDFKit's link element asks
/// `perform(_:)` for the link's action. It gets exactly what the click gets — a web address through the same filter, and only for a
/// link on a page that is on screen — so a VoiceOver user can follow the links a mouse user can, and nothing else.
/// PDFKit's own context menu is cut down to its harmless lines (`PDFPreview.allowedMenuActions`): on text that merely reads like an
/// address PDFKit would offer "Open Link" for any scheme.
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

    /// No menu on a link; elsewhere PDFKit's own menu without the lines that open, launch or send something (`tame`).
    override func menu(for event: NSEvent) -> NSMenu? {
        guard activeAnnotation(atViewPoint: convert(event.locationInWindow, from: nil)) == nil, let menu = super.menu(for: event) else { return nil }
        Self.tame(menu)
        return menu.items.isEmpty ? nil : menu
    }

    /// PDFKit is the delegate of its own menu and may add to it as it opens: what it added is cut down the same way.
    /// (`PDFView` implements this without declaring it, so there is no `super` to call: its own implementation is found at run time.)
    @objc(menuWillOpen:) func tamedMenuWillOpen(_ menu: NSMenu) {
        let selector = #selector(NSMenuDelegate.menuWillOpen(_:))
        if let method = class_getInstanceMethod(PDFView.self, selector) {
            typealias WillOpen = @convention(c) (AnyObject, Selector, NSMenu) -> Void
            unsafeBitCast(method_getImplementation(method), to: WillOpen.self)(self, selector, menu)
        }
        Self.tame(menu)
    }

    /// Keeps the lines `PDFPreview.keptMenuLines` allows (Copy, Look Up, the zoom lines, Next / Previous Page…) and removes the rest:
    /// Open Link, Open With, Quick Look Link, Compose Email, FaceTime and whatever else PDFKit offers for text that reads like an address.
    /// The system adds nothing of its own either (the Services lines for the selected text — "Open URL" opens any scheme).
    static func tame(_ menu: NSMenu) {
        menu.allowsContextMenuPlugIns = false
        let lines = menu.items.map { item in
            item.isSeparatorItem ? PDFPreview.MenuLine.separator : .action(item.hasSubmenu ? nil : item.action.map(NSStringFromSelector))
        }
        let kept = Set(PDFPreview.keptMenuLines(lines))
        for index in menu.items.indices.reversed() where !kept.contains(index) { menu.removeItem(at: index) }
    }

    /// The actions of the lines the menu at this point of the view would have (test state).
    func menuActions(atViewPoint point: NSPoint) -> [String] {
        guard let window,
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
            let menu = menu(for: event)
        else { return [] }
        return menu.items.filter { !$0.isSeparatorItem }.map { $0.action.map(NSStringFromSelector) ?? "" }
    }

    /// The click that only brings a background window forward is never a click on a link (PDFKit would take it as one).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if let event, activeAnnotation(atViewPoint: convert(event.locationInWindow, from: nil)) != nil { return false }
        return super.acceptsFirstMouse(for: event)
    }

    /// A force click on a link would have PDFKit prepare a preview of where it leads (a web page loaded in a popover, a file of this
    /// Mac). A link's target is not on the page to be read, so on a link PDFKit is never asked to prepare one; a force click on plain
    /// text still looks the word up. (The system asks `PDFView` through this undeclared delegate method; see `tamedMenuWillOpen`.)
    @objc(immediateActionRecognizerWillPrepare:) func immediateActionWillPrepare(_ recognizer: NSGestureRecognizer) {
        guard activeAnnotation(atViewPoint: recognizer.location(in: self)) == nil else { return }
        let selector = NSSelectorFromString("immediateActionRecognizerWillPrepare:")
        guard let method = class_getInstanceMethod(PDFView.self, selector) else { return }
        typealias Prepare = @convention(c) (AnyObject, Selector, NSGestureRecognizer) -> Void
        unsafeBitCast(method_getImplementation(method), to: Prepare.self)(self, selector, recognizer)
    }

    /// True while a document is being put into the view: nothing a document asks for at that moment is a user's press.
    private var installingDocument = false

    /// Puts a document into the view (or takes it out). Set the document through this, never through `document` itself.
    ///
    /// **Never override `document`** (or anything else PDFKit reads): PDFKit reads it on queues of its own, for one while it looks for
    /// form fields on a page, and a Swift override is bound to the main actor, so that read ends the app.
    func install(_ newDocument: PDFDocument?) {
        installingDocument = true
        defer { installingDocument = false }
        pressed = nil
        document = newDocument
    }

    /// Is this the address of a link on a page that is on screen right now?
    private func isLinkOnScreen(_ url: URL) -> Bool {
        visiblePages.contains { page in
            page.annotations.contains { Self.isActive($0) && Self.address(of: $0)?.absoluteString == url.absoluteString }
        }
    }

    /// PDFKit calls this to perform an annotation's action (Print, Find, a jump, an address…). A mouse press on a link never gets
    /// here (the view answers it itself, above), and PDFKit performs nothing when a document opens or a page comes into view (measured:
    /// OpenAction of every kind, a page's and an annotation's additional actions). What does get here is a **press by an assistive
    /// technology** — VoiceOver activating a link: PDFKit's accessibility element for the link performs the link's action. That press
    /// is the user's own, so it follows the rule of the click: a web address (`PDFPreview.webLink`) of a link on a page that is on
    /// screen goes to the browser; everything else — and anything asked for while a document is being put in — is refused and counted.
    override func perform(_ action: PDFAction) {
        if !installingDocument, let url = PDFPreview.webLink((action as? PDFActionURL)?.url), isLinkOnScreen(url) {
            onWebLink?(url)
        } else {
            blockedActions += 1
        }
    }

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
