import AppKit
import SuperExplorerCore
import SwiftUI

/// Search this folder and below (Hap's E5.1 / E5.2, Q2.6, Q2.9): the toolbar's native search field, ⌘F, the scope bar, and a results
/// list that takes the pane's place while a search is open.
///
/// - The field is a stock `NSSearchToolbarItem` (id `search`; its `NSSearchField` is `search.field`). Typing opens the pane's search
///   (`PaneState.search`), clearing it, Esc, Back or navigating away closes it. Its magnifier menu holds the three scopes.
/// - `SearchStore` (per window) turns `PaneState.search` into a walk (`SearchEngine`, or Spotlight for "This Mac") and keeps the
///   hits; `SearchResultsViewController` (a `paneOverrides` contribution) draws them, with `SearchScopeBar` as the strip above them.
final class SearchFeature: Feature {
    override class func register(in app: AppRegistry) {
        // the window's search store exists from the first moment (it follows the model, nothing else creates it)
        app.overlays.add(OverlayContribution(id: "search.store", order: 1000) { ctx in SearchStoreHost(context: ctx) })

        app.toolbarItems.add(
            ToolbarItemContribution(
                id: SearchFieldBinder.itemID, order: 20, placement: .trailing, label: String(localized: "Search"),
                make: { ctx in ctx.search.binder.makeItem() },
                refresh: { item, ctx in
                    guard let item = item as? NSSearchToolbarItem else { return }
                    ctx.search.binder.refresh(item)
                }))

        app.paneOverrides.add(
            PaneOverrideContribution(id: "search.results", order: 10, when: { $0.isSearching }, make: { SearchResultsViewController(context: $0) }))

        // "Results by folder" (the artboard's sidebar, Hap's E5.2): the top-level folders that hold hits, with their counts; a click
        // lists only that folder's hits, another click all of them again. There only while the active pane's search has such hits.
        app.sidebarSections.add(
            SidebarSectionContribution(
                id: "search.by-folder", order: 15, title: String(localized: "Results by folder"),
                content: .items { ctx in SearchFeature.resultsByFolder(ctx) }, hidesWhenEmpty: true))

        registerCommands(in: app)

        app.statusItems.add(
            StatusItemContribution(id: "status.search-hint", order: 5, region: .right) { ctx in AnyView(SearchHintView(context: ctx)) })

        app.testState.add(TestStateContribution(id: "search") { SearchProbe.snapshot() })
    }

