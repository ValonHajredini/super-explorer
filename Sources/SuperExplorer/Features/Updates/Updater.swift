import AppKit
import Observation
import Security
import SuperExplorerCore

/// The updater (X19): asks GitHub for the latest release, tells the title bar's capsule and Settings what it found, and on one click
/// downloads, checks and stages the new version, quits, swaps it in at quit and reopens. Everything slow runs in `UpdateInstaller`
/// off the main thread; the rules are Core's (`Updates*.swift`).
@Observable
final class Updater {
    static let shared = Updater()

    private(set) var state: UpdateState = .idle
    /// The newer release a check found. It stays through a failed check or a failed install, so the user can try again.
    private(set) var known: UpdateRelease?
    private(set) var settings: UpdateSettings
    /// The hidden new copy next to the running app, once it is checked and waits for the quit.
    private(set) var stagedURL: URL?
    /// Feed requests made / of them by the schedule (the test state).
    @ObservationIgnored private(set) var requests = 0
    @ObservationIgnored private(set) var automaticChecks = 0
    @ObservationIgnored private var downloaded: URL?
    /// A click on the capsule asked for the quit: the swap then reopens the app. A quit the user does by hand after the update was staged
    /// swaps too, and does not reopen.
    @ObservationIgnored private(set) var relaunchAfterQuit = false
    @ObservationIgnored private var scheduleTask: Task<Void, Never>?
    @ObservationIgnored private var installTask: Task<Void, Never>?
    @ObservationIgnored private var cachedTeam: String??

    private let services = AppServices.shared
    private let info = Bundle.main.infoDictionary

    private init() {
        settings = AppServices.shared.settings.get(UpdateSettings.namespace, fallback: UpdateSettings())
    }

    // MARK: what the app is

    var environment: AppEnvironment { services.environment }
    var isDistribution: Bool { DistributionBuild.isDistribution(info: info) }
    var aboutInfo: AboutInfo { AboutInfo(info: info) }
    var currentVersion: String { aboutInfo.version }
    var feedURL: URL? {
        UpdateAddress.feed(infoValue: info?["SEUpdateFeedURL"] as? String, override: environment.updateFeed, isE2E: environment.isE2E)
    }

    /// The running app's team (`nil` = a development build), read once.
    private var runningTeam: String? {
        if let cachedTeam { return cachedTeam }
        let team = UpdateCodeCheck.runningTeamID()
        cachedTeam = .some(team)
        return team
    }

    private var runningIdentity: UpdateIdentity.Running {
        .init(bundleID: Bundle.main.bundleIdentifier, version: currentVersion, teamID: runningTeam)
    }

    // MARK: preferences

    var automatic: Bool { settings.automatic }

    func setAutomatic(_ on: Bool) { update { $0.automatic = on } }

