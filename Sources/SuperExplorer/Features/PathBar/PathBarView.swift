import AppKit
import SuperExplorerCore

/// The address bar in the toolbar (the artboards' "Macintosh HD › Users › valon · ⌘L to type a path"): a stock `NSPathControl`
/// in the standard style with the disk's symbol, the folder you are in set in bold, and a hint about ⌘L. It follows the active
/// pane's folder. Its toolbar item is an `AddressBarItemView`: the capsule around the bar, and the gap that starts it under the tabs.
final class PathBarView: NSView, NSTextFieldDelegate {
    /// 36 pt, the height of Finder's toolbar buttons. It is also what makes every OTHER button of the toolbar that tall: in the
    /// `.expanded` style AppKit stretches the bordered items to the tallest item of the row (28 pt here gave 28-pt capsules, X21).
    static let height: CGFloat = 36
    static let itemID = "pathbar"
    /// From this window width on, the search field keeps `searchWidth` beside the bar; below it the toolbar folds search to a button.
    private static let wideWindow: CGFloat = 1900
    private static let searchWidth: CGFloat = 300
    private var searchRoom: NSLayoutConstraint?
    private var resizeObserver: NSObjectProtocol?
    /// The room the bar keeps for itself; in a tighter window the search field folds to its button, then the split buttons go.
    static let minimumWidth: CGFloat = 140
    /// Below this width the "⌘L to type a path" hint makes way for the crumbs.
    private static let hintMinimumWidth: CGFloat = 380
    private let hint = NSTextField(labelWithString: String(localized: "⌘L to type a path"))
    /// The crumbs end at the hint, or — where the hint does not show — at the bar's edge.
    private var crumbsEndAtHint: NSLayoutConstraint?
    private var crumbsEndAtEdge: NSLayoutConstraint?

    private let context: WindowContext
    private let control = PathBarControl()
    /// Drops on a crumb and spring-loading (D1's `PathBarDrop`, the control's delegate — which the control holds weakly).
    private var dropAdapter: PathBarDrop?
    private var loop: ObservationLoop?
    private(set) var shownURL: URL?

    // typing a path in place (⌘L, a click on the bar's empty space): a field over the crumbs, suggestions in a dropdown above it
    private let field = NSTextField()
    private let model: PathEntryModel
    private let dropdown: PathSuggestionDropdown
    private var errorMessage: String?
    private(set) var isEditing = false

