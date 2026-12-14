import AppKit
import QuickLookUI
import SuperExplorerCore

/// What the viewer says when it cannot show an item at all: the file's icon, plain words (P6's for a video, "This picture can't be
/// shown…" for a picture) and an **Open With…** button that drops the same list of applications the right-click menu has (the default
/// app first, the others, "Other…"). The item stays in the sequence — ← → still step past it.
final class ViewerUnavailableView: NSView {
    private let icon = NSImageView()
    private let message = PreviewMessage.label()
    private let openWith = NSButton(title: String(localized: "Open With…"), target: nil, action: nil)
    private(set) var url: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        message.setAccessibilityIdentifier("imageviewer.message")
        message.cell?.setAccessibilityIdentifier("imageviewer.message")
        message.maximumNumberOfLines = 0
        message.preferredMaxLayoutWidth = 360
        openWith.bezelStyle = .rounded
        openWith.target = self
        openWith.action = #selector(showMenu(_:))
        openWith.setAccessibilityIdentifier("imageviewer.open-with")
        let stack = NSStackView(views: [icon, message, openWith])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 64), icon.heightAnchor.constraint(equalToConstant: 64),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(url: URL, message text: String) {
        self.url = url
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        message.stringValue = text
    }

    var text: String { message.stringValue }

    @objc private func showMenu(_ sender: NSButton) {
        guard let url else { return }
        let menu = NSMenu()
        let list = OpenWithService.shared.list(for: [url])
        for entry in OpenWithApps.entries(for: list) {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .app(let app, let isDefault):
                let item = NSMenuItem(title: OpenWithApps.title(app, isDefault: isDefault), action: #selector(openWithApp(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = app.path
                item.image = AppServices.shared.icons.pathIcon(app.path, size: 16)
                menu.addItem(item)
            case .other:
                let item = NSMenuItem(title: String(localized: "Other…"), action: #selector(openWithOther(_:)), keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func openWithApp(_ sender: NSMenuItem) {
        guard let url, let path = sender.representedObject as? String else { return }
        AppServices.shared.opener.open([url], withApplicationAt: URL(fileURLWithPath: path))
    }

    @objc private func openWithOther(_ sender: NSMenuItem) {
        guard let url, let window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Open")
        panel.message = String(localized: "Choose an application to open “\(url.lastPathComponent)”")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let app = panel.url else { return }
            AppServices.shared.opener.open([url], withApplicationAt: app)
        }
    }
}

/// A picture ImageIO cannot decode but Quick Look can draw (a RAW the system has no decoder for, an unusual vector or layered format):
/// the system's own `QLPreviewView`.
final class ViewerQuickLookView: NSView {
    private var preview: QLPreviewView?
    private(set) var url: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        if let preview = QLPreviewView(frame: bounds, style: .compact) {
            preview.autostarts = false
            preview.shouldCloseWithWindow = false
            preview.autoresizingMask = [.width, .height]
            preview.setAccessibilityIdentifier("imageviewer.quicklook")
            addSubview(preview)
            self.preview = preview
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ url: URL) {
        self.url = url
        preview?.previewItem = url as NSURL
    }

    func clear() {
        preview?.previewItem = nil
        url = nil
    }

    /// The viewer's window is closing: the view does not close with its window (`shouldCloseWithWindow` is off, so that a window that
    /// is only hidden keeps it), so Quick Look's side of it is let go here.
    func close() {
        preview?.previewItem = nil
        preview?.close()
        url = nil
    }
}
