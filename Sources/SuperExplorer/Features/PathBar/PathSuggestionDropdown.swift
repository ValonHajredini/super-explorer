import AppKit

/// The suggestions of the path bar's field: a small floating surface of glass just below the field, listing matching subfolders
/// (or one line saying why a path could not be opened). A child window of the browser window that can never take the keyboard — the
/// field keeps it — so typing, ↓ and Tab stay with the field and a click on a row only picks it.
final class PathSuggestionDropdown {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    /// Made when the first suggestion is shown, not before: a window that exists but is never shown has no business in the app.
    private var panel: NSPanel?
    private let glass = GlassSurfaceView()
    private let content = NSView()
    private let errorLabel = NSTextField(labelWithString: "")
    let list: PathSuggestionList
    private static let errorHeight: CGFloat = 26

    init(icons: IconProvider) {
        list = PathSuggestionList(style: .floating, identifierPrefix: "pathbar.suggestion:", listID: "pathbar.suggestions", icons: icons)
        glass.cornerRadius = 10
        glass.contentView = content
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        errorLabel.lineBreakMode = .byTruncatingMiddle
        GoToFolderViewController.identify(errorLabel, "pathbar.error")
        content.addSubview(errorLabel)
        content.addSubview(list.scrollView)
    }

    private func makePanel() -> NSPanel {
        let panel = Panel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed  // never a tab of the browser window
        panel.setAccessibilityIdentifier("pathbar.dropdown")
        glass.blendsBehindWindow()
        panel.contentView = glass
        return panel
    }

    /// Show the suggestions (and / or a message) just below `anchor` (the field), as wide as it is; hide when there is nothing to say.
    func update(below anchor: NSView, message: String?, in window: NSWindow) {
        let listHeight = message == nil ? list.preferredHeight : 0
        let messageHeight = message == nil ? 0 : Self.errorHeight
        let height = listHeight + messageHeight
        guard height > 0 else { return hide() }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        let field = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        panel.setFrame(NSRect(x: field.minX, y: field.minY - 6 - height, width: field.width, height: height), display: false)
        glass.frame = NSRect(origin: .zero, size: panel.frame.size)
        content.frame = glass.bounds
        errorLabel.stringValue = message ?? ""
        errorLabel.isHidden = message == nil
        errorLabel.frame = NSRect(x: 12, y: (messageHeight - 16) / 2, width: max(0, field.width - 24), height: 16)
        list.scrollView.isHidden = message != nil
        list.scrollView.frame = NSRect(x: 0, y: 0, width: field.width, height: listHeight)
        if panel.parent == nil { window.addChildWindow(panel, ordered: .above) }
        panel.orderFront(nil)
    }

    func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}
