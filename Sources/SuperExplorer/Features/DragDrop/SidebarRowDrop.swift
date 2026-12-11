import AppKit
import SuperExplorerCore
import SwiftUI

/// **What a sidebar row does with a drag (D1)** — the `DropDelegate` the sidebar's rows use (`SidebarDropSeam.delegate`), where a plain
/// `dropDestination` could only say yes after the fact:
///
/// - the row highlights (SwiftUI/AppKit's own `.on` look) only when the drop would do something: not where the items already are, not for
///   a folder onto itself or onto a folder inside it. The items are read from the drag pasteboard, synchronously, so the answer is there
///   while the pointer is still moving;
/// - the cursor says what would happen: a `+` for a copy (⌥, files from another app, another volume), none for a move;
/// - resting on a row opens the folder in the active pane (spring-loading): the same countdown as everywhere (`SpringLoading`).
@MainActor
struct SidebarRowDrop: DropDelegate {
    let folder: URL
    let window: WindowContext

    private var decision: DropDecision { FileDrop.shared.decide(urls: FileDrop.shared.currentDragURLs(), into: folder) }

    func validateDrop(info: DropInfo) -> Bool {
        if case .accept = decision { return true }
        return false
    }

    func dropEntered(info: DropInfo) { SidebarSpring.shared.enter(folder, in: window) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard case .accept(_, let choice) = decision else {
            SidebarSpring.shared.exit(folder)
            return DropProposal(operation: .forbidden)
        }
        // refused-then-allowed (the user pressed a key): the countdown starts when the row takes the drop
        SidebarSpring.shared.enter(folder, in: window)
        return DropProposal(operation: choice.mode == .copy ? .copy : .move)
    }

    func dropExited(info: DropInfo) { SidebarSpring.shared.exit(folder) }

    func performDrop(info: DropInfo) -> Bool {
        SidebarSpring.shared.exit(folder)
        return FileDrop.shared.perform(decision, into: folder, in: window)
    }
}

/// The countdown of a drag resting on a sidebar row, and what the row shows of it (a blink). One at a time: the drag is in one place.
@MainActor
@Observable
final class SidebarSpring {
    static let shared = SidebarSpring()

    enum Phase { case counting, opening }

    /// The row the drag rests on and how far the countdown is (observed by `SidebarSpringBlink`).
    private(set) var folder: URL?
    private(set) var phase: Phase = .counting

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var window: WindowContext?

    private init() {}

    func enter(_ url: URL, in window: WindowContext) {
        guard folder != url else { return }
        cancel()
        let urls = FileDrop.shared.currentDragURLs()
        guard SpringLoading.isEnabled, FileDrop.shared.canSpring(urls: urls, into: url) else { return }
        folder = url
        phase = .counting
        self.window = window
        // a drag runs the run loop in its tracking mode: a timer in the default mode would never fire until the drop
        let timer = Timer(timeInterval: SpringLoading.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func exit(_ url: URL) {
        if folder == url { cancel() }
    }

    private func fire() {
        guard let folder, let window else { return }
        phase = .opening
        FileDrop.shared.springOpened(folder)
        window.model.navigate(window.model.activePane.id, to: folder)
        // the blink lingers a moment, then the countdown can start again on the next row
        timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func cancel() {
        timer?.invalidate()
        timer = nil
        folder = nil
        window = nil
        phase = .counting
    }

    /// What a test may look at.
    var state: [String: Any] { ["folder": folder?.path ?? "", "phase": phase == .counting ? "counting" : "opening"] }
}

/// The blink on a sidebar row: the system's selection colour behind the row while the countdown runs, stronger as it opens.
struct SidebarSpringBlink: View {
    let folder: URL

    var body: some View {
        let spring = SidebarSpring.shared
        if spring.folder == folder {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .selectedContentBackgroundColor).opacity(spring.phase == .opening ? 0.55 : 0.25))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The system's spring-loading settings (System Settings ▸ Accessibility ▸ Pointer Control ▸ Spring-loading delay, and the on/off), for
/// the places AppKit does not count down for us (a SwiftUI row). The AppKit views (`NSSpringLoadingDestination`) get the same from the system.
enum SpringLoading {
    /// Seconds a drag rests on a folder before it opens: the user's setting (the default is half a second). `SE_SPRING_DELAY_MS` shortens it
    /// for tests, `SE_E2E=1` only.
    static var delay: TimeInterval {
        if AppServices.shared.environment.isE2E, let raw = ProcessInfo.processInfo.environment["SE_SPRING_DELAY_MS"], let ms = Double(raw) { return ms / 1000 }
        if let value = UserDefaults.standard.object(forKey: "com.apple.springing.delay") as? Double, value > 0 { return value }
        return 0.5
    }

    static var isEnabled: Bool { (UserDefaults.standard.object(forKey: "com.apple.springing.enabled") as? Bool) ?? true }
}
