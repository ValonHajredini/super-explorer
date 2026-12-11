import AppKit

/// Opens the transfers popover by itself when the first transfer becomes visible (like Safari's downloads list), in the window that
/// started it, and takes it down when none is left. Whatever the user does with it in between (closing it, opening it again) is theirs.
@MainActor
final class TransferUIController {
    static let shared = TransferUIController()

    private var loop: ObservationLoop?
    private var lastVisibleCount = 0

    func start() {
        guard loop == nil else { return }
        loop = ObservationLoop { [weak self] in self?.visibleChanged() }
    }

    private func visibleChanged() {
        let shown = TransferCenter.shared.visible
        defer { lastVisibleCount = shown.count }
        if shown.isEmpty {
            TransferPopover.existing?.close()
        } else if lastVisibleCount == 0 {
            open(from: shown[0].window)
        }
    }

    /// The button may not be in its window yet (it was hidden until this very moment): ask for a second or so.
    private func open(from window: NSWindow?) {
        Task { @MainActor in
            for _ in 0..<20 {
                if TransferCenter.shared.visible.isEmpty { return }
                if TransferPopover.existing?.isShown == true { return }
                if let button = TransferToolbarButton.button(for: window), button.window != nil {
                    TransferPopover.shared.show(from: button)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
}
