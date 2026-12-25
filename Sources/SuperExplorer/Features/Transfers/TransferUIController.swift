import AppKit
import SuperExplorerCore

/// Takes the transfers popover down when no transfer is left to show.
///
/// It does NOT open it: a transfer that is shown makes the ring appear in the toolbar, and the list is one click (or Window ▸ Show
/// Transfers) away — what Safari does for a download. A popover that opened by itself 0.4 s after ⌘V would become the key window under
/// the user's hands: the arrow keys and the letters typed to go on working in the list would land in it, and the next click would only
/// close it.
@MainActor
final class TransferUIController {
    static let shared = TransferUIController()

    private var loop: ObservationLoop?

    func start() {
        guard loop == nil else { return }
        loop = ObservationLoop { [weak self] in self?.visibleChanged() }
    }

    private func visibleChanged() {
        let center = TransferCenter.shared
        if center.visible.isEmpty, center.questions.isEmpty { TransferPopover.existing?.close() }
    }
}
