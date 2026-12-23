import AppKit
import Foundation
import SuperExplorerCore

/// NB15 (rule book §22) — the helper keeps Bluetooth watch while the app is closed, so the map is ready the moment the app opens.
///
/// **One question decides whether anything runs** (`SuperDropBackgroundWatch.usesRadio`): both switches are on, the app is not running and the Mac is awake. Until
/// then no radio object exists at all (`radiosMade` proves it). The Bluetooth wish is learned from the one file the app writes for it, `signal-window.json`: derived
/// tokens for a bounded time, never the key they come from. A window that is missing is "Bluetooth is off"; one that is damaged, from another version or used up is
/// "no Bluetooth" and says so (`noBluetooth`), and the helper never invents a token.
///
/// What it learns goes into its own cache file (`helper-cache.json`; two processes never write one JSON file). **Only computers the person trusts are written.**
/// A stranger heard over Bluetooth is counted and dropped; a stranger on the network is not written either (the app's own discovery finds it within a second anyway).
///
/// **Network side of the cache: no extra browse per burst.** The helper's transport already browses all the time while it announces (NB3b); its results are
/// what the cache takes. A second browse would only wake the Wi-Fi radio more often for nothing.
@MainActor
final class HelperWatch {
    private let environment: AppEnvironment
    private let windowURL: URL
    private let cacheURL: URL
    private let trustStore: SuperDropTrustStore
    private let duty: SuperDropBackgroundWatch.DutyCycle

    // the radio
    private var radio: (any HelperRadio)?
    private var anchor = 0.0
    private var listening = false
    private var advertised: [UInt8]?
    private var dutyTimer: Timer?
    private var current = HelperRadioCounters()
    private var retired = HelperRadioCounters()
    private(set) var radiosMade = 0
    private(set) var bursts = 0

    // the window
    private var window: SuperDropSignalWindow?
    private var windowReason: SuperDropSignalWindow.Unusable = .missing
    private var windowKey: String?
    private(set) var windowReads = 0
    private var forceRead = true

    // what was heard
    private var ranges = SuperDropRangeBook()
    private var heardTrusted: [String: Int] = [:]
    private(set) var strangersHeard = 0
    private var strangerHashes: Set<Int> = []
    private(set) var strangersOnNetwork = 0
    private(set) var networkResults = 0

    // the cache
    private var entries: [String: SuperDropHelperCacheEntry] = [:]
    private var dirty = false
    private var lastWrite = Date.distantPast
    private(set) var cacheWrites = 0
    private var trustBookCache: (book: SuperDropTrustBook, at: Date)?

    // inputs of the last update, so a sleep or a wake can apply at once
    private struct Inputs {
        var backgroundSwitch = false
        var appRunning = false
        var announcing = false
        var mode = SuperDropVisibility.nobody
    }
    private var inputs = Inputs()
    private(set) var asleep = false
    private var sleepObservers: [NSObjectProtocol] = []
    private var finished = false
    /// NB16 (§23.11): passing signals on, while the app is closed. Read-only: the switch is the app's, the helper only reads it.
    let passOn = HelperPassOn()
    private let settings: SettingsStore

    init(environment: AppEnvironment, settings: SettingsStore) {
        self.environment = environment
        self.settings = settings
        windowURL = SuperDropSignalWindow.url(userData: environment.userData)
        cacheURL = SuperDropHelperCache.url(userData: environment.userData)
        trustStore = SuperDropTrustStore(settings: settings, readOnly: true)
        duty = environment.isE2E ? SuperDropBackgroundWatch.DutyCycle(seam: environment.superDropBluetoothDuty) : SuperDropBackgroundWatch.DutyCycle()
        // what an earlier run of the helper saw: drawn by the app by its age (§22.5); a computer nobody trusts any more is dropped at the first write
        for entry in SuperDropHelperCache.read(from: cacheURL).entries { entries[entry.id] = entry }
    }

