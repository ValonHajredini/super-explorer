import AppKit

/// A bar pinned under a split item's content (the status bar, the path bar, the viewer's filmstrip) — on every macOS the app runs on.
///
/// macOS 26 has the system's own bottom accessory (`NSSplitViewItemAccessoryViewController`: Liquid Glass scroll-edge effect behind
/// it, the content inset above it); macOS 15 has no such thing, so there the bar is a plain row under the content, the way a macOS 15
/// app lays out its status bar. A bar subclasses this, builds its view in `loadView` and never knows which of the two it is in; the
/// content item is made by `BottomBars.makeContentItem`, which does the rest.
class BottomBarViewController: NSViewController {
    /// A hidden bar takes no room (View ▸ Hide Status Bar, Hide Filmstrip).
    var isHidden = false {
        didSet {
            guard isHidden != oldValue else { return }
            applyHidden()
        }
    }

    /// Set while the bar is a macOS 26 accessory: the wrapper the system lays out.
    fileprivate weak var accessory: NSViewController?

    fileprivate func applyHidden() {
        if #available(macOS 26, *), let accessory = accessory as? NSSplitViewItemAccessoryViewController {
            accessory.isHidden = isHidden
        } else {
            view.isHidden = isHidden  // inside a stack view a hidden view takes no room
        }
    }
}

enum BottomBars {
    /// The split item for `content` with `bars` along its bottom edge, first bar topmost (a later bar sits below an earlier one).
    static func makeContentItem(content: NSViewController, bars: [BottomBarViewController]) -> NSSplitViewItem {
        if #available(macOS 26, *) {
            let item = NSSplitViewItem(viewController: content)
            // the content runs under the floating sidebar and the toolbar; its safe area tells the views where the chrome is
            item.automaticallyAdjustsSafeAreaInsets = true
            for bar in bars { item.addBottomAlignedAccessoryViewController(accessory(for: bar)) }
            return item
        }
        return NSSplitViewItem(viewController: BottomBarsHostViewController(content: content, bars: bars))
    }

    @available(macOS 26, *)
    private static func accessory(for bar: BottomBarViewController) -> NSSplitViewItemAccessoryViewController {
        let accessory = NSSplitViewItemAccessoryViewController()
        let holder = NSView()
        accessory.view = holder
        accessory.addChild(bar)
        bar.view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(bar.view)
        NSLayoutConstraint.activate([
            bar.view.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            bar.view.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            bar.view.topAnchor.constraint(equalTo: holder.topAnchor),
            bar.view.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        accessory.automaticallyAppliesContentInsets = true
        bar.accessory = accessory
        accessory.isHidden = bar.isHidden
        return accessory
    }
}

/// macOS 15's content item: the content with the bars in a column under it.
private final class BottomBarsHostViewController: NSViewController {
    private let content: NSViewController
    private let bars: [BottomBarViewController]

    init(content: NSViewController, bars: [BottomBarViewController]) {
        self.content = content
        self.bars = bars
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        stack.detachesHiddenViews = true
        view = stack
        addChild(content)
        var arranged = [content.view]
        for bar in bars {
            addChild(bar)
            arranged.append(bar.view)
        }
        for subview in arranged {
            subview.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(subview)
            subview.leadingAnchor.constraint(equalTo: stack.leadingAnchor).isActive = true
            subview.trailingAnchor.constraint(equalTo: stack.trailingAnchor).isActive = true
        }
        content.view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        content.view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        for bar in bars {
            bar.view.setContentHuggingPriority(.required, for: .vertical)
            bar.view.setContentCompressionResistancePriority(.required, for: .vertical)
            bar.view.isHidden = bar.isHidden
        }
    }
}
