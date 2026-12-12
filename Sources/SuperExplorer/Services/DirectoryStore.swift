import Foundation
import SuperExplorerCore

/// The listing of one folder, shared by every pane / window that shows it. Stale-while-revalidate: a folder visited a
/// moment ago shows its last entries at once and refreshes underneath. Lists off the main thread; while somebody is
/// subscribed it also watches the folder (FSEvents) and re-lists when it changes.
final class DirectoryListing {
    enum Failure: Equatable { case message(String, code: Int) }

    let url: URL
    private(set) var entries: [FileEntry] = []
    /// `true` once a listing finished (successfully or not).
    private(set) var hasLoaded = false
    private(set) var failure: Failure?
    /// The `errno` behind `failure` (`EPERM` macOS says no, `EACCES` the folder says no, `ENOENT` it is gone…), when one can be named —
    /// `FolderErrors.posixCode(of:)`; `failure`'s own `code` is a Cocoa code and cannot tell the first two apart (R1).
    private(set) var failurePosix: Int32?
    /// Increments after every finished listing.
    private(set) var completedRefreshes = 0
    /// How long the last listing took to read the folder, in ms (reported by the test driver).
    private(set) var lastListMilliseconds: Double = 0
    /// Last time somebody subscribed (the store evicts the least recently used).
    fileprivate(set) var lastUsed = Date()

    private var subscribers: [UUID: @MainActor () -> Void] = [:]
    private var watchToken: DirectoryWatcher.Token?
    private var inFlight = false
    private var rerun = false
    /// The folder's stamp from just before the last listing read it (see `DirectoryVerify`).
    private var listedStamp: Date?
    /// A new watch was started and has not been verified yet.
    private var verifyPending = false
    /// A listing started while the folder was watched, and that watch has not ended since.
    private var listedUnderWatch = false
    private let watcher: DirectoryWatcher
    /// A test seam (`DirectoryStore.listFault`): an error to fail with instead of listing the folder.
    private let fault: (@Sendable (URL) -> Error?)?

    init(url: URL, watcher: DirectoryWatcher, fault: (@Sendable (URL) -> Error?)? = nil) {
        self.url = url
        self.watcher = watcher
        self.fault = fault
    }

    /// Be told when `entries` / `failure` changed. Cancel the subscription to stop (and to let the watch go).
    final class Subscription {
        fileprivate let id: UUID
        fileprivate weak var listing: DirectoryListing?
        init(id: UUID, listing: DirectoryListing) {
            self.id = id
            self.listing = listing
        }
        func cancel() {
            listing?.unsubscribe(id)
            listing = nil
        }
        deinit { MainActor.assumeIsolated { cancel() } }
    }

    /// Somebody already keeps this listing current: the folder is watched, and a listing started under that watch (it may still be
    /// on its way — its subscribers hear when it lands). What it read plus the watch make `entries` as fresh as a new listing would.
    /// A listener that joins a folder which MAY be on screen subscribes with `refreshing: !listing.isKeptCurrent` (the preview pane's
    /// folder card): it shares the pane's listing and watch when the folder is on screen, and lists for itself only when nobody does.
    var isKeptCurrent: Bool { watchToken != nil && listedUnderWatch }

    /// `refreshing: false` = "tell me about listings that happen anyway": no list of its own is started, so a listener that only
    /// follows a folder some pane already shows (T1's tags) does not make every tile of it load again.
    func subscribe(refreshing: Bool = true, _ onChange: @escaping @MainActor () -> Void) -> Subscription {
        let id = UUID()
        subscribers[id] = onChange
        lastUsed = Date()
        if watchToken == nil {
            watchToken = watcher.watch(url) { [weak self] in self?.refresh() }
            verifyPending = true
        }
        if refreshing { refresh() }
        return Subscription(id: id, listing: self)
    }