    private static func registerCommands(in app: AppRegistry) {
        let searching: @MainActor (CommandContext) -> Bool = { $0.pane.isSearching }

        // ⌘F — Finder's shortcut — focuses the toolbar's search field
        app.commands.add(
            Command(
                id: "search.focus", order: 10, title: String(localized: "Find"), keys: KeyChord("cmd+f"), menu: .edit(60, order: 1),
                symbol: "magnifyingglass", run: { $0.window.search.focusField() }))
        // Esc leaves the search and gives the folder back (a field being edited takes Esc itself: `SearchFieldBinder`)
        app.commands.add(
            Command(
                id: "search.cancel", order: 20, title: String(localized: "Stop Searching"), keys: KeyChord("escape"), when: searching,
                run: { $0.window.search.endSearch(in: $0.paneID, focusPane: true) }))

        let scopeTitles: [SearchScope: String] = [
            .subfolders: String(localized: "Search This Folder and Subfolders"),
            .folder: String(localized: "Search This Folder Only"),
            .mac: String(localized: "Search This Mac"),
        ]
        for (index, scope) in SearchScope.allCases.enumerated() {
            app.commands.add(
                Command(
                    id: "search.scope.\(scope.rawValue)", order: 30 + index, title: scopeTitles[scope] ?? "", menu: .edit(60, order: 2 + index),
                    checked: { $0.window.search.scope(for: $0.paneID) == scope },
                    run: { $0.window.search.chooseScope(scope, in: $0.paneID) }))
        }
        app.commands.add(
            Command(
                id: "search.skip-heavy", order: 40, title: String(localized: "Skip node_modules, .git, build in Searches"),
                checked: { $0.window.search.skipHeavyFolders },
                run: { $0.window.search.skipHeavyFolders.toggle() }))

        // a hit lives in some folder below the one that was searched: go there with it selected (Finder's "Show in Enclosing Folder")
        let canReveal: @MainActor (CommandContext) -> Bool = { $0.pane.isSearching && !$0.selection.isEmpty }
        app.commands.add(
            Command(
                id: "search.reveal", order: 50, title: String(localized: "Show in Enclosing Folder"), keys: KeyChord("cmd+r"),
                // ⌘R is Show Original's too (C1): the key router runs the first ENABLED one (this, in results), the menu would stop at this
                // line even while it is dimmed
                extraKeys: [KeyChord("cmd+r")].compactMap { $0 }, menu: .file(10, order: 5),
                when: canReveal, run: { SearchFeature.reveal($0) }))
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "search.ctx.reveal", order: 1, group: 5, title: { _ in String(localized: "Show in Enclosing Folder") },
                when: canReveal, run: { SearchFeature.reveal($0) }))
    }

    /// The rows of "Results by folder" for the active pane (read in the sidebar's body: it follows the hits as they arrive).
    static func resultsByFolder(_ ctx: WindowContext) -> [SidebarItem] {
        let paneID = ctx.model.activePane.id
        guard let session = ctx.search.session(for: paneID), session.scope != .mac, !session.isStale else { return [] }
        let active = session.folderFilter
        return session.folderGroups.map { group in
            let isActive = group.name == active
            // the folder in use is the sidebar's current row; its ✕ (or Esc, or another folder) lists all the hits again
            var item = SidebarItem(
                id: "search.by-folder:\(group.name)", title: group.name, symbol: "folder",
                trailingText: group.count.formatted(), accessibilityID: "search.by-folder:\(group.name)",
                activate: { ctx in
                    guard let session = ctx.search.session(for: paneID) else { return }
                    session.folderFilter = session.folderFilter == group.name ? nil : group.name
                },
                help: String(localized: "Show only the results in \(group.name)"),
                accessory: isActive
                    ? SidebarAccessory(
                        symbol: "xmark.circle.fill", label: String(localized: "Show All Results"), identifier: "search.by-folder.clear",
                        action: { ctx in ctx.search.session(for: paneID)?.folderFilter = nil })
                    : nil)
            item.isCurrent = isActive
            return item
        }
    }

    static func reveal(_ ctx: CommandContext) {
        guard let first = ctx.selection.first else { return }
        let folder = first.url.parentFolder
        let siblings = ctx.selection.map(\.url).filter { $0.parentFolder == folder }
        ctx.model.navigate(ctx.paneID, to: folder, select: siblings)
        ctx.window.search.focusPaneSoon()
    }
}

// MARK: the window's store

/// Draws nothing; exists so the window's `SearchStore` exists (and starts following the model) with the window.
private final class SearchStoreHost: NSViewController {
    private let context: WindowContext

    init(context: WindowContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() { view = PassthroughView() }

    override func viewDidLoad() {
        super.viewDidLoad()
        _ = context.search
    }
}

// MARK: the toolbar field

/// The search field and what it does: typing → `PaneState.search`, the scope menu, Esc / ↓ / Return inside the field, and the
/// field following the model (the text is emptied when the search ended some other way; the placeholder names the folder).
final class SearchFieldBinder: NSObject, NSSearchFieldDelegate, NSMenuDelegate {
    static let itemID = "search"

    private unowned let context: WindowContext
    private(set) weak var item: NSSearchToolbarItem?
    private var field: NSSearchField? { item?.searchField }
    private let scopeMenu = NSMenu(title: String(localized: "Search"))

