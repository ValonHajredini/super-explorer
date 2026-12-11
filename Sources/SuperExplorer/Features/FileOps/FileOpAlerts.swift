import AppKit
import SuperExplorerCore

/// Every question and every failure of the file operations is a stock `NSAlert` sheet on the window it belongs to, in plain words
/// ("“a.txt” couldn’t be moved to the Trash." + why). One at a time per window (AppKit queues the rest).
///
/// Test seam: the driver cannot click a sheet (it is another window), so the sheet showing is reported in `testState`
/// (`features.fileops.alert`) and the commands `fileops.alert.button-1…3` press its buttons — the same `endSheet` the click does.
final class FileOpAlerts {
    static let shared = FileOpAlerts()

    struct Shown {
        let title: String
        let detail: String
        let buttons: [String]
        fileprivate let alert: NSAlert
        fileprivate let window: NSWindow
    }

    /// The sheets that are up or queued, oldest first.
    private(set) var shown: [Shown] = []
    /// Every alert ever shown in this run (e2e asserts on what was said, even after it was dismissed).
    private(set) var history: [(title: String, detail: String)] = []

    /// Show `title` / `detail` as a sheet on `window` with `buttons` (the first is the default; the last answers Esc when there
    /// are two or more, unless `escapeIsLast` is false — a question whose two answers both do something has no Esc). `completion`
    /// gets the index of the pressed button.
    func show(
        title: String, detail: String = "", buttons: [String] = ["OK"], escapeIsLast: Bool = true, style: NSAlert.Style = .warning,
        on window: NSWindow?, completion: @escaping (Int) -> Void = { _ in }
    ) {
        guard let window else {
            completion(0)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = detail
        for (i, button) in buttons.enumerated() {
            let b = alert.addButton(withTitle: button)
            if escapeIsLast, i == buttons.count - 1, buttons.count > 1 { b.keyEquivalent = "\u{1B}" }
        }
        let item = Shown(title: title, detail: detail, buttons: buttons, alert: alert, window: window)
        shown.append(item)
        history.append((title, detail))
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.shown.removeAll { $0.alert === alert }
            completion(max(0, response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue))
        }
    }

    /// The failures of an operation as one alert on `window`.
    func showFailures(_ failures: [FileOpFailure], action: FileOpAction, on window: NSWindow?) {
        guard !failures.isEmpty else { return }
        let text = FileOpMessages.alert(for: failures, action: action)
        show(title: text.title, detail: text.detail, on: window)
    }

    /// Press button `index` (0-based) of the oldest sheet — what a click does. `false` when no sheet is up.
    @discardableResult
    func press(_ index: Int) -> Bool {
        guard let item = shown.first(where: { $0.alert.window.sheetParent != nil }) ?? shown.first, index < item.buttons.count else { return false }
        item.window.endSheet(
            item.alert.window,
            returnCode: NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + index))
        return true
    }

    var testState: [String: Any]? {
        guard let first = shown.first else { return nil }
        return ["title": first.title, "detail": first.detail, "buttons": first.buttons]
    }
}