    init(context: WindowContext) {
        self.context = context
        let services = context.services
        dropdown = PathSuggestionDropdown(icons: services.icons)
        model = PathEntryModel(
            home: services.environment.home, suggestDelayMilliseconds: services.environment.suggestDelayMilliseconds,
            currentFolder: { [weak context] in context?.model.activePane.path ?? services.environment.home })
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("pathbar")
        setAccessibilityLabel(String(localized: "Path bar"))

        control.pathStyle = .standard
        control.isEditable = false
        control.focusRingType = .none
        control.font = .systemFont(ofSize: NSFont.systemFontSize)
        control.backgroundColor = .clear
        control.lineBreakMode = .byTruncatingMiddle
        control.target = self
        control.action = #selector(crumbClicked(_:))
        control.menuForCrumb = { [weak self] url in self.map { FolderMenuBuilder.menu(for: url, in: $0.context) } }
        control.setAccessibilityIdentifier("pathbar.control")
        control.setAccessibilityLabel(String(localized: "Path"))

        control.onEmptyClick = { [weak self] in self?.beginEditing() }
        // a crumb is a drop target: dropping there moves / copies into its folder, resting there opens it (D1)
        dropAdapter = PathBarDrop.install(on: control, window: context)
        control.dropAdapter = dropAdapter

        field.isHidden = true
        field.bezelStyle = .roundedBezel
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.delegate = self
        field.placeholderString = String(localized: "~/Documents")
        GoToFolderViewController.identify(field, "pathbar.field", label: String(localized: "Folder path"))

        control.translatesAutoresizingMaskIntoConstraints = false
        field.translatesAutoresizingMaskIntoConstraints = false
        // the bar gives way: a long path must never decide the bar's width. A toolbar measures an item by what its view cannot be
        // squeezed below, and pushes OTHER items out when that does not fit — so the crumbs and the field resist below the fitting
        // size's own priority (the control then shortens its middle crumbs to "…", the field scrolls)
        let squeezable = NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.fittingSizeCompression.rawValue - 1)
        control.setContentCompressionResistancePriority(squeezable, for: .horizontal)
        field.setContentCompressionResistancePriority(squeezable, for: .horizontal)
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.setContentCompressionResistancePriority(squeezable, for: .horizontal)
        GoToFolderViewController.identify(hint, "pathbar.hint", label: String(localized: "Path hint"))
        addSubview(control)
        addSubview(field)
        addSubview(hint)
        // a minimum and a generous maximum and no preferred width: the toolbar stretches such an item over what is left
        setContentHuggingPriority(.init(1), for: .horizontal)
        crumbsEndAtHint = control.trailingAnchor.constraint(equalTo: hint.leadingAnchor, constant: -8)
        crumbsEndAtEdge = control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)
        crumbsEndAtEdge?.isActive = true
        NSLayoutConstraint.activate([
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumWidth),
            widthAnchor.constraint(lessThanOrEqualToConstant: 4000),
            heightAnchor.constraint(equalToConstant: Self.height),
            control.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
            control.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        model.liveText = { [weak self] in self?.liveText ?? "" }
        model.setText = { [weak self] text in self?.write(text) }
        model.onListChange = { [weak self] in self?.showSuggestions() }
        model.onError = { [weak self] message in
            self?.errorMessage = message
            self?.showSuggestions()
        }
        model.onResolved = { [weak self] result in self?.resolved(result) }
        dropdown.list.onPick = { [weak model] folder in model?.pick(folder) }

        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Show the active pane's folder.
    private func update() {
        let pane = context.model.activePane
        let path = pane.path
        let map = pane.isSuperDrop
        if path != shownURL || map != showsSuperDrop {
            shownURL = path
            showsSuperDrop = map
            if map { showSuperDropCrumb() } else { showCrumbs(of: path) }
        }
    }

    /// The Super Drop map (NB1) is no folder: its bar says "Super Drop", with the tab's own symbol, and goes nowhere when clicked.
    private var showsSuperDrop = false
    private func showSuperDropCrumb() {
        guard let cell = control.cell as? NSPathCell else { return }
        let component = NSPathComponentCell()
        component.image = NSImage(systemSymbolName: SuperDropFeature.symbol, accessibilityDescription: nil)
        component.attributedStringValue = NSAttributedString(
            string: String(localized: "Super Drop"),
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold), .foregroundColor: NSColor.labelColor])
        cell.pathComponentCells = [component]
        control.needsDisplay = true
        needsLayout = true
    }

    /// The whole path from the disk down, as the artboard draws it: the disk's symbol only, the folder you are in bold, the ones
    /// above it in the secondary colour. We fill the crumbs ourselves: given just the folder, `NSPathControl` starts a path
    /// inside your home at your home, leaving out "Macintosh HD › Users".
    private func showCrumbs(of folder: URL) {
        guard let cell = control.cell as? NSPathCell else { return }
        let crumbs = Crumbs.folders(of: folder, rootName: FileManager.default.displayName(atPath: "/"))
        cell.pathComponentCells = crumbs.enumerated().map { index, crumb in
            let current = index == crumbs.count - 1
            let component = NSPathComponentCell()
            component.url = crumb.url
            component.image = index == 0 ? NSImage(systemSymbolName: "internaldrive", accessibilityDescription: nil) : nil
            component.attributedStringValue = NSAttributedString(
                string: index == 0 ? crumb.label : FileManager.default.displayName(atPath: crumb.url.path),
                attributes: [
                    .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: current ? .semibold : .regular),
                    .foregroundColor: current ? NSColor.labelColor : NSColor.secondaryLabelColor,
                ])
            return component
        }
        control.needsDisplay = true
        needsLayout = true
    }

    /// The hint stands at the right of a bar that is wide enough for it and the crumbs.
    override func layout() {
        let shows = !isEditing && bounds.width >= Self.hintMinimumWidth
        hint.isHidden = !shows
        if crumbsEndAtHint?.isActive != shows {
            // one off before the other on: both at once would ask the crumbs to end in two places
            (shows ? crumbsEndAtEdge : crumbsEndAtHint)?.isActive = false
            (shows ? crumbsEndAtHint : crumbsEndAtEdge)?.isActive = true
        }
        super.layout()
    }

    /// ⌘L. Shows the bar if it was hidden, and types in it. A bar that was just shown gets its place in the toolbar a turn or two
    /// later (starting before that, the field loses the keyboard again as it is moved in), so then it waits for it.
    static func edit(in command: CommandContext) {
        let context = command.window
        let wasVisible = PathBarSettings.shared.isVisible
        PathBarSettings.shared.setVisible(true)
        guard let item = context.window?.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == itemID }),
            let bar = (item.view as? AddressBarItemView)?.bar
        else { return GoToFolder.present(in: command) }
        refresh(item, context: context)
        if wasVisible, bar.window != nil { return bar.beginEditing() }
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(25))
                if bar.window != nil, bar.bounds.width > 0, !bar.isHiddenOrHasHiddenAncestor { return bar.beginEditing() }
            }
            GoToFolder.present(in: command)  // no room in the toolbar for it (a very narrow window)
        }
    }

    /// A click beside the crumbs — the bar's margins, the hint — types a path, like one on the crumbs' empty part.
    override func mouseDown(with event: NSEvent) { beginEditing() }

    // MARK: sharing the toolbar

    /// The bar stretches over everything the toolbar has left, which would fold the search field even in a huge window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        guard let window else { return }
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.shareWithSearch() }
        }
        DispatchQueue.main.async { [weak self] in self?.shareWithSearch() }  // the other items are there a turn later
    }

    private func shareWithSearch() {
        guard let window, let search = window.toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first else { return }
        if searchRoom?.firstItem !== search.searchField {
            searchRoom?.isActive = false
            searchRoom = search.searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.searchWidth)
        }
        searchRoom?.isActive = window.frame.width >= Self.wideWindow
    }

    // MARK: the toolbar item

    static func makeToolbarItem(context: WindowContext) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(itemID))
        item.label = String(localized: "Path Bar")
        item.paletteLabel = item.label
        item.view = AddressBarItemView(bar: PathBarView(context: context))
        item.isBordered = false  // the item view has the bar's capsule: it leaves out the gap before it (TB3)
        item.minSize = NSSize(width: minimumWidth, height: height)
        item.maxSize = NSSize(width: 4000, height: height)
        return item
    }

    /// View ▸ Show Path Bar: the bar, or a flexible space where it was (the folder's name is on the tab, TB1).
    static func refresh(_ item: NSToolbarItem, context: WindowContext) {
        let visible = PathBarSettings.shared.isVisible
        if item.isHidden == visible {
            item.isHidden = !visible
            context.controller?.tabStrip?.needsLayout = true  // the tabs line up with the bar only while there is one (TB3)
            if !visible { (item.view as? AddressBarItemView)?.bar.endEditing(focusList: true) }
        }
        item.toolbar?.items.first { $0.itemIdentifier == .flexibleSpace }?.isHidden = visible
    }

    // MARK: typing a path in place

    private var liveText: String { field.currentEditor()?.string ?? field.stringValue }

    /// ⌘L / a click on the empty part of the bar: the crumbs give way to a field holding the whole path, selected, so typing or
    /// pasting replaces it. Enter goes exactly where it says; Esc gives the crumbs back.
    func beginEditing() {
        guard let window else { return }
        if !isEditing {
            isEditing = true
            control.isHidden = true
            hint.isHidden = true
            field.isHidden = false
            field.stringValue = PathInput.completion(for: context.model.activePane.path)
            model.reset()
        }
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Give the crumbs back. `focusList`: the keyboard goes back to the pane (Esc, Enter), not to wherever the user clicked.
    func endEditing(focusList: Bool) {
        guard isEditing else { return }
        isEditing = false
        model.cancel()
        errorMessage = nil
        dropdown.hide()
        field.isHidden = true
        control.isHidden = false
        needsLayout = true  // the hint comes back
        if focusList, let window {
            (window.contentViewController as? MainSplitViewController)?.focusActivePane()
        }
    }

    private func write(_ text: String) {
        field.stringValue = text
        if let editor = field.currentEditor() { editor.selectedRange = NSRange(location: (text as NSString).length, length: 0) }
    }

    private func resolved(_ result: PathInput.Resolution) {
        let model = context.model
        let pane = model.activePane.id
        endEditing(focusList: true)
        switch result {
        case .folder(let url): model.navigate(pane, to: url)
        case .file(let dir, let file): model.navigate(pane, to: dir, select: [file])
        case .failure: break
        }
    }

    private func showSuggestions() {
        guard isEditing, let window else { return dropdown.hide() }
        dropdown.list.show(model.list, highlight: model.highlight)
        dropdown.update(below: field, message: errorMessage, in: window)
    }

    func controlTextDidChange(_ obj: Notification) { model.textChanged() }

    /// Leaving the field any other way (a click elsewhere) cancels, as Esc does; the keyboard stays where the user put it.
    func controlTextDidEndEditing(_ obj: Notification) { endEditing(focusList: false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let text = textView.string
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            model.enter(text: text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            endEditing(focusList: true)
            return true
        case #selector(NSResponder.moveDown(_:)):
            return model.arrow(1, text: text)
        case #selector(NSResponder.moveUp(_:)):
            return model.arrow(-1, text: text)
        case #selector(NSResponder.insertTab(_:)):
            _ = model.tab(text: text)
            return true  // Tab completes or does nothing; it never leaves the field and loses the path
        case #selector(NSResponder.moveRight(_:)):
            let atEnd = textView.selectedRange.length == 0 && textView.selectedRange.location == (text as NSString).length
            return model.rightArrow(text: text, caretAtEnd: atEnd)
        default:
            return false
        }
    }

    // MARK: crumbs

    /// The control that draws the crumbs (the test driver reads where each one is: `features.dragdrop.pathControl`).
    var crumbControl: NSPathControl { control }

    /// The titles of the crumbs, root first.
    var crumbTitles: [String] { control.pathItems.map { $0.title } }

    /// The folder a crumb stands for.
    func url(forCrumb index: Int) -> URL? {
        guard control.pathItems.indices.contains(index) else { return nil }
        return control.pathItems[index].url
    }

    @objc private func crumbClicked(_ sender: NSPathControl) {
        guard let url = sender.clickedPathItem?.url else { return }
        context.model.navigate(context.model.activePane.id, to: url)
    }

    // MARK: the folder menu (right-click)

    /// The lines a crumb's menu has (the test driver's `state`).
    func menuTitles(forCrumb index: Int) -> [String] {
        guard let url = url(forCrumb: index) else { return [] }
        return FolderMenuBuilder.menu(for: url, in: context).items.map(\.title)
    }

    // MARK: finding it

    /// The path bar of a window: it lives in the toolbar.
    static func find(in window: NSWindow) -> PathBarView? {
        AddressBarItemView.find(in: window)?.bar
    }
}

/// A stock `NSPathControl` whose right-click menu is the folder menu of the crumb under the pointer (Open, Copy Path…). The crumb
/// is found by hit-testing the control's own cell, the way a click is.
final class PathBarControl: NSPathControl {
    var menuForCrumb: ((URL) -> NSMenu?)?
    /// A click on the empty part of the bar, or on the name of the folder you are already in: it starts typing a path.
    var onEmptyClick: (() -> Void)?
    /// The crumbs' drop adapter (owned by the bar): told when a drag leaves, so a spring-loading countdown ends at once.
    weak var dropAdapter: PathBarDrop?

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        dropAdapter?.draggingExited()
    }

    override func mouseDown(with event: NSEvent) {
        let hit = crumb(at: convert(event.locationInWindow, from: nil))
        if hit == nil || hit?.url == pathItems.last?.url, let onEmptyClick {
            onEmptyClick()
            return
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        if let url = crumb(at: point)?.url, let menu = menuForCrumb?(url) { return menu }
        return super.menu(for: event)
    }

    /// The crumb at a point of the control (nil between crumbs).
    func crumb(at point: NSPoint) -> NSPathControlItem? {
        guard let cell = cell as? NSPathCell else { return nil }
        let hit = cell.pathComponentCell(at: point, withFrame: bounds, in: self)
        return hit.flatMap { component in pathItems.first { $0.title == component.stringValue && $0.url == component.url } }
    }
}
