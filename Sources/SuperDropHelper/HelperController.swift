import AppKit
import Foundation
import Network
import SuperExplorerCore

/// NB3b — the whole life of the helper in one place: the hand-over with the app (`SuperDropHandOverRules`), announcing and receiving
/// (`HelperReceiver`), the menu bar icon and its menu (`HelperMenu`), notifications, the one switch and, under `SE_E2E=1`, a small test seam.
///
/// **It does nothing until it is told to run by the person's yes**: the app registers it only after "Turn On", and macOS starts it at login
/// only while it is registered. Every look (about twice a second) re-reads the switch, so "off" in Settings takes effect at once.
@MainActor
final class HelperController {
    enum NetworkState: String { case stopped, waiting, announcing }

    let environment: AppEnvironment
    private let settings: SettingsStore
    private let locks: SuperDropLocks
    private let appLock: SuperDropLockFile
    private let announcingLock: SuperDropLockFile
    private let helperLock: SuperDropLockFile
    private let loginItem: any SuperDropLoginItem
    private let ops: FileOperations
    private let ledger: StagingLedger
    let receiver: HelperReceiver
    private(set) var notifier: any SuperDropNotifier
    private let menu: HelperMenu
    /// NB15 (§22): the Bluetooth watch and the cache of what the helper saw while the app was closed.
    let watch: HelperWatch
    private var timer: Timer?
    private var signalObservers: [NSObjectProtocol] = []
    private var server: E2ESocketServer?
    private var parentWatch: DispatchSourceProcess?

    private(set) var role = SuperDropHandOverRules.Role.idle
    private(set) var network = NetworkState.stopped
    private(set) var problem: String?
    private var transport: (any SuperDropTransport)?
    private var identity: SuperDropIdentity?
    private var me: (id: SuperDropID, name: String)?
    private var looks = 0
    /// NB9 (§16): the app writes the network list and the person's choices; the helper only reads them (`readOnly`) and works out the network itself.
    private let visibility: SuperDropVisibilityResolver
    private(set) var mode = SuperDropVisibility.nobody
    private(set) var networkIsNew = false
    private var announcedMode: SuperDropVisibility?
    /// NB10 (§17.6): the name and colour the person chose in the app (the same settings file, read only), as last announced.
    private var announcedProfile: SuperDropProfile?
    private var colour: String?
    private lazy var profiles = SuperDropProfileStore(settings: settings, readOnly: true)
    /// NB9 (§16.5): a router whose hardware address is not known yet stays quiet for a few seconds before it counts as a network that cannot be told.
    private var pendingTracker = SuperDropPendingTracker()
    private var lastBundleCheck = Date.distantPast
    private var bundleIsCurrent = true
    private var replacedByNewer = false
    private let ownVersion: String
    private(set) var shuttingDown = false
    // test seam
    private(set) var opened: [[String: String]] = []
    private var pretendUpdated = false
    private(set) var permissionsAsked: [String: Any] = [:]
    private(set) var turnedOff = false

    init(environment: AppEnvironment) {
        self.environment = environment
        settings = SettingsStore(userData: environment.userData)
        locks = SuperDropLocks(userData: environment.userData)
        appLock = locks.app()
        announcingLock = locks.announcing()
        helperLock = locks.helper()
        loginItem =
            environment.isE2E
            ? SuperDropFileLoginItem(userData: environment.userData) : SuperDropSystemLoginItem(identifier: SuperDropHelperBundle.identifier)
        // its own staging ledger: two processes never write one JSON file (the app's is `<user data>/staging.json`)
        ledger = StagingLedger(file: environment.userData.appendingPathComponent("superdrop/helper-staging.json"))
        ops = FileOperations(
            trasher: environment.trashDirectory.map(Trasher.folder) ?? .system, protectedFolders: [], ledger: ledger)
        receiver = HelperReceiver(environment: environment, ops: ops)
        visibility = SuperDropVisibilityResolver(store: SuperDropVisibilityStore(settings: settings, readOnly: true), environment: environment)
        menu = HelperMenu()
        watch = HelperWatch(environment: environment, settings: settings)
        ownVersion = Self.version(of: Bundle.main.bundleURL)
        if environment.isE2E {
            notifier = SuperDropFakeNotifier(authorization: environment.superDropNotifications ?? .allowed)
        } else if SuperDropSystemNotifier.isUsable {
            notifier = SuperDropNoNotifier()  // replaced in `start()`: the system notifier needs `self`
        } else {
            notifier = SuperDropNoNotifier()
        }
    }

