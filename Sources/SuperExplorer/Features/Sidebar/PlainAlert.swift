import AppKit

/// A native alert sheet (`NSAlert`) in plain words: what happened, what to do, one button per choice (the first is the
/// default, Return; a button titled "Cancel" answers Esc). The driver cannot see a sheet's controls, so what is on screen is
/// also in `current`, which the test state reports, and Return / Esc reach the sheet through the driver's `key`.
enum PlainAlert {
    struct Snapshot: Equatable {
        var title: String
        var detail: String
        var buttons: [String]
    }

    /// The alert that is up right now, if any.
    private(set) static var current: Snapshot?
    private static var alert: NSAlert?

    /// Click button `index` of the alert that is up (what the user does with the mouse or the keyboard). False when none is up.
    @discardableResult
    static func press(_ index: Int) -> Bool {
        guard let alert, alert.buttons.indices.contains(index) else { return false }
        alert.buttons[index].performClick(nil)
        return true
    }

    /// Shows the alert as a sheet on `window` (a window-modal dialog when there is none); `completion` gets the index
    /// of the button that was pressed.
    static func present(
        on window: NSWindow?, title: String, detail: String, buttons: [String], style: NSAlert.Style = .warning,
        completion: @escaping @MainActor (Int) -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = detail
        for button in buttons { alert.addButton(withTitle: button) }
        current = Snapshot(title: title, detail: detail, buttons: buttons)
        Self.alert = alert
        let finish: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            current = nil
            Self.alert = nil
            completion(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        }
        if let window {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { finish(response) } }
        } else {
            finish(alert.runModal())
        }
    }
}
