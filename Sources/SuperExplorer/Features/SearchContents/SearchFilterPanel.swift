import AppKit
import SuperExplorerCore

/// The filter rows under the scope row (Finder's search criteria): one row per attribute — Kind, Date Modified, Size — each with
/// its own value controls and a ✕. All rows must hold for a result (AND). The panel hides itself while there are none, so a plain
/// search looks exactly as before.
///
/// The rows follow the pane's filters; a change a user makes goes to `SearchStore.setFilters`, which searches again at once. A row
/// whose attribute stays the same is updated in place (a field being typed in keeps the keyboard); another attribute rebuilds them.
final class SearchFilterPanel: NSStackView {
    private let context: PaneContext
    private var rows: [SearchFilterRow] = []
    private var loop: ObservationLoop?

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 4
        edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 6, right: 16)
        isHidden = true
        // a narrow pane never makes the window wider: the rows give way (see `SearchFilterRow`)
        setClippingResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityIdentifier("search.filters")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Search filters"))
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private var store: SearchStore { context.window.search }
    private var filters: [SearchFilter] { store.filters(for: context.paneID) }

    private func update() {
        let wanted = filters
        if wanted.map(\.attribute) == rows.map(\.filter.attribute) {
            for (row, filter) in zip(rows, wanted) { row.apply(filter) }
        } else {
            rebuild(wanted)
        }
        isHidden = wanted.isEmpty
    }

    private func rebuild(_ wanted: [SearchFilter]) {
        for row in rows {
            removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        rows = wanted.map { filter in
            let row = SearchFilterRow(filter: filter, usedAttributes: Set(wanted.map(\.attribute)))
            row.onChange = { [weak self] changed in self?.replace(changed) }
            row.onAttribute = { [weak self] attribute, old in self?.change(old, to: attribute) }
            row.onRemove = { [weak self] attribute in
                guard let self else { return }
                store.removeFilter(attribute, in: context.paneID)
            }
            return row
        }
        for row in rows {
            addArrangedSubview(row)
            // every row spans the pane (its ⊖ at the right edge) and never more: the row gives way, the window is never widened
            let span = row.widthAnchor.constraint(equalTo: widthAnchor, constant: -(edgeInsets.left + edgeInsets.right))
            span.priority = .defaultHigh
            span.isActive = true
        }
        refreshAttributeChoices()
    }

    /// Every row's attribute pop-up offers only the attributes no other row has.
    private func refreshAttributeChoices() {
        let used = Set(rows.map { $0.filter.attribute })
        for row in rows { row.usedAttributes = used }
    }

    private func replace(_ changed: SearchFilter) {
        var current = filters
        guard let index = current.firstIndex(where: { $0.attribute == changed.attribute }), current[index] != changed else { return }
        current[index] = changed
        store.setFilters(current, in: context.paneID)
    }

    private func change(_ old: SearchFilterAttribute, to attribute: SearchFilterAttribute) {
        let current = filters
        guard let index = current.firstIndex(where: { $0.attribute == old }) else { return }
        store.setFilters(SearchFilters.changing(current, at: index, to: attribute), in: context.paneID)
    }
}

/// One criterion: `[attribute ▾] [value controls…] ·········· [✕]`.
final class SearchFilterRow: NSStackView, NSTextFieldDelegate {
    private(set) var filter: SearchFilter
    var usedAttributes: Set<SearchFilterAttribute> {
        didSet { refreshAttributeItems() }
    }
    /// The value changed (same attribute).
    var onChange: ((SearchFilter) -> Void)?
    /// The attribute pop-up chose another one: (the new one, the one this row had).
    var onAttribute: ((SearchFilterAttribute, SearchFilterAttribute) -> Void)?
    var onRemove: ((SearchFilterAttribute) -> Void)?

    private let attributePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    // Kind
    private let kindPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    // Date Modified
    private let datePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let fromPicker = NSDatePicker()
    private let toLabel = NSTextField(labelWithString: String(localized: "to"))
    private let toPicker = NSDatePicker()
    // Size
    private let comparisonPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let amountField = NSTextField()
    private let unitPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let remove = NSButton()

    private static let dateChoices: [SearchDateRange] = [.today, .last7Days, .last30Days, .thisYear, .custom(from: Date(), to: Date())]

