import AppKit
import SuperExplorerCore
import SwiftUI

/// What a pane shows instead of its view while its folder cannot be listed (`paneOverrides`, so it is the same in the list, the icons,
/// the columns and the gallery): plain words about why, and an **Open Privacy Settings** button when macOS is what says no.
/// It follows the pane — the folder comes back (access granted, a drive plugged in), another folder is opened, a different error
/// — and the pane puts its real view back by itself when the listing works again.
final class FolderErrorViewController: NSViewController, FocusableContent {
    /// The empty states on screen, for the test driver (`features.access.screens`).
    private static let live = NSHashTable<FolderErrorViewController>.weakObjects()

    let context: PaneContext
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private var loop: ObservationLoop?
    /// What is on screen now.
    private(set) var shown: FolderErrorView?
    private(set) var shownPath: URL?

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        Self.live.add(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        // the background a file list has, as the system draws it: the empty state replaces the pane's view, so it brings the view's
        // background — the content-background MATERIAL, which the wallpaper tints in dark mode exactly like the list's own (a plain
        // `controlBackgroundColor` fill, AppKit's or SwiftUI's, is not tinted: the pane would change colour as the list gave way)
        let root = FolderErrorBackground()
        root.material = .contentBackground
        root.blendingMode = .behindWindow
        root.state = .followsWindowActiveState
        root.setAccessibilityIdentifier("folder-error")
        // like a scroll view: the pane gives this view whatever its strips (launcher bar, groups) leave, and what the SwiftUI content would
        // like to be (its ideal size) must not take part — or the strips above would be stretched instead
        host.sizingOptions = []
        host.setContentHuggingPriority(.init(1), for: .vertical)
        host.setContentHuggingPriority(.init(1), for: .horizontal)
        host.setContentCompressionResistancePriority(.init(1), for: .vertical)
        host.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        host.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: root.topAnchor),
            host.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        view = root
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    isolated deinit { loop?.cancel() }

    /// The keyboard can be here as in any view of a pane: Tab / ⌥⌘→ to a split tab's pane that shows this takes it along (left
    /// behind, the arrows would move the selection of the pane just left, and Tab would stop working).
    var focusTarget: NSView { view }

    override func viewDidAppear() {
        super.viewDidAppear()
        // only when nobody has the keyboard (the view that had it was just replaced): a field being typed in keeps it
        if context.isActivePane, let window = view.window, window.firstResponder === window { window.makeFirstResponder(view) }
    }

    private func update() {
        guard let pane = context.model.pane(context.paneID) else { return }
        // read here so the loop runs again when the pane's state changes (a different folder, the listing worked after all)
        guard case .failed(let raw, _) = context.model.paneEntries(context.paneID).loadState else { return }
        let described = Self.describe(path: pane.path, rawMessage: raw)
        shownPath = pane.path
        guard described != shown else { return }
        shown = described
        let paneID = context.paneID
        let window = context.window
        host.rootView = AnyView(
            FolderErrorContent(error: described) {
                CommandDispatcher.shared.run(commandID: AccessFeature.openPrivacySettings, in: window.commandContext(paneID: paneID))
            })
    }

    /// The words for the folder `path`, which failed to list (the listing knows the `errno`).
    static func describe(path: URL, rawMessage: String) -> FolderErrorView {
        let environment = AppServices.shared.environment
        return describeFolderError(
            path: path.path, code: AppServices.shared.directories.cached(path)?.failurePosix, rawMessage: rawMessage,
            home: environment.home.path, volumes: ["/Volumes"] + [environment.volumesDir?.path].compactMap { $0 })
    }

    /// How many folders were listed again because the app came forward (the test driver).
    private(set) static var rechecks = 0

    /// The app came forward — the user may be back from System Settings, where access was given. That changes nothing on disk, so
    /// no watcher reports it: every empty state on screen that is about access (macOS said no, or the folder did) lists its folder
    /// again. A folder that is gone is not asked about: `Features/Vanished` looks after it.
    static func recheckAccess() {
        for controller in live.allObjects {
            guard let shown = controller.shown, shown.kind == .protected || shown.kind == .denied, let path = controller.shownPath,
                controller.viewIfLoaded?.window != nil
            else { continue }
            rechecks += 1
            AppServices.shared.directories.refresh(path)
        }
    }

    /// For the test driver: every empty state that is up.
    static var testScreens: [[String: Any]] {
        live.allObjects.compactMap { controller -> [String: Any]? in
            guard let error = controller.shown, controller.viewIfLoaded?.window != nil else { return nil }
            return [
                "paneID": controller.context.paneID.raw, "path": controller.shownPath?.path ?? "", "kind": error.kind.rawValue,
                "symbol": error.symbol, "title": error.title, "message": error.message, "hint": error.hint ?? NSNull(),
                "technical": error.technical ?? NSNull(), "privacy": error.privacy?.rawValue ?? NSNull(),
            ]
        }
    }
}

/// The empty state's background: it can hold the keyboard for its pane, and is no stop of the window's key-view loop.
private final class FolderErrorBackground: NSVisualEffectView {
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
}
