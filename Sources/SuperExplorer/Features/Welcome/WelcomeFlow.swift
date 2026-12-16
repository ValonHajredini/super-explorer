import AppKit
import Observation
import SuperExplorerCore

/// What the Welcome window is doing: which step, and step 5's folder questions. One per app (the window is one per app).
@MainActor
@Observable
final class WelcomeFlow {
    static let shared = WelcomeFlow()

    private(set) var step: WelcomeStep = .welcome
    /// The window was opened by the first-run rule (not by Help ▸ Welcome): walks are held while it is open, and Start Exploring starts the
    /// checklist.
    private(set) var isFirstRunPresentation = false

    // Step 5: "Allow Access…"
    /// What macOS said for each folder asked about, by name (Desktop, Documents, Downloads).
    private(set) var access: [String: FolderAccessAnswer] = [:]
    /// The folder being asked about right now (macOS's question is up), or `nil`.
    private(set) var asking: String?
    /// How many times the three questions were asked to the end (the test driver).
    private(set) var asksDone = 0

    @ObservationIgnored var probe: any FolderAccessProbe = SystemFolderAccess()
    /// The window's own closing (set by the window controller).
    @ObservationIgnored var close: () -> Void = {}
    @ObservationIgnored private var askTask: Task<Void, Never>?

    var isAsking: Bool { asking != nil }
    /// "Open Privacy Settings…" shows when a folder was refused.
    var anyRefused: Bool { access.values.contains(.refused) }

    // MARK: steps

    /// A fresh run through the steps (the window is shown).
    func begin(firstRun: Bool) {
        step = .welcome
        isFirstRunPresentation = firstRun
        access = [:]
        asking = nil
    }

    func next() { if let next = step.next { step = next } }
    func back() { if let previous = step.previous { step = previous } }

    /// Return: Continue, and "Start Exploring" on the last step.
    func continueOrStart() {
        if step.isLast { startExploring() } else { next() }
    }

    /// Skip, Esc, ⌘W and the red button: no checklist, nothing else changes.
    func skip() { close() }

    /// **Start Exploring**: the checklist begins (its capsule shows once the window is gone).
    func startExploring() {
        WelcomeStore.shared.updateChecklist { $0.start() }
        close()
    }

    // MARK: step 5 — Allow Access…

    /// Ask for the three folders one after the other, off the main thread: reading a protected folder is what makes macOS ask, and the read
    /// waits for the answer. Never before the button.
    func allowAccess(home: URL) {
        guard askTask == nil else { return }
        let folders = WelcomeFolders.urls(home: home)
        let probe = probe
        access = [:]
        askTask = Task { [weak self] in
            for folder in folders {
                guard let self else { return }
                self.asking = folder.lastPathComponent
                let answer = await Self.ask(probe, folder)
                if Task.isCancelled { return }
                self.access[folder.lastPathComponent] = answer
            }
            guard let self else { return }
            self.asking = nil
            self.asksDone += 1
            self.askTask = nil
            // panes that said "no access" list again now
            FolderErrorViewController.recheckAccess()
        }
    }

    @concurrent
    private static func ask(_ probe: any FolderAccessProbe, _ folder: URL) async -> FolderAccessAnswer { probe.read(folder) }

    func windowClosed() {
        askTask?.cancel()
        askTask = nil
        asking = nil
    }
}
