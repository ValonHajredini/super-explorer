import AppKit
import SuperExplorerCore

/// Opens and keeps the Get Info windows: one per item (⌘I on an item that already has one brings it forward, as in Finder), staggered
/// when several open at once, and — past ten items — a question first.
final class GetInfoCoordinator {
    static let shared = GetInfoCoordinator()

    /// More items than this and ⌘I asks before opening that many windows ("Do you want to open 15 info windows?").
    static let askAbove = 10

    private(set) var controllers: [GetInfoWindowController] = []
    private var cascadePoint = NSPoint.zero
    /// How many questions about "too many windows" were asked (the driver reports it).
    private(set) var questionsAsked = 0

    private init() {}

    // MARK: opening

    /// ⌘I: one window per item. Over ten items it asks whether to open them all or one summary window instead.
    func open(_ urls: [URL], askingOn window: NSWindow?) {
        var seen = Set<URL>()
        let unique = urls.map(\.fileNormalized).filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return }
        guard unique.count > Self.askAbove else {
            openEach(unique)
            return
        }
        questionsAsked += 1
        let count = unique.count
        FileOpAlerts.shared.show(
            title: String(localized: "Do you want to open \(count) info windows?"),
            detail: String(localized: "You can also see the \(count) items together in one summary window."),
            buttons: [String(localized: "Open \(count) Windows"), String(localized: "Show Summary"), String(localized: "Cancel")],
            style: .informational, on: window
        ) { [weak self] button in
            switch button {
            case 0: self?.openEach(unique)
            case 1: self?.openSummary(unique)
            default: break
            }
        }
    }

    /// One window per item, each in front of the last, down and to the right of it.
    func openEach(_ urls: [URL]) {
        for url in urls {
            if let existing = controllers.first(where: { $0.targets == [url] }) {
                existing.window?.makeKeyAndOrderFront(nil)
            } else {
                show(GetInfoWindowController(urls: [url], coordinator: self))
            }
        }
    }

    /// ⌃⌘I: one window for the whole selection (Finder's Show Summary Info).
    func openSummary(_ urls: [URL]) {
        let normalized = urls.map(\.fileNormalized)
        if let existing = controllers.first(where: { $0.targets == normalized }) {
            existing.window?.makeKeyAndOrderFront(nil)
        } else {
            show(GetInfoWindowController(urls: normalized, coordinator: self))
        }
    }

    private func show(_ controller: GetInfoWindowController) {
        guard let window = controller.window else { return }
        let isFirst = controllers.isEmpty
        controllers.append(controller)
        if isFirst {
            window.center()
            cascadePoint = .zero
        }
        cascadePoint = window.cascadeTopLeft(from: cascadePoint)
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: closing

    func closed(_ controller: GetInfoWindowController) {
        controllers.removeAll { $0 === controller }
        if controllers.isEmpty { cascadePoint = .zero }
    }

    func closeAll() {
        for controller in controllers { controller.close() }
    }
}