    init(context: WindowContext) {
        self.context = context
        super.init()
        scopeMenu.delegate = self
        for (index, scope) in SearchScope.allCases.enumerated() {
            let entry = NSMenuItem(title: scope.menuTitle, action: #selector(pickScope(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = index
            entry.identifier = NSUserInterfaceItemIdentifier("search.scope.\(scope.rawValue)")
            scopeMenu.addItem(entry)
        }
        // S2: what the search matches — names, or names and the text inside files (a choice before anything is typed, too)
        scopeMenu.addItem(.separator())
        for (index, match) in SearchMatch.allCases.enumerated() {
            let entry = NSMenuItem(title: Self.matchMenuTitle(match), action: #selector(pickMatch(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = Self.matchTag + index
            entry.identifier = NSUserInterfaceItemIdentifier("search.match.\(match.rawValue)")
            scopeMenu.addItem(entry)
        }
        // the developer default (skip generated folders) is a visible choice before anything is typed, not only in the scope bar
        scopeMenu.addItem(.separator())
        let skip = NSMenuItem(title: String(localized: "Skip node_modules, .git, build"), action: #selector(toggleSkip(_:)), keyEquivalent: "")
        skip.target = self
        skip.tag = Self.skipTag
        skip.identifier = NSUserInterfaceItemIdentifier("search.skip-heavy")
        scopeMenu.addItem(skip)
    }

    /// The magnifier menu's "Skip node_modules, .git, build" item (the scope items are tagged with their index).
    private static let skipTag = 1000
    /// S2's "Search Names Only" / "Search Names and Contents" items: `matchTag` + the match's index.
    private static let matchTag = 2000

    private static func matchMenuTitle(_ match: SearchMatch) -> String {
        match == .name ? String(localized: "Search Names Only") : String(localized: "Search Names and Contents")
    }

    private func matchIndex(of tag: Int) -> SearchMatch? {
        let index = tag - Self.matchTag
        return SearchMatch.allCases.indices.contains(index) ? SearchMatch.allCases[index] : nil
    }

    /// Ticks the scope the search has (and names the folder) and the skip switch. The template is set again when it changed: the
    /// field draws its menu from a copy.
    private func syncMenu(scope: SearchScope, rootName: String?, match: SearchMatch) {
        var changed = false
        for entry in scopeMenu.items where !entry.isSeparatorItem {
            if let entryMatch = matchIndex(of: entry.tag) {
                let state: NSControl.StateValue = entryMatch == match ? .on : .off
                if entry.state != state { entry.state = state; changed = true }
                continue
            }
            if entry.tag == Self.skipTag {
                let state: NSControl.StateValue = context.search.skipHeavyFolders ? .on : .off
                if entry.state != state { entry.state = state; changed = true }
                continue
            }
            guard SearchScope.allCases.indices.contains(entry.tag) else { continue }
            let candidate = SearchScope.allCases[entry.tag]
            let state: NSControl.StateValue = candidate == scope ? .on : .off
            if entry.state != state { entry.state = state; changed = true }
            if let rootName {
                let title = candidate == .subfolders ? SearchLabels.subfoldersSegment(rootName: rootName) : candidate.menuTitle
                if entry.title != title { entry.title = title; changed = true }
            }
        }
        if changed, let field { field.searchMenuTemplate = scopeMenu }
    }

    /// The field's text, for the test state.
    var text: String { field?.stringValue ?? "" }
    var hasKeyboard: Bool { field?.currentEditor() != nil }
    var placeholder: String { field?.placeholderString ?? "" }

    func makeItem() -> NSSearchToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: NSToolbarItem.Identifier(Self.itemID))
        item.label = String(localized: "Search")
        item.paletteLabel = String(localized: "Search")
        item.toolTip = String(localized: "Search this folder and the folders in it (⌘F)")
        // our own field, set up like the one the item makes by itself (it differs in these two)
        let field = ToolbarSearchField()
        field.alignment = .natural
        field.cell?.isScrollable = true
        item.searchField = field
        item.preferredWidthForSearchField = 240
        item.resignsFirstResponderWithCancel = false
        field.delegate = self
        field.target = self
        field.action = #selector(fieldAction(_:))
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.placeholderString = String(localized: "Search")
        field.searchMenuTemplate = scopeMenu
        field.setSearchIdentifier("search.field")
        field.setAccessibilityLabel(String(localized: "Search"))
        (field.cell as? NSSearchFieldCell)?.searchButtonCell?.setAccessibilityLabel(String(localized: "Search scope"))
        (field.cell as? NSSearchFieldCell)?.cancelButtonCell?.setAccessibilityLabel(String(localized: "Clear search"))
        // (`item` is set by `refresh`, which only ever sees the toolbar's own item — the customisation palette asks for copies)
        return item
    }

    // MARK: model → field

    /// Called from the window's chrome observation loop: reads the active pane, so it runs again when that changes.
    func refresh(_ item: NSSearchToolbarItem) {
        self.item = item
        let pane = context.model.activePane
        let store = context.search
        let rootName = PathUtil.folderTitle(pane.path, rootName: String(localized: "Macintosh HD"))
        let scope = pane.search?.scope ?? store.defaultScope
        let placeholder = SearchLabels.placeholder(rootName: rootName, scope: scope)
        let field = item.searchField
        if field.placeholderString != placeholder { field.placeholderString = placeholder }

        // the field shows what the active pane searches for; a search that ended (Esc, Back, navigation) empties it
        let wanted = pane.search?.text ?? ""
        if field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) != wanted.trimmingCharacters(in: .whitespacesAndNewlines) {
            field.stringValue = wanted
        }
        // the scope menu ticks the scope the search has, and names the folder
        syncMenu(scope: scope, rootName: rootName, match: pane.search?.match ?? store.defaultMatch)
    }

