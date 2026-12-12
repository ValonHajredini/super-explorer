import AppKit
import SuperExplorerCore

/// Folders handed to Super Explorer from outside (R1; Hap's E14.5): dropped on the Dock icon, `open -a "Super Explorer" <path>`,
/// Finder ▸ Open With ▸ Super Explorer, or anything else that ends in `application(_:open:)`. They open as NEW TABS of the front
/// window (a file: its folder, the file selected; several paths: several tabs, the last one showing); with no window open a
/// window opens for them.
///
/// What the paths mean is Core's (`OpenPaths.classify`: real path, folder / file → parent + selection / missing → skipped, at most
/// 30). What is left here is WHEN: `application(_:open:)` can arrive while the app is still launching, before the session (N2) has
/// put its windows back — those wait in `OpenQueue` until `sessionRestored()`, then open in the order they came.
@MainActor
final class OpenFromOutside {
    static let shared = OpenFromOutside()

    private var queue = OpenQueue()
    /// Classifying happens off the main thread; deliveries are chained so they open in the order they arrived.
    private var chain: Task<Void, Never>?
    /// For the test driver: what was handed over and what became of it. Kept only under e2e — an app that runs for weeks must not
    /// remember every path it was ever handed.
    private(set) var batches: [[String: Any]] = []
    private let recordsBatches = AppServices.shared.environment.isE2E

    /// What AppKit hands to `application(_:open:)`.
    func receive(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let previous = chain
        chain = Task { [weak self] in
            await previous?.value
            let targets = await OpenPaths.classifyOffMain(urls)
            self?.submit(targets, from: urls)
        }
    }

    /// The launch is over: the saved windows are back, so what arrived on the way opens now. Called by the app delegate right after the
    /// session was restored; one more turn of the run loop first, so what the restore itself leaves for the next turn (it puts the
    /// window that was in front in front again) has happened and cannot take the new tab's place.
    func sessionRestored() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func flush() {
        let waiting = queue.markReady()
        if !waiting.isEmpty { open(waiting) }
    }

    private func submit(_ targets: [OpenTarget], from urls: [URL]) {
        if recordsBatches {
            batches.append([
                "urls": urls.map(\.path),
                "targets": targets.map { ["folder": $0.folder.path, "select": $0.select?.path ?? NSNull()] as [String: Any] },
                "queued": !queue.isReady,
            ])
        }
        let now = queue.submit(targets)
        if !now.isEmpty { open(now) }
    }

    /// One tab per target, each right after the one before it (so they stand in the order given), the last one showing. With no window
    /// open the first target opens a window and the rest are its tabs.
    private func open(_ targets: [OpenTarget]) {
        let windows = AppServices.shared.windows
        var anchor = windows.focused.map { windows.selectedTab(of: $0) }
        for (index, target) in targets.enumerated() {
            let isLast = index == targets.count - 1
            anchor = WindowManager.openTab(at: target.folder, from: anchor, select: target.select.map { [$0] } ?? [], activate: isLast)
        }
    }

    // MARK: test driver

    var testState: [String: Any] {
        ["ready": queue.isReady, "pending": queue.pending.count, "batches": batches]
    }
}
