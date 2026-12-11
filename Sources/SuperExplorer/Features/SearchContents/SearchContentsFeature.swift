import AppKit
import SuperExplorerCore

/// S2 — search inside files, and filter the results (Hap's E5.3 / E5.4, Finder's search criteria).
///
/// Everything here plugs into S1's search through its seams — nothing in `Features/Search` knows this feature by name:
/// - `SearchScopeBar.accessories`: the **Name / Name and contents** segmented control and the **Add Filter** button on the scope row;
/// - `SearchScopeBar.panels`: the filter rows under it (**Kind**, **Date Modified**, **Size** — one row each, AND-combined);
/// - `SearchSpec.match` / `.filters` (Core): what the walk looks for; `SearchStore` turns them into a `SearchRequest`, and a change
///   of either searches again at once (old results stay on screen until the first batch of the new walk);
/// - `SearchHit.note` (the snippet of text around the match) is drawn as the second line of the Name cell by `MarkedTextCellView`.
///
/// The rules — which files a contents search reads (never a binary, a package, a symlink, an iCloud placeholder or a file over 8 MB),
/// how it decodes them (UTF-8, UTF-16 with a byte-order mark, Latin-1 as the last resort) and what each filter accepts — are pure
/// Core (`SearchContents.swift`, `SearchFilter.swift`) with unit tests. The window's choices live on `SearchStore` (`defaultMatch`,
/// `defaultFilters`, like the scope) and in the pane's `SearchSpec` while a search is open.
final class SearchContentsFeature: Feature {
    override class func register(in app: AppRegistry) {
        // A strip of its own under S1's scope row (not accessories ON that row: at the default window width S1's row already holds the
        // scopes, the skip switch and "Indexed N subfolders", and three more controls would push that note out), then the filter rows.
        SearchScopeBar.panels.append { SearchMatchBar(context: $0) }
        SearchScopeBar.panels.append { SearchFilterPanel(context: $0) }

        let searching: @MainActor (CommandContext) -> Bool = { $0.pane.isSearching }

        // Edit ▸ — right under the scopes (group 61 = its own block of the menu)
        let matchTitles: [SearchMatch: String] = [
            .name: String(localized: "Search Names Only"),
            .nameAndContents: String(localized: "Search Names and Contents"),
        ]
        for (index, match) in [SearchMatch.name, .nameAndContents].enumerated() {
            app.commands.add(
                Command(
                    id: "search.match.\(match == .name ? "name" : "contents")", order: 60 + index, title: matchTitles[match] ?? "",
                    menu: .edit(61, order: 1 + index), checked: { $0.window.search.match(for: $0.paneID) == match },
                    run: { $0.window.search.setMatch(match, in: $0.paneID) }))
        }
        app.commands.add(
            Command(
                id: "search.filter.add", order: 62, title: String(localized: "Add Search Filter"), menu: .edit(61, order: 3), symbol: "plus",
                when: { ctx in searching(ctx) && SearchFilters.nextAttribute(after: ctx.window.search.filters(for: ctx.paneID)) != nil },
                run: { $0.window.search.addFilter(in: $0.paneID) }))
        app.commands.add(
            Command(
                id: "search.filters.clear", order: 63, title: String(localized: "Clear Search Filters"), menu: .edit(61, order: 4),
                when: { ctx in searching(ctx) && !ctx.window.search.filters(for: ctx.paneID).isEmpty },
                run: { $0.window.search.setFilters([], in: $0.paneID) }))
        // e2e only: the main-thread stall meter starts from zero
        app.commands.add(
            Command(
                id: "search.stall-meter.reset", order: 90, title: "Reset Stall Meter", when: { _ in AppServices.shared.environment.isE2E },
                run: { _ in StallMeter.shared.reset() }))

        app.testState.add(TestStateContribution(id: "searchContents") { SearchContentsProbe.snapshot() })
        if AppServices.shared.environment.isE2E { StallMeter.shared.start() }
    }
}

// MARK: store actions the UI uses

extension SearchStore {
    /// What a pane's search matches (or would match): names, or names and the text inside files.
    func match(for paneID: PaneID) -> SearchMatch { context.model.pane(paneID)?.search?.match ?? defaultMatch }

    /// The filters a pane's search has (or would start with), one row each.
    func filters(for paneID: PaneID) -> [SearchFilter] { context.model.pane(paneID)?.search?.filters ?? defaultFilters }

    func setMatch(_ match: SearchMatch, in paneID: PaneID) {
        defaultMatch = match
        if var spec = context.model.pane(paneID)?.search {
            spec.match = match
            context.model.setSearch(paneID, spec)
        }
    }