    init(filter: SearchFilter, usedAttributes: Set<SearchFilterAttribute>) {
        self.filter = filter
        self.usedAttributes = usedAttributes
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 8
        alignment = .centerY
        let attribute = filter.attribute
        let id = "search.filter.\(attribute.rawValue)"

        configure(attributePopUp, id: "\(id).attribute", label: String(localized: "Filter by"))
        for candidate in SearchFilterAttribute.allCases {
            let item = NSMenuItem(title: SearchLabels.attributeTitle(candidate), action: nil, keyEquivalent: "")
            item.tag = SearchFilterAttribute.allCases.firstIndex(of: candidate) ?? 0
            attributePopUp.menu?.addItem(item)
        }
        attributePopUp.target = self
        attributePopUp.action = #selector(attributeChosen(_:))
        var controls: [NSView] = [attributePopUp]

        switch attribute {
        case .kind:
            configure(kindPopUp, id: "\(id).value", label: String(localized: "Kind"))
            for kind in SearchKind.allCases { kindPopUp.menu?.addItem(NSMenuItem(title: SearchLabels.kindTitle(kind), action: nil, keyEquivalent: "")) }
            kindPopUp.target = self
            kindPopUp.action = #selector(kindChosen(_:))
            controls.append(kindPopUp)
        case .modified:
            configure(datePopUp, id: "\(id).value", label: String(localized: "Date Modified"))
            for range in Self.dateChoices { datePopUp.menu?.addItem(NSMenuItem(title: SearchLabels.dateTitle(range), action: nil, keyEquivalent: "")) }
            datePopUp.target = self
            datePopUp.action = #selector(dateChosen(_:))
            for (picker, name, suffix) in [(fromPicker, String(localized: "From date"), "from"), (toPicker, String(localized: "To date"), "to")] {
                picker.datePickerStyle = .textFieldAndStepper
                picker.datePickerElements = .yearMonthDay
                picker.datePickerMode = .single
                picker.controlSize = .small
                picker.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                picker.target = self
                picker.action = #selector(customDateChanged(_:))
                picker.setSearchIdentifier("\(id).\(suffix)")
                picker.setSearchLabel(name)
            }
            toLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            toLabel.textColor = .secondaryLabelColor
            controls += [datePopUp, fromPicker, toLabel, toPicker]
        case .size:
            configure(comparisonPopUp, id: "\(id).operator", label: String(localized: "Size comparison"))
            for comparison in SizeComparison.allCases {
                comparisonPopUp.menu?.addItem(NSMenuItem(title: SearchLabels.comparisonTitle(comparison), action: nil, keyEquivalent: ""))
            }
            comparisonPopUp.target = self
            comparisonPopUp.action = #selector(sizeChanged(_:))
            amountField.controlSize = .small
            amountField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            amountField.alignment = .right
            amountField.delegate = self
            amountField.target = self
            amountField.action = #selector(sizeChanged(_:))
            amountField.placeholderString = "0"
            amountField.setSearchIdentifier("\(id).amount")
            amountField.setSearchLabel(String(localized: "Size amount"))
            amountField.translatesAutoresizingMaskIntoConstraints = false
            amountField.widthAnchor.constraint(equalToConstant: 64).isActive = true
            configure(unitPopUp, id: "\(id).unit", label: String(localized: "Size unit"))
            for unit in SizeUnit.allCases { unitPopUp.menu?.addItem(NSMenuItem(title: unit.symbol, action: nil, keyEquivalent: "")) }
            unitPopUp.target = self
            unitPopUp.action = #selector(sizeChanged(_:))
            controls += [comparisonPopUp, amountField, unitPopUp]
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        controls.append(spacer)
        // The value controls sit in a stack of their own that gives way in a narrow pane (nothing here may widen the window): the
        // pop-ups shorten their titles first, down to `minPopUpWidth`, then the stack clips what still does not fit — and the ⊖, outside
        // it, always stays at the row's right edge.
        let values = NSStackView(views: controls)
        values.orientation = .horizontal
        values.spacing = 8
        values.alignment = .centerY
        values.setClippingResistancePriority(.defaultLow, for: .horizontal)
        values.setHuggingPriority(.init(1), for: .horizontal)
        values.clipsToBounds = true

        remove.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
        remove.imagePosition = .imageOnly
        remove.isBordered = false
        remove.contentTintColor = .secondaryLabelColor
        remove.target = self
        remove.action = #selector(removeTapped(_:))
        remove.setSearchIdentifier("\(id).remove")
        let removeLabel = String(localized: "Remove \(SearchLabels.attributeTitle(attribute)) filter")
        remove.setSearchLabel(removeLabel)
        remove.toolTip = removeLabel
        remove.setContentHuggingPriority(.required, for: .horizontal)
        remove.setContentCompressionResistancePriority(.required, for: .horizontal)

        setViews([values, remove], in: .leading)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "\(SearchLabels.attributeTitle(attribute)) filter"))
        setSearchIdentifierForRow("\(id)")
        refreshAttributeItems()
        apply(filter, force: true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private func setSearchIdentifierForRow(_ id: String) { setAccessibilityIdentifier(id) }

    /// How narrow a pop-up may get in a narrow pane before the row starts to clip ("Date Mo…" still says which row it is).
    static let minPopUpWidth: CGFloat = 56

    private func configure(_ popUp: NSPopUpButton, id: String, label: String) {
        popUp.controlSize = .small
        popUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        popUp.setSearchIdentifier(id)
        popUp.setSearchLabel(label)
        // shortens its title before the row clips (below the stack's clipping resistance), never below `minPopUpWidth` (above it)
        popUp.setContentCompressionResistancePriority(.init(245), for: .horizontal)
        popUp.translatesAutoresizingMaskIntoConstraints = false
        let least = popUp.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minPopUpWidth)
        least.priority = .init(255)
        least.isActive = true
    }

