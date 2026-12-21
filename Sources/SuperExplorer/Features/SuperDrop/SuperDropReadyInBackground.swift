import Foundation
import SuperExplorerCore

/// NB15 (rule book §22): the map is ready before the person opens it. The app's half of "the login helper keeps Bluetooth watch while the app is closed".
///
/// * **The window.** While Bluetooth AND "Receive files when Super Explorer is closed" are on, the app writes `signal-window.json`: the tokens this computer will
///   advertise, and those of each trusted computer, for the next three days (`SuperDropSignalWindow`). It never holds S or a held key, only values derived from
///   them, so the helper can advertise and recognise trusted computers without ever opening `signal.json`. It is rewritten at launch, at quit (before the locks
///   go), and whenever trust changes or a key is held; it is DELETED the moment either switch is off.
/// * **The cache.** At start the app reads the helper's `helper-cache.json` (the helper is the only writer) BEFORE its own discovery has answered, so the
///   computers that were near the Mac are drawn at once (`fromHelper`). Nothing is ever sent to a cached computer: `SuperDropSend` waits for a live endpoint.
@MainActor
@Observable
final class SuperDropReadyInBackground {
    static let shared = SuperDropReadyInBackground()

    private(set) var windowWrites = 0
    private(set) var windowRemovals = 0
    private(set) var windowRows = 0
    private(set) var lastReason = ""
    @ObservationIgnored private(set) var cache = SuperDropHelperCache()
    @ObservationIgnored private(set) var cacheRead = false
    @ObservationIgnored private(set) var cacheReads = 0

    private init() {}

    private var userData: URL { AppServices.shared.environment.userData }
    private var windowURL: URL { SuperDropSignalWindow.url(userData: userData) }
    private var cacheURL: URL { SuperDropHelperCache.url(userData: userData) }

    /// §22.1: the one question. Both switches, nothing else.
    var wanted: Bool { SuperDropBluetoothCenter.shared.isEnabled && SuperDropBackground.shared.isOn }

    /// Make the window file match the switches: written when both are on, gone when either is off.
    func sync(_ reason: String) {
        lastReason = reason
        guard wanted, let material = SuperDropBluetoothCenter.shared.windowMaterial() else {
            removeWindow()
            return
        }
        let trust = SuperDropTrust.shared.book
        let trusted = Set(trust.trusted.map(\.id).filter { !trust.isBlocked($0) }.map(\.string))
        let window = SuperDropSignalWindow.make(ownKey: material.own, held: material.held, trusted: trusted, now: Date().timeIntervalSince1970)
        do {
            try window.write(to: windowURL)
            windowWrites += 1
            lastWrite = Date()
            windowRows = window.computers.count
        } catch {
            removeWindow()  // a window that cannot be written is no window: the helper then has no Bluetooth (it never invents a token)
        }
    }

    @ObservationIgnored private var lastWrite = Date.distantPast

    /// The window covers three days from the moment it is written; a long-running app writes it again every six hours.
    func refreshIfOld() {
        guard wanted, Date().timeIntervalSince(lastWrite) > 6 * 3600 else { return }
        sync("refresh")
    }

    private func removeWindow() {
        if FileManager.default.fileExists(atPath: windowURL.path) {
            SuperDropSignalWindow.remove(at: windowURL)
            windowRemovals += 1
        }
        windowRows = 0
    }

    /// The helper looks at the switches and the window again at once.
    func postSettingChanged() {
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.settingChanged, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Quitting: the window is made fresh (before the locks go), the radio stops, so the helper takes the air over from a complete picture.
    func willTerminate() {
        sync("quit")
        SuperDropBluetoothCenter.shared.shutDownForHandOver()
    }

    // MARK: the cache

    /// Read the helper's cache once, at start. A damaged file, another version or a file that is not ours is nothing.
    func readCache() -> SuperDropHelperCache {
        let read = SuperDropHelperCache.read(from: cacheURL)
        cache = read
        cacheRead = true
        cacheReads += 1
        SuperDropBluetoothCenter.shared.seed(distances: Dictionary(
            read.entries.compactMap { entry in entry.metres.map { (entry.id, $0) } }, uniquingKeysWith: { first, _ in first }))
        return read
    }

    var testState: [String: Any] {
        let now = Date().timeIntervalSince1970
        return [
            "wanted": wanted, "windowWrites": windowWrites, "windowRemovals": windowRemovals, "windowRows": windowRows, "lastReason": lastReason,
            "windowExists": FileManager.default.fileExists(atPath: windowURL.path),
            "cacheReads": cacheReads, "cacheEntries": cache.entries.count, "cacheNoBluetooth": cache.noBluetooth ?? "",
            "cacheLive": cache.entries.filter { SuperDropHelperCache.drawing(of: $0, now: now) == .live }.map(\.id).sorted(),
        ]
    }
}
