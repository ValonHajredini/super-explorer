import AppKit

/// What the preview shows for a PDF that needs a password: a lock, "This PDF is locked" and a password field with an Unlock button.
/// The password lives in the field only: it is read once to try it, the field is emptied at once, and it is never stored, logged or
/// kept — every selection of the file asks again.
final class PDFLockView: NSView, NSTextFieldDelegate {
    /// The user pressed Unlock / Return with this password. Return whether it opened the document.
    var tryPassword: ((String) -> Bool)?

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: String(localized: "This PDF is locked"))
    private let detail = NSTextField(wrappingLabelWithString: String(localized: "Enter its password to preview it."))
    private let field = NSSecureTextField()
    private let button = NSButton(title: String(localized: "Unlock"), target: nil, action: nil)
    private let failure = NSTextField(wrappingLabelWithString: "")

    var hasFailure: Bool { !failure.isHidden }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        setAccessibilityIdentifier("preview.pdf.lock")

        icon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Locked"))
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)

        title.font = .preferredFont(forTextStyle: .headline)
        title.alignment = .center
        title.setAccessibilityIdentifier("preview.pdf.lock-title")

        detail.font = .preferredFont(forTextStyle: .callout)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        field.placeholderString = String(localized: "Password")
        field.setAccessibilityLabel(String(localized: "Password"))
        field.setAccessibilityIdentifier("preview.pdf.password")
        field.delegate = self
        field.target = self
        field.action = #selector(unlock)
        field.isAutomaticTextCompletionEnabled = false
        field.controlSize = .regular

        button.bezelStyle = .push
        button.keyEquivalent = ""  // Return goes through the field; a default button would also bind Return in the whole window
        button.target = self
        button.action = #selector(unlock)
        button.setAccessibilityIdentifier("preview.pdf.unlock")
        button.isEnabled = false

        failure.font = .preferredFont(forTextStyle: .callout)
        failure.textColor = .systemRed
        failure.alignment = .center
        failure.isHidden = true
        failure.setAccessibilityIdentifier("preview.pdf.lock-error")

        let stack = NSStackView(views: [icon, title, detail, field, button, failure])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(12, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            field.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            failure.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// A fresh lock screen (a new file, or the same one after a wrong try that the user left).
    func reset() {
        field.stringValue = ""
        failure.isHidden = true
        button.isEnabled = false
    }

    func controlTextDidChange(_ obj: Notification) {
        button.isEnabled = !field.stringValue.isEmpty
        if !failure.isHidden { failure.isHidden = true }
    }

    @objc private func unlock() {
        let password = field.stringValue
        guard !password.isEmpty else { return }
        field.stringValue = ""  // the password is gone from the screen and from this view before anything else happens
        button.isEnabled = false
        if tryPassword?(password) != true {
            failure.stringValue = String(localized: "That password isn’t right.")
            failure.isHidden = false
            window?.makeFirstResponder(field)
        }
    }
}
