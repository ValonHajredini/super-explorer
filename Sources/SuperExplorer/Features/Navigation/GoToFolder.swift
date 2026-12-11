import AppKit
import SuperExplorerCore

/// Go to Folder (⇧⌘G, Finder's): a sheet to type or paste a path. `~` expands, a pasted file path opens its folder with the file
/// selected, and a list suggests matching subfolders while you type (↓ / ↑ move, Tab or → complete, a click picks). Enter goes
/// exactly where you typed (Q2.12) — `PathEntryModel` keeps late answers from changing that. The path bar's own field (⌘L) is
/// the same typing, in place.
enum GoToFolder {
    static func present(in context: CommandContext) {
        guard let window = context.window.window, window.attachedSheet == nil else { return }
        let sheet = GoToFolderViewController(context: context)
        (window.contentViewController ?? window.windowController?.contentViewController)?.presentAsSheet(sheet)
    }
}

final class GoToFolderViewController: NSViewController, NSTextFieldDelegate {
    private let context: CommandContext
    private let field = NSTextField()
    private let errorLabel = NSTextField(labelWithString: "")
    private let suggestions: PathSuggestionList
    private var listHeight: NSLayoutConstraint!
    private let goButton = NSButton(title: String(localized: "Go"), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)
    private let model: PathEntryModel

    init(context: CommandContext) {
        self.context = context
        let services = context.services
        suggestions = PathSuggestionList(
            style: .inset, identifierPrefix: "gotofolder.suggestion:", listID: "gotofolder.list", icons: services.icons)
        model = PathEntryModel(
            home: services.environment.home, suggestDelayMilliseconds: services.environment.suggestDelayMilliseconds,
            currentFolder: { [paneID = context.paneID, window = context.window] in window.commandContext(paneID: paneID).path })
        super.init(nibName: nil, bundle: nil)
        model.liveText = { [weak self] in self?.liveText ?? "" }
        model.setText = { [weak self] text in self?.write(text) }
        model.onListChange = { [weak self] in self?.showList() }
        model.onError = { [weak self] message in self?.setError(message) }
        model.onResolved = { [weak self] result in self?.finish(result) }
        suggestions.onPick = { [weak model] folder in model?.pick(folder) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: view

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Go to the folder:"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        field.placeholderString = String(localized: "~/Documents")
        field.stringValue = Self.initialText(for: context.pane.path)
        field.delegate = self
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingHead
        field.cell?.sendsActionOnEndEditing = false
        Self.identify(field, "gotofolder.field", label: String(localized: "Folder path"))
        (field.cell as? NSTextFieldCell)?.usesSingleLineMode = true

        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        errorLabel.lineBreakMode = .byTruncatingMiddle
        errorLabel.isHidden = true
        Self.identify(errorLabel, "gotofolder.error")

        let scroll = suggestions.scrollView
        scroll.isHidden = true

        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        Self.identify(cancelButton, "gotofolder.cancel", label: String(localized: "Cancel"))
        goButton.keyEquivalent = "\r"
        goButton.target = self
        goButton.action = #selector(goPressed(_:))
        Self.identify(goButton, "gotofolder.go", label: String(localized: "Go"))
        let buttons = NSStackView(views: [NSView(), cancelButton, goButton])
        buttons.orientation = .horizontal
        buttons.spacing = 12

        let stack = NSStackView(views: [title, field, errorLabel, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: scroll)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        for row in [field, errorLabel, scroll, buttons] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }

        let root = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        listHeight.isActive = true
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.widthAnchor.constraint(equalToConstant: 480),
        ])
        view = root
        view.setAccessibilityIdentifier("gotofolder")
    }

    /// A control is seen by accessibility through its cell: the identifier goes on both (a test finds controls by it).
    static func identify(_ control: NSControl, _ id: String, label: String? = nil) {
        control.setAccessibilityIdentifier(id)
        control.cell?.setAccessibilityIdentifier(id)
        if let label {
            control.setAccessibilityLabel(label)
            control.cell?.setAccessibilityLabel(label)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)  // the whole path is selected: typing replaces it, an arrow edits it
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        model.cancel()
    }

    /// The text the sheet opens with: the folder the pane is in, with a trailing slash so typing continues inside it.
    static func initialText(for folder: URL) -> String { PathInput.completion(for: folder) }

    // MARK: the field

    private var liveText: String { field.currentEditor()?.string ?? field.stringValue }

    private func write(_ text: String) {
        field.stringValue = text
        if let editor = field.currentEditor() { editor.selectedRange = NSRange(location: (text as NSString).length, length: 0) }
    }

    func controlTextDidChange(_ obj: Notification) { model.textChanged() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let text = textView.string
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            model.enter(text: text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        case #selector(NSResponder.moveDown(_:)):
            return model.arrow(1, text: text)
        case #selector(NSResponder.moveUp(_:)):
            return model.arrow(-1, text: text)
        case #selector(NSResponder.insertTab(_:)):
            return model.tab(text: text)
        case #selector(NSResponder.moveRight(_:)):
            let atEnd = textView.selectedRange.length == 0 && textView.selectedRange.location == (text as NSString).length
            return model.rightArrow(text: text, caretAtEnd: atEnd)
        default:
            return false
        }
    }

    @objc private func goPressed(_ sender: Any?) { model.enter(text: liveText) }
    @objc private func cancel(_ sender: Any?) { close() }

    private func close() { presentingViewController?.dismiss(self) }

    // MARK: showing state

    private func finish(_ result: PathInput.Resolution) {
        let ctx = context
        close()
        switch result {
        case .folder(let url): ctx.model.navigate(ctx.paneID, to: url)
        case .file(let dir, let file): ctx.model.navigate(ctx.paneID, to: dir, select: [file])
        case .failure: break
        }
    }

    private func setError(_ message: String?) {
        errorLabel.stringValue = message ?? ""
        errorLabel.isHidden = message == nil
        if message != nil { view.window?.makeFirstResponder(field) }
    }

    private func showList() {
        suggestions.show(model.list, highlight: model.highlight)
        let height = suggestions.preferredHeight
        suggestions.scrollView.isHidden = height == 0
        listHeight.constant = height
    }
}