    // MARK: start / stop

    func start() {
        // one helper per user: a second one (the login item started again, a test's) leaves at once
        guard helperLock.tryLock() else {
            exit(0)
        }
        if !environment.isE2E, SuperDropSystemNotifier.isUsable {
            notifier = SuperDropSystemNotifier(
                onResponse: { [weak self] in self?.handle($0) }, showsBanner: { _ in true })
        }
        // leftovers of a run that died mid-receive (our own ledger only: never the app's, never another live process's)
        // — except a transfer a lost line left half way (NB6, §13.5): its working folder stays and its sender may come back for it. While this looks, an id nobody knows is answered `later`.
        let ledger = self.ledger
        let book = receiver.book
        Task.detached { _ = book.recover(ledger: ledger, keepUnknownAsLater: true) }

        menu.owner = self
        menu.install()
        receiver.onChange = { [weak self] in self?.questionsChanged() }
        receiver.onOutcome = { [weak self] model, outcome, files in self?.outcome(model, outcome, files) }
        receiver.onAutoAccepted = { [weak self] model in self?.announceReceiving(model) }

        // the app tells us at once when it opens, quits or the switch changes; the look is what decides
        let center = DistributedNotificationCenter.default()
        for name in [SuperDropHandOverSignal.appChanged, SuperDropHandOverSignal.settingChanged, SuperDropHandOverSignal.trustChanged] {
            signalObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.watch.noteSignal()
                        self?.look()
                    }
                })
        }
        watch.observeSleep()
        startSeam()
        watchParent()
        askPermissionsOnce()
        look()
        let timer = Timer(timeInterval: SuperDropHandOverRules.pollSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func willTerminate() {
        shuttingDown = true
        timer?.invalidate()
        stopNetwork()
        watch.finish(deleteCache: !SuperDropBackgroundSettings.read(settings).receiveWhenClosed)
        menu.remove()
        server?.stop()
        helperLock.unlock()
    }

    // MARK: the look

    /// Decide from the switch, the app's lock and the bundle on disk; act on a change of role.
    func look() {
        guard !shuttingDown else { return }
        looks += 1
        let switchOn = SuperDropBackgroundSettings.read(settings).receiveWhenClosed
        let appRunning = appLock.isHeldByAnother()
        if Date().timeIntervalSince(lastBundleCheck) >= SuperDropHandOverRules.bundleCheckSeconds {
            lastBundleCheck = Date()
            let onDisk = pretendUpdated ? nil : Self.version(of: Bundle.main.bundleURL, orNil: true)
            bundleIsCurrent = SuperDropHelperBundle.isCurrent(running: ownVersion, onDisk: onDisk)
            // an update put ANOTHER helper at this path (not "nothing there yet", which is the moment between the old app going to the
            // Trash and the new one being renamed in): that one is started below, so a quit of the app that is not a relaunch leaves no gap
            replacedByNewer = !bundleIsCurrent && !pretendUpdated && !(onDisk ?? "").isEmpty
        }
        role = SuperDropHandOverRules.role(switchOn: switchOn, appRunning: appRunning, bundleIsCurrent: bundleIsCurrent)
        switch role {
        case .quit:
            quit(everything: true, relaunch: switchOn && replacedByNewer && !environment.isE2E)
        case .idle:
            goQuiet()
        case .active:
            goActive()
        }
        watch.update(backgroundSwitch: switchOn, appRunning: appRunning, announcing: role == .active && network == .announcing, mode: mode)
        menu.refresh()
    }

    private func goQuiet() {
        receiver.acceptsNew = false
        if network != .stopped { stopNetwork() }
    }

    /// NB9 (§16): read the network and the person's choice for it; a change of mode is announced (or withdrawn) within a look.
    private func refreshVisibility() {
        let state = visibility.resolve(pendingExpired: pendingTracker.expired(now: Date())).state
        pendingTracker.note(pending: state.isPending, now: Date())
        mode = state.mode
        networkIsNew = state.isNew
        HelperReceiver.setMode(state.mode)
        guard network == .announcing, let me else { return }
        // NB10: a name or colour the person changed in the app is announced at the next look (a second at most), and the line says it too
        let profile = profiles.profile()
        let profileChanged = profile != announcedProfile
        guard announcedMode != state.mode || profileChanged else { return }
        announcedMode = state.mode
        announcedProfile = profile
        var current = me
        if profileChanged {
            current = (id: me.id, name: profile.effectiveName(computerName: SuperDropMachine.computerName(environment: environment), id: me.id))
            self.me = current
            colour = profile.colour
            receiver.rename(current.name)
        }
        let shownColour = colour
        transport?.setAnnouncement(
            state.mode.wire.map { SuperDropHello(id: current.id, name: current.name, os: .mac, model: SuperDropMachine.modelHint(), visibility: $0, colour: shownColour) })
    }

    private func goActive() {
        refreshVisibility()
        guard network != .announcing else { return }
        // the app (or a helper that is going quiet) may still hold the network name: wait for it, one look at a time
        guard announcingLock.tryLock() else {
            network = .waiting
            return
        }
        // read only, and no Keychain question: the helper never makes or changes a key (`forHelper`)
        let store = SuperDropMachine.keyStore(environment: environment, teamID: environment.isE2E ? nil : AppTrust.ownTeamID(), helper: nil, forHelper: true)
        let identity: SuperDropIdentity
        do {
            guard
                let found = try SuperDropIdentity.loadExisting(store: store, hardwareID: SuperDropMachine.hardwareID(environment: environment))
            else {
                // no key yet (the person never opened Super Drop, or this is another Mac's copy): nothing to announce, and the helper never makes one
                announcingLock.unlock()
                network = .waiting
                problem = String(localized: "Open Super Explorer once to set up Super Drop.")
                return
            }
            identity = found
        } catch {
            // the Keychain would not give the key without a question (an item made before the helper was allowed to read it): stay quiet;
            // turning the switch off and on makes the app allow the helper again (`trust(helper:)`)
            announcingLock.unlock()
            network = .waiting
            problem = String(localized: "Super Drop can’t read its key. Turn Receive when closed off and on again in Settings.")
            return
        }
        problem = nil
        self.identity = identity
        let profile = profiles.profile()
        let me = (id: identity.id, name: profile.effectiveName(computerName: SuperDropMachine.computerName(environment: environment), id: identity.id))
        self.me = me
        colour = profile.colour
        announcedProfile = profile
        let wire = mode.wire
        let hello = SuperDropHello(id: me.id, name: me.name, os: .mac, model: SuperDropMachine.modelHint(), visibility: wire ?? .everyone, colour: profile.colour)
        announcedMode = mode
        let transport: any SuperDropTransport
        if let folder = environment.superDropNetworkDir, environment.isE2E {
            transport = SuperDropDirectoryTransport(folder: folder, pollSeconds: 1, watch: nil)
        } else if environment.isE2E, !environment.superDropRealBonjour {
            transport = SuperDropSilentTransport()
        } else {
            transport = SuperDropBonjourTransport()
        }
        self.transport = transport
        let tls = try? SuperDropTLS(key: identity.key)
        receiver.configure(tls: tls, name: me.name, os: .mac)
        receiver.acceptsNew = true
        transport.start(
            hello: hello, announcing: wire != nil, parameters: { [weak self] in self?.receiver.listenerParameters() ?? NWParameters.tcp },
            onConnection: { [weak self] connection in self?.receiver.accept(connection: connection) },
            onResults: { [weak self] found in self?.watch.networkResults(found, ownID: self?.me?.id) },  // NB15: the cache takes what the browse finds
            onStatus: { [weak self] status in self?.problem = status.problem })
        network = .announcing
    }

    /// Stop announcing and taking new questions. **The transport first, the lock after**: a shared-folder record of a test is named by the
    /// ID, so the next one to announce (the app) must not find ours still there. Lines that are already open go on.
    private func stopNetwork() {
        receiver.acceptsNew = false
        // NB15 (§22.6): the radio goes first (advertising, scanning, the objects, the cache), THEN the network name is let go
        watch.quiesce()
        transport?.stop()
        transport = nil
        announcingLock.unlock()
        network = .stopped
    }

    /// Leave: the switch is off, or this bundle was replaced. Everything is closed first.
    private func quit(everything: Bool, relaunch: Bool = false) {
        guard !shuttingDown else { return }
        shuttingDown = true
        timer?.invalidate()
        receiver.cancelEverything()
        notifier.remove(ids: receiver.incoming.map { $0.transferID })
        stopNetwork()
        // a switch that is off takes what the helper saw with it (§22.4)
        watch.finish(deleteCache: !SuperDropBackgroundSettings.read(settings).receiveWhenClosed)
        menu.remove()
        helperLock.unlock()
        if relaunch {
            // the helper that an update left at this path takes over (the lock is free and the network name is let go); this process leaves a
            // moment later, once Launch Services has the request
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
        } else if environment.isE2E {
            // the seam answers the test one last time before the process goes
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
        } else {
            NSApp.terminate(nil)
        }
    }

    /// "Turn Off" in the menu: the switch, the login item and this process, at once. The helper only ever writes "off".
    func turnOff() {
        turnedOff = true
        try? settings.set(SuperDropBackgroundSettings.namespace, SuperDropBackgroundSettings(receiveWhenClosed: false))
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.settingChanged, object: nil, userInfo: nil, deliverImmediately: true)
        quit(everything: true)
        // last: unregistering may end this process
        try? loginItem.unregister()
    }

    // MARK: questions and notifications

    private var notified: Set<String> = []
    private var receivingPosted: Set<String> = []

    /// NB9 (§16.7): "Receiving 3 items from OFFICE-PC" with Show / Cancel, for a computer the person accepts without asking.
    private func announceReceiving(_ model: HelperIncoming) {
        guard receivingPosted.insert(model.transferID).inserted else { return }
        notifier.post(
            .receiving(
                sender: model.senderLine, peer: model.peer.string, transferID: model.transferID, what: SuperDropOfferText.what(model.offer),
                detail: SuperDropNotificationText.detail(name: SuperDropOfferText.nameList(model.offer), size: model.offer.size)))
    }

    private func questionsChanged() {
        let open = receiver.open
        let ids = Set(open.map(\.transferID))
        for question in open where !notified.contains(question.transferID) {
            notified.insert(question.transferID)
            notifier.post(.question(question.info))
        }
        let gone = notified.subtracting(ids)
        if !gone.isEmpty {
            notifier.remove(ids: Array(gone))
            notified.subtract(gone)
        }
        menu.refresh()
    }

    private func outcome(_ model: HelperIncoming, _ outcome: SuperDropOutcome, _ files: [URL]) {
        if receivingPosted.remove(model.transferID) != nil { notifier.remove(ids: ["receiving.\(model.transferID)"]) }
        let sender = model.senderLine
        let peer = model.peer.string
        recordHistory(model, outcome, files)
        switch outcome {
        case .done:
            // the helper does not journal (U1's history belongs to the app: the next launch of the app has no entry for what arrived while it was closed)
            if let file = files.first {
                let name = files.count == 1 ? file.lastPathComponent : Formatting.itemCount(files.count)
                notifier.post(.arrived(file: file, name: name, sender: sender, peer: peer, transferID: model.transferID))
            }
        case .noSpace, .failed:
            if model.questionState.answered == .accept {
                notifier.post(
                    .notSaved(name: model.displayName, sender: sender, peer: peer, reason: model.reason ?? String(localized: "Something went wrong."), transferID: model.transferID))
            }
        case .busy, .senderGaveUp, .cancelledByPeer:
            if model.questionState.answered == .accept {
                notifier.post(.cancelled(name: model.displayName, sender: sender, peer: peer, transferID: model.transferID))
            }
        default: break
        }
        questionsChanged()
    }

    /// NB11 (§18.4): the helper keeps its OWN history file (two programs never write one file); the app shows both merged by date.
    private func recordHistory(_ model: HelperIncoming, _ outcome: SuperDropOutcome, _ files: [URL]) {
        let result: SuperDropHistoryEntry.Outcome
        switch outcome {
        case .done: result = .received
        case .declined: result = .declined
        case .noAnswer: result = .noAnswer
        case .paused, .notOurs: return
        case .cancelledByUser, .busy, .limited, .pairingOnly, .senderGaveUp, .cancelledByPeer, .peerForgot: result = .cancelled
        case .noSpace, .tooLarge, .failed: result = .failed
        }
        let names = outcome == .done && !files.isEmpty ? files.map(\.lastPathComponent) : model.offer.items.map(\.name)
        SuperDropHistoryStore(settings: settings, writer: .helper).record(
            SuperDropHistoryEntry(
                id: model.transferID, date: Date(), direction: .received, outcome: result, peerID: model.peer.string, peerName: model.peerName,
                names: names, size: model.offer.size, reason: result == .failed ? model.reason : nil, paths: outcome == .done ? files.map(\.path) : []))
    }

    /// What the person pressed in a notification.
    func handle(_ response: SuperDropNotificationResponse) {
        switch (response.category, response.action) {
        case (SuperDropNotificationCategory.question, .accept):
            if let id = response.transferID { receiver.answer(transferID: id, peer: response.peer, .accept, via: .notification) }
        case (SuperDropNotificationCategory.question, .decline):
            if let id = response.transferID { receiver.answer(transferID: id, peer: response.peer, .decline, via: .notification) }
        case (SuperDropNotificationCategory.received, .show):
            if let path = response.path { show(URL(fileURLWithPath: path)) }
        case (SuperDropNotificationCategory.receiving, .cancel):
            if let id = response.transferID { receiver.cancelReceiving(transferID: id, peer: response.peer) }
            notifier.remove(ids: ["receiving.\(response.transferID ?? "")"])
        case (SuperDropNotificationCategory.receiving, .show):
            openSuperExplorer()
        default: break
        }
    }

    // MARK: opening Super Explorer

    private var appURL: URL? {
        SuperDropHelperBundle.appURL(containing: Bundle.main.bundleURL)
    }

    /// "Show": the file in Super Explorer, selected — through R1's open-from-outside door (a file opens its folder with the file selected).
    func show(_ file: URL) {
        opened.append(["kind": "show", "path": file.path])
        guard !environment.isE2E else { return }
        if let app = appURL {
            NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    func openSuperExplorer() {
        opened.append(["kind": "app"])
        guard !environment.isE2E, let app = appURL else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// "Super Drop Settings…": a marker file the app reads (at launch, or when told) and the app itself. No URL scheme, no Apple event.
    func openSettings() {
        opened.append(["kind": "settings"])
        let marker = environment.userData.appendingPathComponent("superdrop/open-settings")
        try? FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: marker)
        DistributedNotificationCenter.default().postNotificationName(SuperDropHandOverSignal.openSettings, object: nil, userInfo: nil, deliverImmediately: true)
        guard !environment.isE2E, let app = appURL else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: first run

    /// The person has just said yes: the two questions macOS asks (Notifications, Local Network) are asked now, once, from this process —
    /// the helper has a bundle identifier of its own, so the app's answers do not count for it.
    private func askPermissionsOnce() {
        let marker = environment.userData.appendingPathComponent("superdrop/helper-asked-permissions")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        try? FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: marker)
        let notifier = self.notifier
        Task { @MainActor [weak self] in
            if await notifier.authorization() == .notDetermined { _ = await notifier.requestAuthorization() }
            self?.permissionsAsked["notifications"] = (self?.permissionsAsked["notifications"] as? Int ?? 0) + 1
        }
        if !environment.isE2E {
            // The helper is a program of its own to macOS, so the first file it writes into Downloads would raise "would like to access
            // files in your Downloads folder" in the middle of a transfer (nobody at the Mac, maybe). Ask now, with the other two questions,
            // while the person has just said yes. A refusal is not an error here: a file that cannot be saved says so when it arrives.
            let downloads = receiver.receiveStore.resolve(environment: environment).folder  // the chosen folder (NB9), else Downloads
            DispatchQueue.global(qos: .utility).async {
                if let directory = opendir(downloads.path) { closedir(directory) }
            }
            permissionsAsked["downloads"] = true
        }
        if !environment.isE2E || environment.superDropRealBonjour {
            // one short browse is what makes macOS ask about the Local Network
            let browser = NWBrowser(for: .bonjour(type: "_sxnearby._tcp", domain: nil), using: .tcp)
            browser.start(queue: .main)
            permissionsAsked["browse"] = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { browser.cancel() }
        }
    }

    // MARK: helpers

    nonisolated static func version(of bundle: URL, orNil: Bool = false) -> String {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: plist) as? [String: Any]
        guard let info else { return orNil ? "" : "unknown" }
        return "\(info["CFBundleShortVersionString"] ?? "")+\(info["CFBundleVersion"] ?? "")"
    }

    private func watchParent() {
        guard environment.isE2E, let raw = ProcessInfo.processInfo.environment["SE_E2E_PARENT_PID"], let parent = pid_t(raw), parent > 1 else { return }
        let socketPath = environment.e2eSocketPath
        let leave: @Sendable () -> Void = {
            if let socketPath { unlink(socketPath) }
            exit(0)
        }
        let source = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler(handler: leave)
        source.resume()
        parentWatch = source
        if kill(parent, 0) != 0, errno == ESRCH { leave() }
    }

    // MARK: test seam

    private func startSeam() {
        guard environment.isE2E, let path = environment.e2eSocketPath else { return }
        let server = E2ESocketServer(path: path) { [weak self] line in
            await MainActor.run { self?.seamAnswer(line) ?? Data() }
        }
        do { try server.start() } catch {
            FileHandle.standardError.write(Data("helper e2e: the test seam cannot listen on \(path): \(error)\n".utf8))
            exit(2)
        }
        self.server = server
    }

    private func seamAnswer(_ line: Data) -> Data {
        var response: [String: Any] = [:]
        do {
            guard let request = try JSONSerialization.jsonObject(with: line) as? [String: Any], let cmd = request["cmd"] as? String
            else { throw SeamError("request is not a JSON object with a 'cmd'") }
            if let id = request["id"] { response["id"] = id }
            response["result"] = try seam(cmd, request)
            response["ok"] = true
        } catch {
            response["ok"] = false
            response["error"] = "\(error)"
        }
        return (try? JSONSerialization.data(withJSONObject: response)) ?? Data(#"{"ok":false,"error":"unserialisable response"}"#.utf8)
    }

    struct SeamError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func seam(_ cmd: String, _ p: [String: Any]) throws -> Any {
        switch cmd {
        case "ping": return "pong"
        case "state": return state()
        case "look":
            look()
            return state()
        case "answer":
            guard let id = p["transferID"] as? String, let raw = p["answer"] as? String, let answer = SuperDropAnswer(rawValue: raw)
            else { throw SeamError("answer needs transferID and answer (accept|decline)") }
            return receiver.answer(transferID: id, peer: p["peer"] as? String, answer, via: .test)
        case "notification":
            // press an action of a notification the fake holds (or held: a late tap)
            guard let fake = notifier as? SuperDropFakeNotifier, let id = p["id"] as? String, let raw = p["action"] as? String,
                let content = fake.history.last(where: { $0.id == id })
            else { throw SeamError("notification needs id and action, and the notification must have been posted") }
            let action: SuperDropNotificationResponse.Action =
                switch raw {
                case "accept": .accept
                case "decline": .decline
                case "show": .show
                default: .tap
                }
            handle(SuperDropNotificationResponse(action, on: content))
            return true
        case "menu":
            // what a click on a line of the status item's menu does (a menu cannot be clicked: tracking is modal)
            guard let identifier = p["identifier"] as? String else { throw SeamError("menu needs identifier") }
            return menu.press(identifier: identifier)
        case "sleep":
            // the Mac goes to sleep / wakes (a test cannot close a lid): nothing is sent or heard while it sleeps
            guard let asleep = p["asleep"] as? Bool else { throw SeamError("sleep needs asleep (true|false)") }
            watch.setAsleep(asleep)
            return state()
        case "bundle.pretend-updated":
            pretendUpdated = true
            lastBundleCheck = .distantPast
            return true
        case "quit":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { NSApp.terminate(nil) }
            return "bye"
        default: throw SeamError("unknown command '\(cmd)'")
        }
    }

    private func state() -> [String: Any] {
        let fake = notifier as? SuperDropFakeNotifier
        func describe(_ content: SuperDropNotificationContent) -> [String: Any] {
            ["id": content.id, "category": content.category, "title": content.title, "body": content.body, "userInfo": content.userInfo]
        }
        return [
            "pid": getpid(),
            "role": role.rawValue,
            "network": network.rawValue,
            "announcing": network == .announcing,
            "acceptsNew": receiver.acceptsNew,
            "transport": transport?.name ?? "none",
            "port": transport?.listeningPort.map { Int($0) } ?? 0,
            "id": me?.id.string ?? "",
            "name": me?.name ?? "",
            "problem": problem ?? "",
            "looks": looks,
            "liveLines": receiver.liveLines,
            "handshakes": receiver.handshakes,
            "refused": receiver.refused,
            "blockedRefusals": receiver.blockedRefusals, "limitedRefusals": receiver.limitedRefusals,
            "appRunning": appLock.isHeldByAnother(),
            "announcingLockHeld": announcingLock.isHeld,
            "switchOn": SuperDropBackgroundSettings.read(settings).receiveWhenClosed,
            "turnedOff": turnedOff,
            "shuttingDown": shuttingDown,
            "downloads": SuperDropReceiving.downloadsFolder(environment: environment).path,
            "visibility": mode.rawValue, "networkIsNew": networkIsNew, "announcedMode": announcedMode?.rawValue ?? "none",
            "receiveFolder": receiver.receiveStore.resolve(environment: environment).folder.path, "receiveFallbacks": receiver.receiveFallbacks,
            "autoAccepted": receiver.autoAccepted,
            "incoming": receiver.incoming.map { model -> [String: Any] in
                [
                    "transferID": model.transferID, "from": ["id": model.peer.string, "name": model.peerName], "name": model.displayName,
                    "size": model.offer.size, "items": model.offer.itemCount, "savedCount": model.savedCount, "state": model.state.rawValue, "bytes": model.bytes, "hasRoom": model.hasRoom,
                    "savedPath": model.savedPath ?? "", "quarantine": model.quarantined, "reason": model.reason ?? "",
                    "answerable": model.needsAnswer, "trusted": model.trusted, "lookalike": model.lookalike,
                ]
            },
            "answers": receiver.answerLog.map { ["transferID": $0.transferID, "via": $0.via, "outcome": $0.outcome] },
            "statusItem": menu.state(),
            "notifications": [
                "authorization": (fake?.current ?? .denied).rawValue, "requests": fake?.requests ?? 0,
                "delivered": (fake?.delivered ?? []).map(describe), "history": (fake?.history ?? []).map(describe), "removed": fake?.removed ?? [],
            ] as [String: Any],
            "opened": opened,
            "permissionsAsked": permissionsAsked,
            "loginItem": ["status": loginItem.status.rawValue, "kind": loginItem.kind],
            "bundleIsCurrent": bundleIsCurrent,
            "watch": watch.state(),
        ]
    }
}