    /// Sleep and wake. A helper is an `NSApplication` (an agent), so the workspace's notifications reach it: nothing is sent or heard while the Mac sleeps (§22.2).
    func observeSleep() {
        guard sleepObservers.isEmpty, !environment.isE2E else { return }
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setAsleep(true) }
            })
        sleepObservers.append(
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setAsleep(false) }
            })
    }

    func setAsleep(_ on: Bool) {
        guard on != asleep else { return }
        asleep = on
        apply()
    }

    /// The app wrote or removed `signal-window.json`, or a trust changed: read it again at the next update (it is read when its file changes anyway).
    func noteSignal() {
        forceRead = true
        trustBookCache = nil
    }

    // MARK: the update (every look, about twice a second)

    func update(backgroundSwitch: Bool, appRunning: Bool, announcing: Bool, mode: SuperDropVisibility) {
        guard !finished else { return }
        inputs = Inputs(backgroundSwitch: backgroundSwitch, appRunning: appRunning, announcing: announcing, mode: mode)
        apply()
    }

    private var now: Double { Date().timeIntervalSince1970 }

    private func apply() {
        guard !finished else { return }
        refreshWindow()
        pruneUntrusted()
        let unix = now
        let usable = window.map { $0.state(at: unix) == nil } ?? false
        let wants =
            SuperDropBackgroundWatch.usesRadio(backgroundSwitch: inputs.backgroundSwitch, bluetoothSwitch: usable, appRunning: inputs.appRunning, asleep: asleep)
            && inputs.announcing
        if wants {
            if radio == nil { takeRadio() }
            plan()
        } else if radio != nil {
            stopRadio()
        }
        applyPassOn(usable: usable)
        flush(force: false)
    }

    /// §23.10 / §23.11: every condition, every look; a switch going off ends the passing on at once (the controller looks again on `settingChanged`).
    private func applyPassOn(usable: Bool) {
        let stored = settings.get(SuperDropPassOnSettings.namespace, as: SuperDropPassOnSettings.self, fallback: SuperDropPassOnSettings())
        let wants =
            radio != nil && inputs.announcing
            && SuperDropPassOnSwitch.helperPasses(stored: stored, backgroundSwitch: inputs.backgroundSwitch, bluetoothSwitch: usable, asleep: asleep, mode: inputs.mode)
        passOn.update(active: wants, radio: radio, window: window, mode: inputs.mode)
    }

    /// Why there is no Bluetooth, in the cache's word (`nil` when the person simply has the switch off).
    var noBluetooth: String? {
        guard inputs.backgroundSwitch else { return nil }
        if let window { return window.state(at: now)?.rawValue }
        return windowReason == .missing ? nil : windowReason.rawValue
    }

    // MARK: the window

    private static func key(of path: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }

    private func refreshWindow() {
        let key = Self.key(of: windowURL.path)
        guard forceRead || key != windowKey else { return }
        forceRead = false
        windowKey = key
        windowReads += 1
        switch SuperDropSignalWindow.read(from: windowURL) {
        case .window(let found):
            window = found
            windowReason = .missing
        case .unusable(let reason):
            window = nil
            windowReason = reason
        }
    }

    // MARK: the radio

    private func takeRadio() {
        let counters: (HelperRadioCounters) -> Void = { [weak self] tally in self?.current = tally }
        let made: any HelperRadio =
            environment.isE2E ? HelperFolderRadio(environment: environment, counters: counters) : HelperCoreBluetoothRadio(counters: counters)
        made.onHeard = { [weak self] advertisement, rssi in self?.heard(advertisement, rssi: rssi) }
        radio = made
        radiosMade += 1
        anchor = ProcessInfo.processInfo.systemUptime
        listening = false
        advertised = nil
    }

    /// Advertise the current token (never under Nobody) and listen inside a burst only.
    private func plan() {
        guard let radio else { return }
        let want: [UInt8]? = inputs.mode == .nobody ? nil : window?.advertisement(unix: now)
        if want != advertised {
            advertised = want
            radio.setAdvertisement(want)
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let step = duty.plan(now: uptime, anchor: anchor)
        if step.listen != listening {
            listening = step.listen
            radio.setListening(step.listen)
            if step.listen { bursts += 1 }
        }
        dutyTimer?.invalidate()
        let wait = max(0.02, step.nextChange - uptime)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.apply() } }
        RunLoop.main.add(timer, forMode: .common)
        dutyTimer = timer
    }

    /// The hand-over order (§22.6): stop advertising, stop scanning, let the radio go, write what was seen. **The caller releases the lock after this returns.**
    private func stopRadio() {
        dutyTimer?.invalidate()
        dutyTimer = nil
        passOn.stop()
        guard let radio else { return }
        for step in SuperDropBackgroundWatch.goingQuiet {
            switch step {
            case .stopAdvertising: radio.setAdvertisement(nil)
            case .stopScanning: radio.setListening(false)
            case .releaseLock: break  // the controller's, right after
            }
        }
        radio.stop()
        self.radio = nil
        retired.objectsCreated += current.objectsCreated
        retired.advertisementsStarted += current.advertisementsStarted
        retired.scansStarted += current.scansStarted
        current = HelperRadioCounters()
        listening = false
        advertised = nil
        ranges = SuperDropRangeBook()
        flush(force: true)
    }

    /// Everything off before the helper lets go of the network name (`announcing.lock`).
    func quiesce() {
        stopRadio()
        flush(force: true)
    }

    /// The helper is leaving. A switch that is off takes the cache with it: nothing of what was seen stays behind.
    func finish(deleteCache: Bool) {
        stopRadio()
        finished = true
        if deleteCache {
            entries = [:]
            try? FileManager.default.removeItem(at: cacheURL)
        } else {
            flushNow()
        }
        for observer in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        sleepObservers = []
    }

    // MARK: what is heard

    private func trustBook() -> SuperDropTrustBook {
        if let cached = trustBookCache, Date().timeIntervalSince(cached.at) < 0.5 { return cached.book }
        let book = trustStore.book()
        trustBookCache = (book, Date())
        return book
    }

    private func heard(_ advertisement: [UInt8], rssi: Int) {
        guard listening, let window else { return }
        passOn.noteHeard(advertisement, rssi: rssi)
        let unix = now
        guard let text = window.resolve(unix: unix, heard: advertisement), let id = SuperDropID.parse(text) else { return stranger(advertisement) }
        let book = trustBook()
        guard book.isTrusted(id), !book.isBlocked(id) else { return stranger(advertisement) }
        heardTrusted[text, default: 0] += 1
        ranges.add(speaker: text, rssi: rssi)
        let filter = ranges.heard[text]
        var entry =
            entries[text]
            ?? SuperDropHelperCacheEntry(
                id: text, name: book.trustedEntry(id)?.name ?? SuperDropName.fallback(for: id), os: "other", source: .bluetooth, seen: unix, trusted: true)
        entry.name = book.trustedEntry(id).map { $0.name.isEmpty ? entry.name : $0.name } ?? entry.name
        entry.source = .bluetooth
        entry.seen = unix
        entry.trusted = true
        if let metres = filter?.known {
            entry.metres = metres
            entry.samples = filter?.samples ?? 0
        }
        entries[text] = entry
        dirty = true
    }

    /// A stranger's advertisement: counted, and only as a number. Its bytes are hashed with this process's own random seed into a small set so the test can say how
    /// many different ones there were; nothing of it is written anywhere.
    private func stranger(_ advertisement: [UInt8]) {
        strangersHeard += 1
        var hasher = Hasher()
        hasher.combine(advertisement)
        if strangerHashes.count < 256 { strangerHashes.insert(hasher.finalize()) }
    }

    // MARK: the network

    /// What the transport's browse found (the whole set, each time). Only computers the person trusts are kept.
    func networkResults(_ found: [SuperDropFound], ownID: SuperDropID?) {
        guard !finished else { return }
        networkResults += 1
        let book = trustBook()
        let unix = now
        var strangers = 0
        for item in found {
            guard let hello = try? SuperDropHello.decode(txt: item.txt).get(), hello.id != ownID, let shown = SuperDropReader.shown(hello, trust: book) else { continue }
            let text = shown.id.string
            guard book.isTrusted(shown.id), !book.isBlocked(shown.id) else {
                strangers += 1
                continue
            }
            var entry =
                entries[text]
                ?? SuperDropHelperCacheEntry(id: text, name: shown.name, os: shown.os.token, source: .network, seen: unix, trusted: true)
            entry.name = shown.name
            entry.os = shown.os.token
            entry.model = shown.model
            entry.colour = shown.colour
            entry.source = .network
            entry.seen = unix
            entry.trusted = true
            entry.road = SuperDropRoadKind.allCases.first { kind in item.roads.contains { $0.kind == kind } }?.token ?? entry.road
            entries[text] = entry
            dirty = true
        }
        strangersOnNetwork = strangers
        flush(force: false)
    }

    // MARK: the cache

    /// Take out what the person no longer trusts (Stop Trusting, Block): the cache holds trusted computers only.
    private func pruneUntrusted() {
        guard !entries.isEmpty else { return }
        let book = trustBook()
        let gone = entries.keys.filter { key in
            guard let id = SuperDropID.parse(key) else { return true }
            return !book.isTrusted(id) || book.isBlocked(id)
        }
        guard !gone.isEmpty else { return }
        for key in gone {
            entries[key] = nil
            ranges.forget(speaker: key)
        }
        dirty = true
        flushNow()
    }

    private func flush(force: Bool) {
        guard dirty || force else { return }
        guard force || Date().timeIntervalSince(lastWrite) >= 1 else { return }
        flushNow()
    }

    private func flushNow() {
        let cache = SuperDropHelperCache(written: now, entries: Array(entries.values), noBluetooth: noBluetooth)
        do {
            try SuperDropHelperCache.write(cache, to: cacheURL)
            cacheWrites += 1
        } catch {
            FileHandle.standardError.write(Data("helper: the cache could not be written: \(error)\n".utf8))
        }
        dirty = false
        lastWrite = Date()
    }

    // MARK: test state

    func state() -> [String: Any] {
        let totals = HelperRadioCounters(
            objectsCreated: retired.objectsCreated + current.objectsCreated, advertisementsStarted: retired.advertisementsStarted + current.advertisementsStarted,
            scansStarted: retired.scansStarted + current.scansStarted, bursts: bursts)
        let unix = now
        return [
            "radio": [
                "exists": radio != nil, "made": radiosMade, "objectsCreated": totals.objectsCreated, "advertisementsStarted": totals.advertisementsStarted,
                "scansStarted": totals.scansStarted, "bursts": totals.bursts, "advertising": radio?.isAdvertising ?? false, "scanning": radio?.isScanning ?? false,
                "advertisedHex": advertised.map { SuperDropSignal.hex($0) } ?? "", "state": radio?.state.rawValue ?? "none",
            ] as [String: Any],
            "duty": ["burstMs": Int(duty.burst * 1000), "periodMs": Int(duty.period * 1000)],
            "window": [
                "present": windowKey != nil, "usable": window.map { $0.state(at: unix) == nil } ?? false, "reason": window == nil ? windowReason.rawValue : (window?.state(at: unix)?.rawValue ?? ""),
                "computers": window.map { Array($0.computers.keys).sorted() } ?? [], "reads": windowReads,
            ] as [String: Any],
            "noBluetooth": noBluetooth ?? "",
            "asleep": asleep,
            "passOn": passOn.state(),
            "strangersHeard": strangersHeard, "strangerKinds": strangerHashes.count, "strangersOnNetwork": strangersOnNetwork,
            "heardTrusted": heardTrusted.keys.sorted(), "networkResults": networkResults,
            "cache": [
                "writes": cacheWrites,
                "entries": entries.values.sorted { $0.id < $1.id }.map { entry -> [String: Any] in
                    [
                        "id": entry.id, "name": entry.name, "source": entry.source.rawValue, "age": Int(unix - entry.seen), "road": entry.road ?? "",
                        "metres": entry.metres ?? -1, "samples": entry.samples, "trusted": entry.trusted,
                    ]
                },
            ] as [String: Any],
        ]
    }
}
