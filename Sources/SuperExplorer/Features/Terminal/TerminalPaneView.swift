import AppKit
import SuperExplorerCore
import SwiftTerm

/// The terminal's screen: SwiftTerm draws it; this adds what makes it part of the app — Terminal.app's ⌘ keys, the app's
/// pasteboard, files dropped on it typed as quoted paths, the system's colours and a small right-click menu.
final class TerminalPaneView: TerminalView, RawKeyResponder {
    /// The view got its first real size: the shell can start with the right number of columns.
    var onLayout: (() -> Void)?
    /// What the last drop or paste typed (the test driver).
    private(set) var lastInsertion = ""
    /// How often a paste of a picture was announced to the program (the test driver).
    private(set) var picturePastes = 0
    /// How often ⌘C was handed to the program, which has a selection of its own (the test driver).
    private(set) var programCopies = 0
    /// A line of the right-click menu that splits or closes a shell (TM3).
    var onMenuAction: ((MenuAction) -> Void)?
    /// Is there another shell in this pane to close a split of? (the menu line is only there then)
    var canCloseSplit: (() -> Bool)?

    enum MenuAction { case splitRight, splitDown, closeSplit }

    static let textFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init() {
        var options = TerminalOptions.default
        options.scrollback = 10_000
        super.init(frame: CGRect(x: 0, y: 0, width: 640, height: 400), font: Self.textFont, options: options)
        optionAsMetaKey = false  // ⌥L is "@" on a German keyboard
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel(String(localized: "Terminal"))
        applyColors()
        // the accent colour or the highlight colour was changed in System Settings
        NotificationCenter.default.addObserver(
            self, selector: #selector(applyColors), name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// A click in a window that is not in front goes to the terminal at once, as it does to the file lists beside it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        if bounds.width > 40, bounds.height > 40 { onLayout?() }
    }

    // MARK: drawing (a screen that is not shown is not painted all the time, X28: the rule is Core's `ScreenDrawing`)

    var isShown: Bool { window?.isShown == true }
    private var drawing = ScreenDrawing()
    private var isWaiting = false
    private var showing: [NSKeyValueObservation] = []
    /// How often the screen was painted, and whether it shows what the terminal holds (the test driver).
    private(set) var paintings = 0
    var isPainted: Bool { !drawing.isOwed }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        paint(drawing.changed(isShown: isShown, now: Self.now), changed: invalidRect)
    }

    private func paintWhatIsOwed() { paint(drawing.due(isShown: isShown, now: Self.now), changed: bounds) }

