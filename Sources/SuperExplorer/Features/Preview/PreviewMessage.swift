import AppKit

/// What a renderer shows when it cannot show its file (damaged, unsupported, unreadable): one plain sentence, centred, in the
/// secondary label colour — the same words and look in every renderer ("This image can’t be shown. It may be damaged or
/// unsupported."). A renderer never throws and never leaves its area blank: it puts this in the middle of its view.
enum PreviewMessage {
    /// A wrapping label for `text`, ready to be centred in the renderer's view (hidden until the renderer says something).
    static func label(_ text: String = "") -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.font = .preferredFont(forTextStyle: .callout)
        // on the control and on its cell: the accessibility tree (VoiceOver, the test driver) shows an AppKit control through its cell
        label.setAccessibilityIdentifier("preview.message")
        label.cell?.setAccessibilityIdentifier("preview.message")
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    /// `label` centred in `view` with a margin, and kept narrower than it.
    static func center(_ label: NSTextField, in view: NSView) {
        if label.superview !== view { view.addSubview(label) }
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
        ])
    }
}
