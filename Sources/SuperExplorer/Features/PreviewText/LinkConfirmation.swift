import AppKit
import SuperExplorerCore

/// What a click on a link in a rendered Markdown file does: it asks. A preview is a picture of the file, not a browser, so the page
/// is never opened on its own; the user chooses to open the address in their browser or to copy it (or does neither). The question
/// is a native alert sheet showing the whole address, because that is what a link's own text hides.
enum LinkConfirmation {
    enum Outcome: String {
        case asking, opened, copied, cancelled
    }

    /// The last link that was clicked and what became of it (the test state), and every address that was opened.
    private(set) static var last: (url: String, outcome: Outcome)?
    private(set) static var opened: [String] = []

    static func ask(_ url: URL, in window: NSWindow?) {
        let address = url.absoluteString
        last = (address, .asking)
        PlainAlert.present(
            on: window, title: String(localized: "Open this link in your browser?"), detail: address,
            buttons: [String(localized: "Open in Browser"), String(localized: "Copy Link"), String(localized: "Cancel")], style: .informational
        ) { choice in
            switch choice {
            case 0:
                last = (address, .opened)
                opened.append(address)
                // an e2e app launches nothing (a test must not open the developer's browser)
                if !AppServices.shared.environment.isE2E { NSWorkspace.shared.open(url) }
            case 1:
                last = (address, .copied)
                let board = ClipboardState.shared.pasteboard  // the general pasteboard; a private one under e2e
                board.clearContents()
                board.setString(address, forType: .string)
            default:
                last = (address, .cancelled)
            }
        }
    }
}
