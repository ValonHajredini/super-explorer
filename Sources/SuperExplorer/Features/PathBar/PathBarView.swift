import AppKit
import SuperExplorerCore

/// The path bar as a bottom accessory of the content area (under the status bar, so the system draws its glass / scroll-edge effect
/// and insets the list above it). It shows and hides with View ▸ Show Path Bar.
final class PathBarAccessory: NSSplitViewItemAccessoryViewController {
    private let bar: PathBarView
    private var loop: ObservationLoop?

    init(context: WindowContext) {
        bar = PathBarView(context: context)
        super.init(nibName: nil, bundle: nil)
        view = bar
        view.frame.size.height = PathBarView.height
        automaticallyAppliesContentInsets = true
        isHidden = !PathBarSettings.shared.isVisible
        loop = ObservationLoop { [weak self] in
            guard let self else { return }
            let hidden = !PathBarSettings.shared.isVisible
            if isHidden != hidden { isHidden = hidden }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
}

/// The bar itself: a stock `NSPathControl` in the standard style — the same control Finder's path bar is. It follows the active
/// pane's folder.
final class PathBarView: NSView {
    static let height: CGFloat = 26

    private let context: WindowContext
    private let control = PathBarControl()
    private var loop: ObservationLoop?
    private(set) var shownURL: URL?

    init(context: WindowContext) {
        self.context = context
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))
        setAccessibilityIdentifier("pathbar")
        setAccessibilityLabel(String(localized: "Path bar"))

        control.pathStyle = .standard
        control.isEditable = false
        control.focusRingType = .none
        control.controlSize = .small
        control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        control.backgroundColor = .clear
        control.lineBreakMode = .byTruncatingMiddle
        control.target = self
        control.action = #selector(crumbClicked(_:))
        control.menuForCrumb = { [weak self] url in self.map { FolderMenuBuilder.menu(for: url, in: $0.context) } }
        control.setAccessibilityIdentifier("pathbar.control")
        control.setAccessibilityLabel(String(localized: "Path"))

        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            control.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            control.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Show the active pane's folder.
    private func update() {
        let path = context.model.activePane.path
        if path != shownURL {
            shownURL = path
            control.url = path
        }
    }

    // MARK: crumbs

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

    /// The path bar of a window.
    static func find(in window: NSWindow) -> PathBarView? {
        func search(_ view: NSView) -> PathBarView? {
            if let bar = view as? PathBarView { return bar }
            for sub in view.subviews { if let found = search(sub) { return found } }
            return nil
        }
        return window.contentView.flatMap(search)
    }
}

/// A stock `NSPathControl` whose right-click menu is the folder menu of the crumb under the pointer (Open, Copy Path…). The crumb
/// is found by hit-testing the control's own cell, the way a click is.
final class PathBarControl: NSPathControl {
    var menuForCrumb: ((URL) -> NSMenu?)?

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