    // MARK: field → model

    @objc private func fieldAction(_ sender: NSSearchField) { textChanged() }

    func controlTextDidChange(_ obj: Notification) { textChanged() }

    private func textChanged() {
        guard let field else { return }
        // a terminal cannot be searched: typing in the field means the file pane beside it (TM1)
        var paneID = context.model.activePane.id
        if !field.stringValue.isEmpty, context.model.activePane.listsFolder == false,
            let files = context.model.revealFilePane(near: paneID)
        {
            paneID = files
        }
        let wasSearching = context.model.pane(paneID)?.isSearching == true
        context.search.setQuery(field.stringValue, in: paneID)
        // Emptying the field (⌫ over the last letter) ends the search and the folder's list comes back — and a list takes the
        // keyboard when it appears. The user is still typing here (Finder keeps the field), so the keyboard stays in the field.
        if wasSearching, field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, field.currentEditor() != nil {
            keepKeyboardInField()
        }
    }

    /// Takes the keyboard back for the field while the pane swaps the results for its list (that takes a display pass or two).
    private func keepKeyboardInField() {
        Task { @MainActor [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, let field = self.field, let window = field.window else { return }
                guard field.currentEditor() == nil else { continue }
                // only from the list that just appeared: a click somewhere else meanwhile is the user's choice
                guard window.firstResponder is NSTableView || window.firstResponder is NSCollectionView || window.firstResponder === window
                else { return }
                window.makeFirstResponder(field)
                let end = (field.stringValue as NSString).length
                field.currentEditor()?.selectedRange = NSRange(location: end, length: 0)
            }
        }
    }

    @objc private func pickScope(_ sender: NSMenuItem) {
        guard SearchScope.allCases.indices.contains(sender.tag) else { return }
        context.search.chooseScope(SearchScope.allCases[sender.tag], in: context.model.activePane.id)
    }

    @objc private func pickMatch(_ sender: NSMenuItem) {
        guard let match = matchIndex(of: sender.tag) else { return }
        context.search.setMatch(match, in: context.model.activePane.id)
    }

    @objc private func toggleSkip(_ sender: NSMenuItem) { context.search.skipHeavyFolders.toggle() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let current = context.search.scope(for: context.model.activePane.id)
        let match = context.search.match(for: context.model.activePane.id)
        for entry in menu.items where !entry.isSeparatorItem {
            if let entryMatch = matchIndex(of: entry.tag) {
                entry.state = entryMatch == match ? .on : .off
            } else if entry.tag == Self.skipTag {
                entry.state = context.search.skipHeavyFolders ? .on : .off
            } else if SearchScope.allCases.indices.contains(entry.tag) {
                entry.state = SearchScope.allCases[entry.tag] == current ? .on : .off
            }
        }
    }

    /// Esc, ↓ and Return inside the field.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let paneID = context.model.activePane.id
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc: the search ends and the folder comes back; with nothing searched it just hands the keyboard back
            if let field { field.stringValue = "" }
            context.search.endSearch(in: paneID, focusPane: true)
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertNewline(_:)):
            context.search.focusResults(in: paneID)
            return true
        default:
            return false
        }
    }

    // MARK: ⌘F

    func focus() {
        guard let item, let field = item.searchField as NSSearchField?, let window = field.window ?? context.window else { return }
        item.beginSearchInteraction()
        if field.currentEditor() == nil { window.makeFirstResponder(field) }
        field.currentEditor()?.selectAll(nil)
    }
}

