import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

/// The preview column of a selected file, as Finder's: a big picture, then — leading-aligned, as Finder sets them — the name,
/// "Kind – size" and Information (dates). The picture is the file's Quick Look thumbnail at its own proportions
/// (`ThumbnailService`, V1), the file's icon until it arrives and for what Quick Look cannot draw.
/// `NSBrowser` makes its view the last column and sizes it with the other columns. Stock AppKit controls only (an image
/// view, text fields, a separator) so it reads in the system's colours and fonts.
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
    /// The thumbnail being made for `entry`; cancelled when another file takes the preview (the request leaves Quick Look's queue).
    private var thumbnailTask: Task<Void, Never>?
    private(set) var showsThumbnail = false

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }


    override func loadView() {
        let container = PreviewContainerView()
        container.setAccessibilityIdentifier("column-view.preview")
        container.setAccessibilityLabel(String(localized: "Preview"))

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.imageAlignment = .alignCenter
        picture.setAccessibilityElement(false)
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            picture.heightAnchor.constraint(equalToConstant: Self.pictureSize),
        ])

        nameLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        nameLabel.alignment = .natural
        nameLabel.isSelectable = true
        nameLabel.setAccessibilityIdentifier("column-view.preview.name")
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.alignment = .natural
        summaryLabel.isSelectable = true
        summaryLabel.setAccessibilityIdentifier("column-view.preview.summary")

        let header = NSTextField(labelWithString: String(localized: "Information"))
        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let divider = NSBox()
        divider.boxType = .separator

        configure(row: createdRow, title: String(localized: "Created"), value: createdValue, id: "created")
        configure(row: modifiedRow, title: String(localized: "Modified"), value: modifiedValue, id: "modified")

        let titleBlock = NSStackView(views: [nameLabel, summaryLabel])
        titleBlock.orientation = .vertical
        titleBlock.alignment = .leading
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
        loadPicture(of: entry, anotherFile: reloadPicture)
        nameLabel.stringValue = entry.name
        summaryLabel.stringValue = Self.summary(of: entry)
        createdRow.isHidden = entry.created == nil
        modifiedRow.isHidden = entry.modified == nil
        createdValue.stringValue = entry.created.map { Formatting.formatDate($0) } ?? ""
        modifiedValue.stringValue = entry.modified.map { Formatting.formatDate($0) } ?? ""
        view.setAccessibilityLabel(String(localized: "Preview of \(entry.name)"))
    }

    /// The icon at once (another file took the preview), then the Quick Look thumbnail when there is one. The same file with new
    /// contents keeps its picture until the new one is ready — no flash of the icon in between.
    private func loadPicture(of entry: FileEntry, anotherFile: Bool) {
        thumbnailTask?.cancel()
        if anotherFile {
            picture.image = AppServices.shared.icons.icon(for: entry, size: Self.pictureSize)
            showsThumbnail = false
        }
        thumbnailTask = Task { [weak self] in
            let thumbnail = await ThumbnailService.shared.thumbnail(for: entry, size: Self.pictureSize, style: Self.pictureStyle(of: entry))
            guard !Task.isCancelled, let self, let thumbnail, self.entry.url == entry.url else { return }
            self.picture.image = thumbnail.image
            self.showsThumbnail = true
        }
    }

    /// A photo or a film is its own picture, at its own proportions; anything else is drawn the way Finder draws its icon — a
    /// page with its text on it — because the bare contents of a short text file are a white sheet nobody can see.
    static func pictureStyle(of entry: FileEntry) -> ThumbnailStyle {
        guard let type = entry.contentTypeIdentifier.flatMap({ UTType($0) }) else { return .icon }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent) ? .content : .icon
    }

    /// Another file takes the preview column: nobody waits for this one's thumbnail any more.
    func stopWork() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }

    /// What the preview says, for the test driver.
    var testState: [String: Any] {
        [
            "name": nameLabel.stringValue, "summary": summaryLabel.stringValue, "kind": entry.kind,
            "created": createdRow.isHidden ? "" : createdValue.stringValue,
            "modified": modifiedRow.isHidden ? "" : modifiedValue.stringValue,
            "frame": NSStringFromRect(view.frame), "thumbnail": showsThumbnail,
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
