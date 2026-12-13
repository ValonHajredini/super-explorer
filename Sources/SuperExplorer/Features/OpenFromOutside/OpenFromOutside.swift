import AppKit
import SuperExplorerCore

/// Folders handed to Super Explorer from outside (R1; Hap's E14.5): dropped on the Dock icon, `open -a "Super Explorer" <path>`,
/// Finder ▸ Open With ▸ Super Explorer, or anything else that ends in `application(_:open:)`. They open as NEW TABS of the front
/// window (X9: but a folder TAKEN OVER from Finder opens as a new window) (a file: its folder, the file selected; several paths: several tabs, the last one showing); with no window open a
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
    /// `onOpened` of deliveries that wait in the queue (the app is still launching): run once they have opened.
    private var waitingOpened: [@MainActor () -> Void] = []

    /// What AppKit hands to `application(_:open:)`. `inNewWindow`: a folder taken over from Finder (X9) opens in a window of its own —
    /// or, when a window already shows exactly that folder, that window comes forward — instead of as a tab. `replacing`: the other
    /// app's window the new one takes the place of (X10: Finder's), its frame and its place in the window stack.
    /// `onOpened` runs once the paths have opened (the window is on screen): the takeover closes Finder's window then, underneath ours.
    /// `onNothingToOpen` runs instead when none of the paths could be opened (gone, not readable): Finder keeps its window.
    func receive(
        _ urls: [URL], inNewWindow: Bool = false, replacing: ReplacedWindow? = nil, onOpened: (@MainActor () -> Void)? = nil,
        onNothingToOpen: (@MainActor () -> Void)? = nil
    ) {
        guard !urls.isEmpty else { return }
        let previous = chain
        chain = Task { [weak self] in
            await previous?.value
            var targets = await OpenPaths.classifyOffMain(urls)
            for index in targets.indices {
                if inNewWindow { targets[index].inNewWindow = true }
                targets[index].replacing = replacing
            }
            if targets.isEmpty { onNothingToOpen?() }
            self?.submit(targets, from: urls, onOpened: onOpened)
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
        let opened = waitingOpened
        waitingOpened = []
        for callback in opened { callback() }
    }

    private func submit(_ targets: [OpenTarget], from urls: [URL], onOpened: (@MainActor () -> Void)? = nil) {
        if recordsBatches {
            batches.append([
                "urls": urls.map(\.path),
                "targets": targets.map {
                    [
                        "folder": $0.folder.path, "select": $0.select?.path ?? NSNull(), "newWindow": $0.inNewWindow,
                        "replacing": $0.replacing?.number ?? NSNull(),
                    ] as [String: Any]
                },
                "queued": !queue.isReady,
            ])
        }
        let now = queue.submit(targets)
        if !now.isEmpty {
            open(now)
            onOpened?()
        } else if !targets.isEmpty, let onOpened {
            waitingOpened.append(onOpened)   // the app is still launching: they open (and this runs) once the session is back
        }
    }

    /// One tab per target, each right after the one before it (so they stand in the order given), the last one showing. With no window
    /// open the first target opens a window and the rest are its tabs.
    private func open(_ targets: [OpenTarget]) {
        let windows = AppServices.shared.windows
        var anchor = windows.focused.map { windows.selectedTab(of: $0) }
        for (index, target) in targets.enumerated() {
            let isLast = index == targets.count - 1
            if target.inNewWindow {
                anchor = openWindow(for: target, from: anchor)
                continue
            }
            anchor = WindowManager.openTab(at: target.folder, from: anchor, select: target.select.map { [$0] } ?? [], activate: isLast)
        }
    }

    /// Finder's rule for a folder it is asked to open: a window whose shown folder is exactly this one comes to the front; otherwise a
    /// new window opens on it (cascaded from the window it was opened beside).
    private func openWindow(for target: OpenTarget, from anchor: BrowserWindowController?) -> BrowserWindowController {
        let key = ExpectedFinderPaths.key(target.folder.path)
        let windows = AppServices.shared.windows
        for group in windows.tabGroups {
            guard let first = group.first else { continue }
            let shown = windows.selectedTab(of: first)
            guard ExpectedFinderPaths.key(shown.context.model.activePane.path.path) == key else { continue }
            if shown.window?.isMiniaturized == true { shown.window?.deminiaturize(nil) }   // Finder shows a minimised window again too
            WindowManager.show(shown)
            if target.replacing != nil, let window = shown.window { TakeoverFocus.keep(window) }   // X10b
            return shown
        }
        return WindowManager.openWindow(
            at: target.folder, from: anchor, select: target.select.map { [$0] } ?? [], replacing: target.replacing)
    }

    // MARK: test driver

    var testState: [String: Any] {
        ["ready": queue.isReady, "pending": queue.pending.count, "batches": batches]
    }
}