    private func update(_ change: (inout UpdateSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        try? services.settings.set(UpdateSettings.namespace, next)
    }

    // MARK: the schedule

    /// The first automatic check ~10 s after launch, then every 6 h while the app runs.
    func startSchedule() {
        guard scheduleTask == nil else { return }
        let schedule = UpdateSchedule(
            isE2E: environment.isE2E, firstCheckMilliseconds: environment.updateFirstCheckMilliseconds,
            intervalMilliseconds: environment.updateIntervalMilliseconds)
        scheduleTask = Task { [weak self] in
            var done = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(schedule.delay(afterChecks: done)))
                guard !Task.isCancelled, let self else { return }
                done += 1
                let on = UpdateSchedule.checksAutomatically(
                    preference: settings.automatic, isDistribution: isDistribution, isE2E: environment.isE2E,
                    hasFeedOverride: environment.updateFeed != nil)
                if on, UpdateSchedule.mayCheckNow(state) {
                    automaticChecks += 1
                    check(manual: false)
                }
            }
        }
    }

    // MARK: checking

    /// Ask for the latest release. By hand every answer shows (Settings); by the schedule a failure changes nothing.
    func check(manual: Bool) {
        guard UpdateSchedule.mayCheckNow(state) else { return }
        let before = state
        state = .checking
        guard let feed = feedURL else {
            finishCheck(.failed(.network(String(localized: "This build has no update address."))), manual: manual, before: before)
            return
        }
        requests += 1
        let version = currentVersion
        let etag = settings.cachedFeed == nil ? nil : settings.etag
        let cached = settings.cachedFeed
        Task {
            let result = await Self.fetch(feed, version: version, etag: etag)
            switch result {
            case .failure(let failure):
                finishCheck(.failed(failure), manual: manual, before: before)
            case .body(let data, let tag):
                update {
                    $0.lastChecked = Date()
                    $0.etag = tag
                    $0.cachedFeed = tag == nil ? nil : String(data: data, encoding: .utf8)
                }
                finishCheck(UpdateCheckOutcome.decide(current: version, feed: data), manual: manual, before: before)
            case .notModified:
                update { $0.lastChecked = Date() }
                finishCheck(UpdateCheckOutcome.decide(current: version, feed: Data((cached ?? "").utf8)), manual: manual, before: before)
            }
        }
    }

    private func finishCheck(_ outcome: UpdateCheckOutcome, manual: Bool, before: UpdateState) {
        switch outcome {
        case .available(let release):
            known = release
            state = .available(release)
        case .upToDate:
            known = nil
            state = .upToDate
        case .failed(let failure):
            // an automatic check that fails says nothing: the state is what it was, and the next check tries again
            state = manual ? .failed(failure) : before
        }
    }

    private enum Fetched: Sendable {
        case body(Data, etag: String?)
        case notModified
        case failure(UpdateFailure)
    }

    @concurrent
    private static func fetch(_ url: URL, version: String, etag: String?) async -> Fetched {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("SuperExplorer/\(version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.unreadableAnswer) }
            switch http.statusCode {
            case 200: return .body(data, etag: http.value(forHTTPHeaderField: "ETag"))
            case 304: return .notModified
            case 403, 429: return .failure(.rateLimited)
            case 404: return .failure(.noReleases)
            default: return .failure(.serverError(http.statusCode))
            }
        } catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .failure(.offline)
            default: return .failure(.network(error.localizedDescription))
            }
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: installing

    /// One click: download, check, stage, then quit — and the swap reopens the app as the new version.
    func install() {
        switch state {
        case .readyToRestart:
            requestRestart()
            return
        case .checking, .downloading, .preparing: return
        default: break
        }
        guard let release = known, installTask == nil else { return }
        installTask = Task { [weak self] in
            await self?.run(release)
            self?.installTask = nil
        }
    }

    private func run(_ release: UpdateRelease) async {
        state = .downloading(0)
        let isE2E = environment.isE2E
        let running = UpdateInstaller.Running(
            bundle: Bundle.main.bundleURL, identity: runningIdentity, isE2E: isE2E, isDistribution: isDistribution)
        let cache = cacheFolder
        do {
            let image = try await UpdateInstaller.download(release.asset, into: cache, isE2E: isE2E, version: currentVersion) { [weak self] fraction in
                Task { @MainActor in self?.downloadProgress(fraction) }
            }
            downloaded = image
            if let obstacle = placementObstacle(for: running) { throw UpdateFailure.cannotReplace(obstacle) }
            state = .preparing
            stagedURL = try await UpdateInstaller.stage(image: image, release: release, running: running, scratch: cache)
            state = .readyToRestart
            requestRestart()
        } catch let failure as UpdateFailure {
            fail(failure)
        } catch is CancellationError {
            state = .available(release)
        } catch {
            fail(.stagingFailed(error.localizedDescription))
        }
    }

    private func downloadProgress(_ fraction: Double) {
        guard case .downloading(let shown) = state else { return }
        // the capsule says whole percents: no new state (and no layout) for less
        if UpdateWords.percent(fraction) != UpdateWords.percent(shown) { state = .downloading(min(1, max(0, fraction))) }
    }

    /// Nothing was replaced: the state says why, an alert says it in words, and where the app cannot replace itself it offers the image.
    private func fail(_ failure: UpdateFailure) {
        state = .failed(failure)
        let image = failure.offersDiskImage ? downloaded : nil
        guard let window = services.windows.focused?.window else { return }
        let title = failure.offersDiskImage ? String(localized: "Super Explorer can't update itself here") : String(localized: "Super Explorer couldn't be updated")
        let detail = failure.words + " " + String(localized: "Nothing was changed.")
        if let image {
            FileOpAlerts.shared.show(
                title: title, detail: detail + " " + String(localized: "You can open the disk image and drag the new version to Applications yourself."),
                buttons: [String(localized: "Open Disk Image"), String(localized: "Cancel")], on: window
            ) { [services] choice in
                if choice == 0 { services.opener.open(image) }  // the system opens it — not through our own installer route (X15)
            }
        } else {
            FileOpAlerts.shared.show(title: title, detail: detail, on: window)
        }
    }

    private func placementObstacle(for running: UpdateInstaller.Running) -> UpdateFailure.CannotReplace? {
        let bundle = running.bundle
        let parent = bundle.deletingLastPathComponent()
        let readOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        return UpdatePlacement.obstacle(
            .init(
                bundlePath: bundle.path, parentWritable: FileManager.default.isWritableFile(atPath: parent.path),
                bundleWritable: FileManager.default.isWritableFile(atPath: bundle.path), volumeReadOnly: readOnly,
                isDevelopmentBuild: running.identity.teamID == nil, isE2E: running.isE2E))
    }

    /// Where downloads wait: `~/Library/Caches/Super Explorer/Updates` (under a test run, inside its user-data folder).
    private var cacheFolder: URL {
        if environment.isE2E { return environment.userData.appendingPathComponent("Updates", isDirectory: true) }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("Super Explorer/Updates", isDirectory: true)
    }

    /// Ask the app to quit the way ⌘Q does (the busy-terminal question, transfers and the session all run). Held back = the new version waits.
    private func requestRestart() {
        relaunchAfterQuit = true
        NSApp.terminate(nil)
    }

    /// The user answered the quit's question with Cancel: the new version waits, and a quit the user does later swaps without reopening.
    func quitWasCancelled() { relaunchAfterQuit = false }

    // MARK: the swap at quit

    /// `NSApplication.willTerminateNotification`: the quit is going ahead. If a new version waits next to the app, it takes the old one's place now.
    func willTerminate() {
        guard case .readyToRestart = state, let staged = stagedURL else { return }
        let result = UpdateSwap.perform(
            staged: staged, running: Bundle.main.bundleURL, trasher: environment.trashDirectory.map(Trasher.folder) ?? .system,
            relaunch: relaunchAfterQuit ? .after(pid: ProcessInfo.processInfo.processIdentifier) : .none,
            testRecord: environment.isE2E ? environment.userData.appendingPathComponent("e2e-relaunch.json") : nil)
        if case .failed(let why) = result { swapFailure = why }
    }

    @ObservationIgnored private(set) var swapFailure: String?

    // MARK: launch

    /// A staging copy a crashed run left next to the app goes (a run that is still alive keeps its own).
    func removeLeftovers() {
        let folder = Bundle.main.bundleURL.deletingLastPathComponent()
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            where UpdateStaging.isLeftover(name, ownPID: own, isAlive: { kill($0, 0) == 0 || errno == EPERM }) {
                try? fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    // MARK: for the test driver

    var failure: UpdateFailure? {
        if case .failed(let failure) = state { return failure }
        return nil
    }

    var progress: Double? {
        if case .downloading(let fraction) = state { return fraction }
        return nil
    }

    var stateName: String {
        switch state {
        case .idle: "idle"
        case .checking: "checking"
        case .upToDate: "upToDate"
        case .available: "available"
        case .downloading: "downloading"
        case .preparing: "preparing"
        case .readyToRestart: "readyToRestart"
        case .failed: "failed"
        }
    }

    var capsuleTitle: String? { UpdateWords.capsuleTitle(state: state, known: known) }
}