    fileprivate func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
        if subscribers.isEmpty {
            watchToken?.cancel()
            watchToken = nil
            listedUnderWatch = false  // nobody watches: what is cached may be stale from now on
        }
    }

    var subscriberCount: Int { subscribers.count }

    /// List again (coalesced: a refresh asked for while one runs makes exactly one more).
    func refresh() {
        if inFlight {
            rerun = true
            return
        }
        inFlight = true
        if watchToken != nil { listedUnderWatch = true }
        let target = url
        let started = ContinuousClock.now
        Task { [weak self] in
            let result: Result<DirectoryLister.Stamped, Error>
            if let injected = self?.fault?(target) {
                result = .failure(injected)
            } else {
                do { result = .success(try await DirectoryLister.listStamped(target)) } catch { result = .failure(error) }
            }
            self?.lastListMilliseconds = started.duration(to: .now).milliseconds
            self?.finish(result)
        }
    }

    /// A stream that has only just started is blind: look at the folder's stamp once, shortly after, and list again if it moved.
    private func scheduleVerify() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(DirectoryVerify.delayMilliseconds))
            guard let self, self.subscriberCount > 0, let listed = self.listedStamp else { return }
            let current = await DirectoryLister.stampOf(self.url)
            if DirectoryVerify.shouldRelist(listed: listed, current: current) { self.refresh() }
        }
    }

    private func finish(_ result: Result<DirectoryLister.Stamped, Error>) {
        inFlight = false
        hasLoaded = true
        completedRefreshes += 1
        switch result {
        case .success(let listing):
            entries = listing.entries
            listedStamp = listing.stamp
            failure = nil
            failurePosix = nil
            if verifyPending {
                verifyPending = false
                scheduleVerify()
            }
        case .failure(let error):
            let ns = error as NSError
            let f = Failure.message(ns.localizedDescription, code: ns.code)
            entries = []
            failure = f
            failurePosix = FolderErrors.posixCode(of: error)
        }
        // subscribers hear about EVERY finished listing (selection pruning waits for a fresh one); they compare themselves
        notify()
        if rerun {
            rerun = false
            refresh()
        }
    }

    private func notify() {
        for handler in subscribers.values { handler() }
    }
}

/// All listings, by the path the pane names (normalised, NOT symlink-resolved: a pane at `/tmp/x` and one at
/// `/private/tmp/x` each get entries whose URLs start with their own path — keyed by real path the second pane got the
/// first one's URLs, so its selection and its `entry:` identifiers named a different path than its folder. They still
/// share ONE FSEvents stream: the watcher is the one that goes by real path). A small LRU keeps recently visited folders
/// for instant Back.
final class DirectoryStore {
    let watcher: DirectoryWatcher

    init(watchStartDelayMilliseconds: Int = 0) {
        watcher = DirectoryWatcher(startDelayMilliseconds: watchStartDelayMilliseconds)
    }

    private var listings: [String: DirectoryListing] = [:]
    private let capacity = 40
    /// **Only under `SE_E2E=1`** (R1's `SE_FAKE_EPERM`): decides, for a folder about to be listed, an error to fail with instead — a
    /// test cannot make the real privacy prompt say no. Set once at launch, before any listing exists; listings made later copy it.
    var listFault: (@Sendable (URL) -> Error?)?

    func listing(for url: URL) -> DirectoryListing {
        let folder = url.fileNormalized
        let key = folder.path
        if let l = listings[key] {
            l.lastUsed = Date()
            return l
        }
        if listings.count >= capacity {
            // evict the least recently used listing nobody is looking at
            if let victim = listings.filter({ $0.value.subscriberCount == 0 }).min(by: { $0.value.lastUsed < $1.value.lastUsed }) {
                listings[victim.key] = nil
            }
        }
        let l = DirectoryListing(url: folder, watcher: watcher, fault: listFault)
        listings[key] = l
        return l
    }

    /// The listing of `url` if the folder was visited recently — never creates one (file operations use it to refresh
    /// a folder somebody may be showing: `directories.cached(url)?.refresh()`).
    func cached(_ url: URL) -> DirectoryListing? { listings[url.fileNormalized.path] }

    /// List `url` again if somebody shows it or it is cached (after a file operation; FSEvents would also say so ~150 ms later).
    func refresh(_ url: URL) { cached(url)?.refresh() }

    var watchedFolderCount: Int { watcher.watchedFolderCount }
    var cachedListingCount: Int { listings.count }
}
