import AppKit
import SuperExplorerCore

/// The strip under the toolbar that appears while a pane searches (the artboard's scope bar): "Search in" with the three scopes as a
/// segmented control, the "Skip node_modules, .git, build" switch and how many subfolders the walk looked into. It is the top of the
/// pane's results view (so with several panes each one carries its own) and it is where a launcher bar would be: that bar steps
/// aside while `PaneState.isSearching`.
///
/// Extension points for S2 (contents / kind / date / size filters): `SearchScopeBar.accessories` — views a feature adds after the skip
/// switch (S2 does not use it: the row is full at the default window width) — and `SearchScopeBar.panels` — full-width strips under
/// that row (S2's "Name | Name and contents" strip and the filter rows).
final class SearchScopeBar: NSView {
    /// Extra small controls shown between the skip switch and the "Indexed N subfolders" note, in order (none today: the row is full).
    @MainActor static var accessories: [(PaneContext) -> NSView] = []
    /// Strips stacked under the scope row, in order (S2's filter rows). A panel hides itself (`isHidden`) while it has nothing to show.
    @MainActor static var panels: [(PaneContext) -> NSView] = []

    private let context: PaneContext
    private let label = NSTextField(labelWithString: String(localized: "Search in"))
    private let scopes = NSSegmentedControl()
    private let skip = NSButton(checkboxWithTitle: String(localized: "Skip node_modules, .git, build"), target: nil, action: nil)
    private let indexed = NSTextField(labelWithString: "")
    private let row = NSStackView()
    private var loop: ObservationLoop?
    private var rootName = ""

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor

        scopes.segmentCount = 3
        scopes.segmentStyle = .automatic
        scopes.trackingMode = .selectOne
        scopes.controlSize = .small
        scopes.target = self
        scopes.action = #selector(pickScope(_:))
        scopes.setLabel(String(localized: "This Folder Only"), forSegment: 1)
        scopes.setLabel(String(localized: "This Mac"), forSegment: 2)
        scopes.setLabel("…", forSegment: 0)
        scopes.setSearchIdentifier("search.scope")
        scopes.setAccessibilityLabel(String(localized: "Search scope"))
        for (index, scope) in SearchScope.allCases.enumerated() {
            scopes.setToolTip(Self.tooltip(for: scope), forSegment: index)
        }

        skip.controlSize = .small
        skip.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        skip.target = self
        skip.action = #selector(toggleSkip(_:))
        skip.setSearchIdentifier("search.skip")
        skip.toolTip = String(localized: "Leave out node_modules, .git, build and other folders that hold generated files")

        indexed.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        indexed.textColor = .secondaryLabelColor
        indexed.alignment = .right
        indexed.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        indexed.lineBreakMode = .byTruncatingHead
        indexed.setSearchIdentifier("search.indexed")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 5, left: 16, bottom: 5, right: 16)
        row.setViews([label, scopes, skip], in: .leading)
        let extras = Self.accessories.map { $0(context) }
        for view in extras { row.addArrangedSubview(view) }
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(indexed)
        // A narrow window keeps its width: the strip lets go of what matters least first (the count of folders, the skip switch,
        // the "Search in" label) instead of pushing the window wider. Below the window's own hold (500), so it never wins against it.
        row.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 100), for: indexed)
        row.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 200), for: label)
        for view in extras { row.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 300), for: view) }
        row.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 400), for: skip)
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        // the scope row, then the panels (hidden ones take no room), one under the other
        let column = NSStackView(views: [row] + Self.panels.map { $0(context) })
        column.orientation = .vertical
        column.spacing = 0
        column.alignment = .leading
        column.distribution = .fill
        for panel in column.arrangedSubviews { panel.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(false)
        setAccessibilityIdentifier("search.scope-bar")
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private static func tooltip(for scope: SearchScope) -> String {
        switch scope {
        case .subfolders: String(localized: "Search this folder and everything below it")
        case .folder: String(localized: "Search only the items directly in this folder")
        case .mac: String(localized: "Search every folder on this Mac with Spotlight")
        }
    }

    private func update() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let store = context.window.search
        guard let spec = pane.search else { return }

        rootName = PathUtil.folderTitle(pane.path, rootName: String(localized: "Macintosh HD"))
        // a long folder name is shortened in the middle (the tooltip has it whole): the segment must not push the window wider
        let shortName = rootName.count > 22 ? String(rootName.prefix(12)) + "…" + String(rootName.suffix(8)) : rootName
        scopes.setLabel(SearchLabels.subfoldersSegment(rootName: shortName), forSegment: 0)
        scopes.setToolTip(SearchLabels.subfoldersSegment(rootName: rootName), forSegment: 0)
        scopes.selectedSegment = SearchScope.allCases.firstIndex(of: spec.scope) ?? 0
        let wantSkip: NSControl.StateValue = store.skipHeavyFolders ? .on : .off
        if skip.state != wantSkip { skip.state = wantSkip }

        if let session = store.session(for: context.paneID), let summary = session.summary, spec.scope == .subfolders {
            indexed.stringValue = SearchLabels.indexed(foldersScanned: summary.foldersScanned)
        } else {
            indexed.stringValue = ""
        }
    }

    @objc private func pickScope(_ sender: NSSegmentedControl) {
        let index = sender.selectedSegment
        guard SearchScope.allCases.indices.contains(index) else { return }
        context.window.search.setScope(SearchScope.allCases[index], in: context.paneID)
    }

    @objc private func toggleSkip(_ sender: NSButton) {
        context.window.search.skipHeavyFolders = sender.state == .on
    }
}

extension NSControl {
    /// An accessibility identifier the test driver can read: AppKit controls answer through their cell, so it gets it too.
    func setSearchIdentifier(_ id: String) {
        setAccessibilityIdentifier(id)
        cell?.setAccessibilityIdentifier(id)
    }
}
