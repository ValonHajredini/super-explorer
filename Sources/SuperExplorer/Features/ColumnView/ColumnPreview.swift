import AppKit
import SuperExplorerCore

/// Where the preview's big picture comes from. Today the file's own icon (`NSWorkspace`); V1's `ThumbnailService` (Quick Look
/// thumbnails that keep their shape) plugs in here — set `ColumnPreviewImage.provider` and nothing else changes.
// TODO(V1): return the Quick Look thumbnail for images, PDFs and movies once `Features/Thumbnails` is on main.
enum ColumnPreviewImage {
    /// `size` is the largest edge in points. The provider may return a placeholder first and call `update` with the real
    /// picture later (a thumbnail takes a moment).
    @MainActor static var provider: (_ entry: FileEntry, _ size: CGFloat, _ update: @escaping @MainActor (NSImage) -> Void) -> NSImage = {
        entry, size, _ in
        AppServices.shared.icons.icon(for: entry, size: size)
    }
}

/// The preview column of a selected file, as Finder's: a big picture, the name, "Kind – size", then Information (dates).
/// `NSBrowser` makes its view the last column and sizes it with the other columns. Stock AppKit controls only (an image
/// view, text fields, a separator) so it reads in the system's colours and fonts and follows Dynamic Type of the system.
final class ColumnPreviewViewController: NSViewController {
    static let pictureSize: CGFloat = 192

    private(set) var entry: FileEntry
    private let picture = NSImageView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let createdValue = NSTextField(labelWithString: "")
    private let modifiedValue = NSTextField(labelWithString: "")
    private let createdRow = NSStackView()
    private let modifiedRow = NSStackView()

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }


    override func loadView() {
        let container = PreviewContainerView()
        container.setAccessibilityIdentifier("column-view.preview")
        container.setAccessibilityLabel("Preview")

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        picture.setAccessibilityElement(false)
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            picture.heightAnchor.constraint(equalToConstant: Self.pictureSize),
        ])

        nameLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        nameLabel.alignment = .center
        nameLabel.isSelectable = true
        nameLabel.setAccessibilityIdentifier("column-view.preview.name")
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.alignment = .center
        summaryLabel.isSelectable = true
        summaryLabel.setAccessibilityIdentifier("column-view.preview.summary")

        let header = NSTextField(labelWithString: "Information")
        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let divider = NSBox()
        divider.boxType = .separator

        configure(row: createdRow, title: "Created", value: createdValue, id: "created")
        configure(row: modifiedRow, title: "Modified", value: modifiedValue, id: "modified")

        let titleBlock = NSStackView(views: [nameLabel, summaryLabel])
        titleBlock.orientation = .vertical
        titleBlock.alignment = .centerX
        titleBlock.spacing = 2
        let info = NSStackView(views: [header, divider, createdRow, modifiedRow])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 6
        info.setCustomSpacing(4, after: header)

        let stack = NSStackView(views: [picture, titleBlock, info])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
            picture.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            titleBlock.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            titleBlock.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            info.leadingAnchor.constraint(equalTo: stack.leadingAnchor),
            info.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            divider.leadingAnchor.constraint(equalTo: info.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: info.trailingAnchor),
            createdRow.leadingAnchor.constraint(equalTo: info.leadingAnchor),
            createdRow.trailingAnchor.constraint(equalTo: info.trailingAnchor),
            modifiedRow.leadingAnchor.constraint(equalTo: info.leadingAnchor),
            modifiedRow.trailingAnchor.constraint(equalTo: info.trailingAnchor),
        ])
        view = container
        show(entry)
    }

    private func configure(row: NSStackView, title: String, value: NSTextField, id: String) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        value.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        value.alignment = .right
        value.setAccessibilityIdentifier("column-view.preview.\(id)")
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .firstBaseline
        row.addArrangedSubview(label)
        row.addArrangedSubview(value)
        label.setContentHuggingPriority(.required, for: .horizontal)
        value.setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    /// A fresh `entry` for the same file (its listing changed under it) or a different one.
    func update(_ entry: FileEntry) {
        guard self.entry != entry else { return }
        let changedFile = self.entry.url != entry.url
        self.entry = entry
        show(entry, reloadPicture: changedFile)
    }

    private func show(_ entry: FileEntry, reloadPicture: Bool = true) {
        guard isViewLoaded else { return }
        if reloadPicture {
            picture.image = ColumnPreviewImage.provider(entry, Self.pictureSize) { [weak self] image in
                guard let self, self.entry.url == entry.url else { return }
                self.picture.image = image
            }
        }
        nameLabel.stringValue = entry.name
        summaryLabel.stringValue = Self.summary(of: entry)
        createdRow.isHidden = entry.created == nil
        modifiedRow.isHidden = entry.modified == nil
        createdValue.stringValue = entry.created.map { Formatting.formatDate($0) } ?? ""
        modifiedValue.stringValue = entry.modified.map { Formatting.formatDate($0) } ?? ""
        view.setAccessibilityLabel("Preview of \(entry.name)")
    }

    /// What the preview says, for the test driver.
    var testState: [String: Any] {
        [
            "name": nameLabel.stringValue, "summary": summaryLabel.stringValue, "kind": entry.kind,
            "created": createdRow.isHidden ? "" : createdValue.stringValue,
            "modified": modifiedRow.isHidden ? "" : modifiedValue.stringValue,
            "frame": NSStringFromRect(view.frame),
        ]
    }

    /// "TypeScript – 7 KB" (Finder's wording); a package has no size to show without walking it.
    static func summary(of entry: FileEntry) -> String {
        guard !entry.isDirectoryOnDisk, let size = entry.size else { return entry.kind }
        return "\(entry.kind) – \(Formatting.formatSize(size))"
    }
}

/// `NSBrowser` makes a preview's view the document view of its last column and only sets its width, so a view with no
/// height of its own would be invisible: this one is always as tall as the column it sits in.
private final class PreviewContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }


    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        fitToSuperview()
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        fitToSuperview()
    }

    private func fitToSuperview() {
        guard let superview, superview.bounds.height > 0, frame.height != superview.bounds.height else { return }
        setFrameSize(NSSize(width: frame.width, height: superview.bounds.height))
    }
}