extension SearchScope {
    /// The magnifier menu's wording (the first scope is renamed after the folder while a window shows one).
    var menuTitle: String {
        switch self {
        case .subfolders: String(localized: "This Folder and Subfolders")
        case .folder: String(localized: "This Folder Only")
        case .mac: String(localized: "This Mac")
        }
    }
}

// MARK: store actions the UI uses

extension SearchStore {
    /// The scope a pane searches (or would search) with.
    func scope(for paneID: PaneID) -> SearchScope { context.model.pane(paneID)?.search?.scope ?? defaultScope }

    func chooseScope(_ scope: SearchScope, in paneID: PaneID) { setScope(scope, in: paneID) }

    /// ⌘F.
    func focusField() { binder.focus() }

    /// Closes the pane's search and, when asked, puts the keyboard back in the folder's list.
    func endSearch(in paneID: PaneID, focusPane: Bool) {
        end(paneID: paneID)
        if focusPane { focusPaneSoon() }
    }

    /// The keyboard goes to the results (↓ / Return in the field); the first row is selected when nothing is.
    func focusResults(in paneID: PaneID) {
        if let first = session(for: paneID)?.ordered.first, context.model.pane(paneID)?.selection.isEmpty == true {
            context.model.setSelection(paneID, [first.entry.url])
        }
        focusPaneSoon()
    }

    /// Gives the keyboard to the active pane's content — once the pane has swapped its view (one or two main-actor turns).
    func focusPaneSoon() {
        Task { @MainActor [weak self] in
            for _ in 0..<6 {
                await Task.yield()
                guard let self, let window = context.window else { return }
                (window.contentViewController as? MainSplitViewController)?.focusActivePane()
                if window.firstResponder is NSTableView || window.firstResponder is NSCollectionView { return }
            }
        }
    }
}

// MARK: status bar

/// "Esc clears search and returns to Downloads" (the artboard's status bar), shown on the right while the active pane searches.
private struct SearchHintView: View {
    let context: WindowContext
    var body: some View {
        let pane = context.model.activePane
        if pane.isSearching {
            let name = PathUtil.folderTitle(pane.path, rootName: String(localized: "Macintosh HD"))
            Text("Esc clears search and returns to \(name)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("status.search-hint")
        }
    }
}

// MARK: test driver

/// What the driver's `state` answer says about search (`features.search`).
enum SearchProbe {
    @MainActor static func snapshot() -> [String: Any] {
        guard let ctx = AppServices.shared.windows.focused?.context else { return [:] }
        let store = ctx.search
        let pane = ctx.model.activePane
        var state: [String: Any] = [
            "active": pane.isSearching,
            "query": pane.search?.text ?? "",
            "scope": pane.search?.scope.rawValue ?? NSNull(),
            "defaultScope": store.defaultScope.rawValue,
            "skipHeavy": store.skipHeavyFolders,
            "field": store.binder.text,
            "placeholder": store.binder.placeholder,
            "fieldHasKeyboard": store.binder.hasKeyboard,
            "sessions": store.sessions.count,
        ]
        if let session = store.session(for: pane.id) {
            state["status"] = "\(session.status)"
            state["stale"] = session.isStale
            state["root"] = session.root.path
            state["count"] = session.hits.count
            state["shown"] = session.ordered.count
            state["results"] = session.ordered.prefix(500).map { $0.entry.url.path }
            state["folders"] = session.ordered.prefix(500).map { $0.relativeFolder }
            state["truncated"] = session.summary?.truncated ?? false
            state["foldersScanned"] = session.summary?.foldersScanned ?? 0
            state["header"] = SearchLabels.header(
                total: session.summary?.total ?? session.hits.count, truncated: session.summary?.truncated ?? false, rootName: session.rootName,
                scope: session.scope, filters: session.spec.filters)
            state["folderFilter"] = session.folderFilter ?? NSNull()
            state["sort"] = session.sort.map { "\($0.column.rawValue) \($0.ascending ? "asc" : "desc")" } ?? "relevance"
        }
        return state
    }
}