    func setFilters(_ filters: [SearchFilter], in paneID: PaneID) {
        let rows = SearchFilters.normalized(filters)
        defaultFilters = rows
        if var spec = context.model.pane(paneID)?.search {
            spec.filters = rows
            context.model.setSearch(paneID, spec)
        }
    }

    /// "Add Filter": the first attribute no row has yet, with its starter value (Image, last 7 days, larger than 1 MB).
    func addFilter(in paneID: PaneID) {
        let current = filters(for: paneID)
        guard let attribute = SearchFilters.nextAttribute(after: current) else { return }
        setFilters(current + [.starter(for: attribute)], in: paneID)
    }

    func removeFilter(_ attribute: SearchFilterAttribute, in paneID: PaneID) {
        setFilters(filters(for: paneID).filter { $0.attribute != attribute }, in: paneID)
    }
}

// MARK: the match strip

/// The strip under the scope row: "Name | Name and contents" and "+ Add Filter" (Finder's "+").
final class SearchMatchBar: NSStackView {
    init(context: PaneContext) {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 10
        edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 6, right: 16)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setViews([SearchMatchControl(context: context), SearchAddFilterButton(context: context), spacer], in: .leading)
        // a pane too narrow for both controls clips the strip; it never widens the window (S1's rule for everything in the results view)
        setClippingResistancePriority(.defaultLow, for: .horizontal)
        clipsToBounds = true
        setAccessibilityElement(false)
        setAccessibilityIdentifier("search.match-bar")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}

// MARK: the controls

/// "Name | Name and contents": what the search looks at. A stock segmented control, small, like the scope's.
final class SearchMatchControl: NSView {
    private let context: PaneContext
    private let control = NSSegmentedControl()
    private var loop: ObservationLoop?
    private static let matches: [SearchMatch] = [.name, .nameAndContents]

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)
        control.segmentCount = Self.matches.count
        control.segmentStyle = .automatic
        control.trackingMode = .selectOne
        control.controlSize = .small
        control.target = self
        control.action = #selector(pick(_:))
        for (index, match) in Self.matches.enumerated() {
            control.setLabel(SearchLabels.matchTitle(match), forSegment: index)
            control.setToolTip(Self.tooltip(for: match), forSegment: index)
        }
        control.setSearchIdentifier("search.match")
        control.setSearchLabel(String(localized: "Search matches"), help: String(localized: "Names only, or names and the text inside files"))
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor),
            control.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(false)
        // keeps its width while the row is squeezed: a label cut to "Name and cont…" says nothing
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private static func tooltip(for match: SearchMatch) -> String {
        switch match {
        case .name: String(localized: "Look for the text in file and folder names")
        case .nameAndContents: String(localized: "Also look for the text inside files (text, code, notes — not binaries, packages or files over 8 MB)")
        }
    }

    private func update() {
        let match = context.window.search.match(for: context.paneID)
        control.selectedSegment = Self.matches.firstIndex(of: match) ?? 0
    }

    @objc private func pick(_ sender: NSSegmentedControl) {
        guard Self.matches.indices.contains(sender.selectedSegment) else { return }
        context.window.search.setMatch(Self.matches[sender.selectedSegment], in: context.paneID)
    }
}

/// "Add Filter": one more criterion row (Finder's "+"). Dimmed once every attribute has its row.
final class SearchAddFilterButton: NSView {
    private let context: PaneContext
    private let button = NSButton()
    private var loop: ObservationLoop?

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)
        button.title = String(localized: "Add Filter")
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.target = self
        button.action = #selector(add(_:))
        button.setSearchIdentifier("search.filter.add")
        button.setSearchLabel(String(localized: "Add Filter"))
        button.toolTip = String(localized: "Narrow the results by kind, date modified or size")
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(false)
        setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private func update() {
        let available = SearchFilters.nextAttribute(after: context.window.search.filters(for: context.paneID)) != nil
        if button.isEnabled != available { button.isEnabled = available }
    }

    @objc private func add(_ sender: NSButton) { context.window.search.addFilter(in: context.paneID) }
}

extension NSControl {
    /// A VoiceOver label (and help) on the control AND on its cell: AppKit controls answer accessibility through their cell, and an
    /// image-only or symbol button would otherwise read its symbol's name ("add", "remove").
    func setSearchLabel(_ label: String, help: String? = nil) {
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        if let help {
            setAccessibilityHelp(help)
            cell?.setAccessibilityHelp(help)
        }
    }
}