    private func paint(_ answer: ScreenDrawing.Answer?, changed: NSRect) {
        switch answer {
        case nil: break
        case .part: super.setNeedsDisplay(changed)
        case .all: super.setNeedsDisplay(bounds)
        case .later(let seconds):
            guard !isWaiting else { return }
            isWaiting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.isWaiting = false
                self?.paintWhatIsOwed()  // (it may have to wait on: the screen was painted, and changed again, in the meantime)
            }
        }
    }

    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set { if newValue { setNeedsDisplay(bounds) } else { super.needsDisplay = false } }
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        paintings += 1
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        showing = window?.observeShown { [weak self] in self?.paintWhatIsOwed() } ?? []
        paintWhatIsOwed()
    }

    // MARK: colours (the system's text and background; the 16 ANSI colours are Core's)

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    @objc func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            func concrete(_ color: NSColor) -> NSColor { color.usingColorSpace(.sRGB) ?? color }
            nativeBackgroundColor = concrete(.textBackgroundColor)
            nativeForegroundColor = concrete(.textColor)
            caretColor = concrete(.controlAccentColor)
            selectedTextBackgroundColor = concrete(.selectedTextBackgroundColor)
            selectedTextForegroundColor = concrete(.selectedTextColor)
            installColors(
                (dark ? TerminalPalette.dark : TerminalPalette.light).map { hex in
                    Color(red8: UInt16((hex >> 16) & 0xFF), green8: UInt16((hex >> 8) & 0xFF), blue8: UInt16(hex & 0xFF))
                })
        }
    }

    // MARK: keys

    func takeKey(_ event: NSEvent) -> Bool {
        let key: TerminalKeys.Key
        switch event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
        case NSLeftArrowFunctionKey: key = .left
        case NSRightArrowFunctionKey: key = .right
        case NSDeleteFunctionKey: key = .forwardDelete
        case 0x7F, 0x08: key = .delete
        case .some(let value): key = .character(String(UnicodeScalar(value).map(Character.init) ?? " ").lowercased())
        case nil: key = .other
        }
        let flags = event.modifierFlags
        if TerminalCopy.controlC(
            key, command: flags.contains(.command), option: flags.contains(.option), control: flags.contains(.control),
            shift: flags.contains(.shift), hasSelection: selectedText != nil)
        {
            copy(self)
            selectNone()
            return true
        }
        switch TerminalKeys.action(
            key, command: flags.contains(.command), option: flags.contains(.option), control: flags.contains(.control),
            shift: flags.contains(.shift))
        {
        case .send(let text):
            send(txt: text)
            return true
        case .clear:
            clearScreen()
            return true
        case nil:
            return false
        }
    }

    /// ⌘K: the history and the screen go, the line being typed stays at the top (Terminal.app). A full-screen program's screen
    /// is its own.
    @objc func clearScreen() {
        let terminal = getTerminal()
        guard !terminal.isCurrentBufferAlternate else { return }
        let row = terminal.getCursorLocation().y
        if row > 0 { feed(text: "\u{1B}[\(row)S\u{1B}[\(row)A") }
        clearScrollback()
        needsDisplay = true
    }

    // MARK: copy and paste (the app's pasteboard: a test never touches the developer's clipboard)

    private var selectedText: String? { getSelection().flatMap { $0.isEmpty ? nil : $0 } }

    /// Asked at every look at the Edit menu, so it does not read the selected text.
    private var copyAnswer: TerminalCopy.Answer {
        let terminal = getTerminal()
        return TerminalCopy.command(
            hasSelection: selectionActive, programHasMouse: terminal.mouseMode != .off,
            programReadsKeys: terminal.keyboardEnhancementFlags.contains(.disambiguate))
    }

    /// The shell's output. What the user has selected stays selected while a program goes on printing, so ⌘C still finds it (TM11);
    /// SwiftTerm lets go of it at every output unless its mouse reporting is off. A selection is a place, not a text: when
    /// something else stands there now (overwritten, another screen, a full history moved up) it goes. A program that has the
    /// mouse selects by itself: there an old selection of ours must not get in the way of its own.
    func show(_ bytes: [UInt8]) {
        guard selectionActive, getTerminal().mouseMode == .off, let selected = selectedText else { return feed(byteArray: bytes[...]) }
        allowMouseReporting = false
        feed(byteArray: bytes[...])
        allowMouseReporting = true
        if selectedText != selected { selectNone() }
    }

    /// The only way anything gets from here onto the clipboard: selecting does not copy (TM10).
    override func copy(_ sender: Any) {
        switch copyAnswer {
        case .selection:
            guard let text = selectedText else { return }
            let pasteboard = ClipboardState.shared.pasteboard
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        case .program:
            programCopies += 1
            send(txt: TerminalCopy.programKey)
        case .nothing: break
        }
    }

    override func paste(_ sender: Any) {
        let pasteboard = ClipboardState.shared.pasteboard
        let files = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
        if let text = TerminalText.pasted(files: files, string: pasteboard.string(forType: .string)), !text.isEmpty {
            insert(text)
        } else if NSImage.canInit(with: pasteboard), let marks = TerminalText.picturePaste(bracketed: getTerminal().bracketedPasteMode) {
            // only a picture is there: the program hears "a paste" and takes the picture from the clipboard itself
            picturePastes += 1
            send(txt: marks)
        }
    }

    /// Put `text` on the command line, as a paste.
    func insert(_ text: String) {
        lastInsertion = text
        send(txt: TerminalText.paste(text, bracketed: getTerminal().bracketedPasteMode))
    }

    /// ⌘Z typed into a terminal must not undo a file operation behind it.
    @objc func undo(_ sender: Any?) {}
    @objc func redo(_ sender: Any?) {}

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)), #selector(redo(_:)): return false
        case #selector(clearScreen): return true
        case #selector(copy(_:)): return copyAnswer != .nothing
        default: return super.validateUserInterfaceItem(item)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Copy"), action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Paste"), action: #selector(paste(_:)), keyEquivalent: "")
        menu.addItem(withTitle: String(localized: "Select All"), action: #selector(selectAll(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Clear"), action: #selector(clearScreen), keyEquivalent: "")
        menu.addItem(.separator())
        // the same lines as View ▸ Terminal Splits, with the same keys (a menu line shows the key it is run by)
        let splits: [(String, String, Selector)] = [
            (String(localized: "Split Terminal Right"), "terminal.split-right", #selector(menuSplitRight)),
            (String(localized: "Split Terminal Down"), "terminal.split-down", #selector(menuSplitDown)),
        ]
        for (title, command, action) in splits { menu.addItem(withTitle: title, action: action, keyEquivalent: "").setCommandKey(command) }
        if canCloseSplit?() == true {
            menu.addItem(withTitle: String(localized: "Close Terminal Split"), action: #selector(menuCloseSplit), keyEquivalent: "")
                .setCommandKey("terminal.close-split")
        }
        for item in menu.items { item.target = self }
        // a right-click is in this shell: the keys and the split go to it
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        return menu
    }

    @objc private func menuSplitRight() { onMenuAction?(.splitRight) }
    @objc private func menuSplitDown() { onMenuAction?(.splitDown) }
    @objc private func menuCloseSplit() { onMenuAction?(.closeSplit) }

    // MARK: files dropped on it

    private func droppedPaths(_ info: any NSDraggingInfo) -> [String] {
        (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).map(\.path)
    }

    /// Nothing is moved or copied: the paths are typed. "Copy" shows the plus badge and never makes a source delete anything.
    private func operation(_ info: any NSDraggingInfo) -> NSDragOperation {
        guard !droppedPaths(info).isEmpty else { return [] }
        let allowed = info.draggingSourceOperationMask
        return allowed.contains(.copy) ? .copy : allowed.contains(.generic) ? .generic : []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let paths = droppedPaths(sender)
        guard !paths.isEmpty else { return false }
        window?.makeFirstResponder(self)  // the pane the files landed in is the one you are in
        insert(TerminalText.paths(paths))
        return true
    }
}

private extension NSMenuItem {
    /// Show the key the command of this id is run by (the menu bar's line has it; so does the right-click menu's).
    @discardableResult
    func setCommandKey(_ commandID: String) -> NSMenuItem {
        if let keys = AppRegistry.shared.commands.items.first(where: { $0.id == commandID })?.keys {
            keyEquivalent = keys.key
            keyEquivalentModifierMask = keys.modifiers
        }
        return self
    }
}
