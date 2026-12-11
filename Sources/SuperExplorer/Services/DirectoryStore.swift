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
    /// Increments after every finished listing.
    private(set) var completedRefreshes = 0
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
    private let watcher: DirectoryWatcher

    init(url: URL, watcher: DirectoryWatcher) {
        self.url = url
        self.watcher = watcher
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

    func subscribe(_ onChange: @escaping @MainActor () -> Void) -> Subscription {
        let id = UUID()
        subscribers[id] = onChange
        lastUsed = Date()
        if watchToken == nil {
            watchToken = watcher.watch(url) { [weak self] in self?.refresh() }
            verifyPending = true
        }
        refresh()
        return Subscription(id: id, listing: self)
    }

    fileprivate func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
        if subscribers.isEmpty {
            watchToken?.cancel()
            watchToken = nil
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
        let target = url
        Task { [weak self] in
            let result: Result<DirectoryLister.Stamped, Error>
            do { result = .success(try await DirectoryLister.listStamped(target)) } catch { result = .failure(error) }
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
            if verifyPending {
                verifyPending = false
                scheduleVerify()
            }
        case .failure(let error):
            let ns = error as NSError
            let f = Failure.message(ns.localizedDescription, code: ns.code)
            entries = []
            failure = f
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

/// All listings, by real path. A small LRU keeps recently visited folders for instant Back.
final class DirectoryStore {
    let watcher: DirectoryWatcher

    init(watchStartDelayMilliseconds: Int = 0) {
        watcher = DirectoryWatcher(startDelayMilliseconds: watchStartDelayMilliseconds)
    }

    private var listings: [String: DirectoryListing] = [:]
    private let capacity = 40

    func listing(for url: URL) -> DirectoryListing {
        let key = url.realPath
        if let l = listings[key] {
            l.lastUsed = Date()
            return l
        }
        if listings.count >= capacity {
            // evict the least recently used listing nobody is looking at
            if let victim = listings.values.filter({ $0.subscriberCount == 0 }).min(by: { $0.lastUsed < $1.lastUsed }) {
                listings[victim.url.realPath] = nil
            }
        }
        let l = DirectoryListing(url: url, watcher: watcher)
        listings[key] = l
        return l
    }

    var watchedFolderCount: Int { watcher.watchedFolderCount }
    var cachedListingCount: Int { listings.count }
}