    private func refreshAttributeItems() {
        guard let items = attributePopUp.menu?.items else { return }
        for item in items {
            guard SearchFilterAttribute.allCases.indices.contains(item.tag) else { continue }
            let candidate = SearchFilterAttribute.allCases[item.tag]
            item.isEnabled = candidate == filter.attribute || !usedAttributes.contains(candidate)
        }
    }

    // MARK: filter → controls

    /// Shows `filter` (same attribute as before) without disturbing a control being edited.
    func apply(_ filter: SearchFilter, force: Bool = false) {
        guard force || filter != self.filter else { return }
        self.filter = filter
        attributePopUp.selectItem(withTag: SearchFilterAttribute.allCases.firstIndex(of: filter.attribute) ?? 0)
        switch filter {
        case .kind(let kind):
            kindPopUp.selectItem(at: SearchKind.allCases.firstIndex(of: kind) ?? 0)
        case .modified(let range):
            let index: Int
            switch range {
            case .today: index = 0
            case .last7Days: index = 1
            case .last30Days: index = 2
            case .thisYear: index = 3
            case .custom(let from, let to):
                index = 4
                if fromPicker.dateValue != from { fromPicker.dateValue = from }
                if toPicker.dateValue != to { toPicker.dateValue = to }
            }
            datePopUp.selectItem(at: index)
            let custom = index == 4
            fromPicker.isHidden = !custom
            toLabel.isHidden = !custom
            toPicker.isHidden = !custom
        case .size(let comparison, let amount, let unit):
            comparisonPopUp.selectItem(at: SizeComparison.allCases.firstIndex(of: comparison) ?? 0)
            unitPopUp.selectItem(at: SizeUnit.allCases.firstIndex(of: unit) ?? 0)
            if amountField.currentEditor() == nil { amountField.stringValue = Self.text(of: amount) }
        }
    }

    private static func text(of amount: Double) -> String { amount.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }

    // MARK: controls → filter

    @objc private func attributeChosen(_ sender: NSPopUpButton) {
        let tag = sender.selectedItem?.tag ?? 0
        guard SearchFilterAttribute.allCases.indices.contains(tag) else { return }
        let chosen = SearchFilterAttribute.allCases[tag]
        if chosen == filter.attribute { return }
        onAttribute?(chosen, filter.attribute)
        // the model decides (another row may have the attribute); until the rows are rebuilt the pop-up shows what this row has
        attributePopUp.selectItem(withTag: SearchFilterAttribute.allCases.firstIndex(of: filter.attribute) ?? 0)
    }

    @objc private func kindChosen(_ sender: NSPopUpButton) {
        guard SearchKind.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        onChange?(.kind(SearchKind.allCases[sender.indexOfSelectedItem]))
    }

    @objc private func dateChosen(_ sender: NSPopUpButton) {
        switch sender.indexOfSelectedItem {
        case 0: onChange?(.modified(.today))
        case 1: onChange?(.modified(.last7Days))
        case 2: onChange?(.modified(.last30Days))
        case 3: onChange?(.modified(.thisYear))
        default:
            // Custom starts as the last week, ending today
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: Date())
            let weekAgo = calendar.date(byAdding: .day, value: -7, to: today) ?? today
            onChange?(.modified(.custom(from: weekAgo, to: today)))
        }
    }

    @objc private func customDateChanged(_ sender: NSDatePicker) {
        onChange?(.modified(.custom(from: fromPicker.dateValue, to: toPicker.dateValue)))
    }

    @objc private func sizeChanged(_ sender: Any?) {
        guard case .size(let comparison, let amount, let unit) = filter else { return }
        var next = (comparison, amount, unit)
        if SizeComparison.allCases.indices.contains(comparisonPopUp.indexOfSelectedItem) { next.0 = SizeComparison.allCases[comparisonPopUp.indexOfSelectedItem] }
        if SizeUnit.allCases.indices.contains(unitPopUp.indexOfSelectedItem) { next.2 = SizeUnit.allCases[unitPopUp.indexOfSelectedItem] }
        if let typed = SearchFilters.parseAmount(amountField.stringValue) {
            next.1 = typed
        } else {
            amountField.stringValue = Self.text(of: amount)  // not a number: the field shows what the filter has
        }
        onChange?(.size(next.0, amount: next.1, unit: next.2))
    }

    func controlTextDidEndEditing(_ obj: Notification) { sizeChanged(amountField) }

    @objc private func removeTapped(_ sender: NSButton) { onRemove?(filter.attribute) }
}
