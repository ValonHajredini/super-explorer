import AppKit
import Observation
import CoreGraphics
import QuickLookThumbnailing
import SuperExplorerCore

/// Folder icons as Finder draws them (X16). On macOS 27 `NSWorkspace.icon(forFile:)` and `effectiveIcon` answer the PLAIN generic folder
/// for every folder — no paper sheet between the flaps when something is inside, no colour. Quick Look's icon representation
/// (`QLThumbnailGenerator` with `.icon`) answers exactly Finder's icon: the sheet for a folder that holds something, the folder's colour
/// (its colour TAG, see `FolderColor`), the special folders' glyphs (Downloads, Applications…) and a customised icon. It is cheap
/// (300 folders in 0.04–0.11 s, the first answer in 5–40 ms), so every folder a view shows asks.
///
/// **Nothing ever waits.** `icon(for:)` answers from the cache or `nil` — and on a miss queues ONE Quick Look request (deduplicated per
/// path and size); the caller draws today's `NSWorkspace` icon meanwhile, and when the answer lands `didChange` is posted and every
/// surface (`FolderIconSurface`) redraws the rows / tiles of those paths. An invalidated icon (a tag changed, something was put into
/// the folder) keeps showing the old picture until the new one arrives — no flicker.
@MainActor
final class FolderIcons {
    static let shared = FolderIcons()

    /// Posted on the main thread when better icons arrived. `userInfo["paths"]` is the `Set<String>` of the folders whose icon changed.
    static let didChange = Notification.Name("app.superexplorer.folderIcons.didChange")

    private struct Key: Hashable {
        let path: String
        let pixels: Int
    }

    private struct Slot {
        var image: NSImage
        var stamp: Date?
        var stale: Bool
        var tick: Int
        var cost: Int
        /// When the picture was made (or asked for and failed): a lookup that has no modification time to compare — a bare path — treats
        /// an old picture as stale (`pathLifetime`), so a folder that gained its first item behind a tab's back is drawn again.
        var made: Date
    }

    /// How long a picture asked for by bare path is trusted before it is asked again (the old one keeps showing meanwhile).
    private static let pathLifetime: TimeInterval = 15
    /// How long a folder Quick Look could not draw is left alone (no retry on every paint).
    private static let failureLifetime: TimeInterval = 30
    private var failedAt: [Key: Date] = [:]

    private var slots: [Key: Slot] = [:]
    private var totalCost = 0
    private var tick = 0
    private static let costLimit = 48 * 1024 * 1024

    /// Requests in flight, and the ones waiting for a slot (newest served first: what is on screen now asked last).
    private var inFlight = Set<Key>()
    private var restart = Set<Key>()
    private var queue: [(key: Key, points: CGFloat, scale: CGFloat, stamp: Date?)] = []
    static let maxInFlight = 12
    private static let maxQueued = 3_000

    /// Whether a path is a real folder (not a package, a link, the volume root), remembered per path.
    private var folderKinds: [String: Bool] = [:]

    // test counters (`features.folderIcons`)
    private(set) var requests = 0
    private(set) var cacheHits = 0
    private(set) var invalidations = 0
    private(set) var arrivals = 0
    private(set) var failures = 0

    // MARK: asking

    /// Does a folder entry get Quick Look's icon? Real folders only: packages, apps, files and links (which carry the alias arrow
    /// only `NSWorkspace` draws) keep their icon.
    func applies(to entry: FileEntry) -> Bool { entry.isDirectory && !entry.isPackage && !entry.isLink }

    /// The Quick Look icon of the folder `entry` for `points` at `scale`, or `nil` (not a folder this applies to, or the answer is on
    /// its way — draw the `NSWorkspace` icon meanwhile). The entry's modification time is the cheap safety net: a changed stamp
    /// makes the cached picture stale (still returned, asked again).
    func icon(for entry: FileEntry, points: CGFloat, scale: CGFloat) -> NSImage? {
        guard applies(to: entry) else { return nil }
        return lookup(path: entry.url.path, points: points, scale: scale, stamp: entry.modified)
    }

    /// The same for a bare path (tabs, the path bar, the preview card): looks at the disk once per path to see it is a real folder.
    func icon(forPath path: String, points: CGFloat, scale: CGFloat) -> NSImage? {
        guard isRealFolder(path) else { return nil }
        return lookup(path: path, points: points, scale: scale, stamp: nil)
    }

    /// The screen scale for callers that do not know the window's (`IconProvider`): the main screen's.
    static var defaultScale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

    /// The first-run Welcome window is open (ON1): Quick Look reads a folder to decide its paper sheet, and Desktop, Documents and Downloads are
    /// the folders macOS asks about, so until the user has pressed "Allow Access…" (or left) they keep the plain `NSWorkspace` icon.
    private(set) var holdsPrivacyGuarded = false

    func setHoldsPrivacyGuarded(_ hold: Bool, home: URL) {
        guard hold != holdsPrivacyGuarded else { return }
        holdsPrivacyGuarded = hold
        guard !hold else { return }
        // let go: the surfaces draw these three again, and they ask Quick Look now
        let paths = Set(WelcomeFolders.urls(home: home).map(\.path))
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["paths": paths])
    }

    private func lookup(path: String, points: CGFloat, scale: CGFloat, stamp: Date?) -> NSImage? {
        if holdsPrivacyGuarded, FolderErrors.isPrivacyGuarded(path, home: AppServices.shared.environment.home.path, volumes: []) { return nil }
        let pixels = max(1, Int((points * scale).rounded()))
        let key = Key(path: path, pixels: pixels)
        FolderIconSurfaces.shared.demandSeen()
        tick += 1
        if var slot = slots[key] {
            slot.tick = tick
            if let stamp {
                if let known = slot.stamp, known != stamp { slot.stale = true; slot.stamp = stamp }
            } else if !slot.stale, Date().timeIntervalSince(slot.made) > Self.pathLifetime {
                slot.stale = true
            }
            slots[key] = slot
            cacheHits += 1
            if slot.stale { enqueue(key, points: points, scale: scale, stamp: stamp ?? slot.stamp) }
            return slot.image
        }
        if let failed = failedAt[key] {
            if Date().timeIntervalSince(failed) < Self.failureLifetime { return nil }
            failedAt[key] = nil
        }
        enqueue(key, points: points, scale: scale, stamp: stamp)
        return nil
    }

    private func isRealFolder(_ path: String) -> Bool {
        if let known = folderKinds[path] { return known }
        var info = stat()
        var result = false
        if path != "/", lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
            result = !Packages.isPackageName((path as NSString).lastPathComponent)
        }
        if folderKinds.count > 20_000 { folderKinds.removeAll(keepingCapacity: true) }
        folderKinds[path] = result
        return result
    }

    // MARK: staying right

    /// These folders' icons may be out of date (a tag changed, something was put into the folder or taken out): they keep showing
    /// what they show and ask again. Only folders that were ever asked for cost anything.
    func invalidate(paths: some Collection<String>) {
        var any = false
        for path in paths {
            let known = knownPixels(of: path)
            guard !known.isEmpty else { continue }
            any = true
            for pixels in known {
                let key = Key(path: path, pixels: pixels)
                failedAt[key] = nil
                slots[key]?.stale = true
                if inFlight.contains(key) { restart.insert(key) }
            }
            // the entry's own listing re-asks on the next paint; views that are not repainted are told when the answer lands
            for pixels in known { enqueueStale(Key(path: path, pixels: pixels)) }
        }
        if any { invalidations += 1 }
    }

    /// The colour each folder had when Quick Look was last asked for its icon: a tag change that leaves it as it was (a tag called
    /// "Work" added) costs no new request.
    private var colorWhenAsked: [String: TagColor] = [:]

    /// The colour a folder's tags give it right now (`FolderColor`): one `getxattr`.
    private static func colorNow(of path: String) -> TagColor {
        guard case .tags(let raws) = TagStorage.readRaw(URL(fileURLWithPath: path)) else { return .none }
        return FolderColor.color(ofRaws: raws, standard: TagStore.shared.standard)
    }

    /// These folders' tags changed (`TagStore.didChange`): the ones whose COLOUR is no longer the one their icon was made for are asked again.
    func tagsChanged(paths: some Collection<String>) {
        if colorWhenAsked.count > 30_000 { colorWhenAsked.removeAll(keepingCapacity: true) }
        invalidate(paths: paths.filter { path in colorWhenAsked[path].map { $0 != Self.colorNow(of: path) } ?? false })
    }

    /// Something happened directly inside these child folders of `folder` (`names` = their names, `nil` = look at every one).
    func childrenChanged(in folder: URL, names: Set<String>?) {
        let prefix = folder.path == "/" ? "/" : folder.path + "/"
        if let names {
            invalidate(paths: names.map { prefix + $0 })  // (not through a `URL`: that asks the disk about every name)
        } else {
            let direct = Set(slots.keys.map(\.path).filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") })
            invalidate(paths: direct)
        }
    }

    private var pixelsByPath: [String: Set<Int>] = [:]

    /// The cached folders directly under `prefix` (a folder path + "/") whose picture was made for a known modification time.
    fileprivate func knownStamps(under prefix: String) -> [(String, Date)] {
        var seen = Set<String>()
        var out: [(String, Date)] = []
        for (key, slot) in slots where key.path.hasPrefix(prefix) && !key.path.dropFirst(prefix.count).contains("/") {
            guard let stamp = slot.stamp, seen.insert(key.path).inserted else { continue }
            out.append((key.path, stamp))
        }
        return out
    }

    private func knownPixels(of path: String) -> Set<Int> { pixelsByPath[path] ?? [] }

    private func enqueueStale(_ key: Key) {
        guard let scale = lastScale[key.pixels], let points = lastPoints[key.pixels] else { return }
        enqueue(key, points: points, scale: scale, stamp: slots[key]?.stamp)
    }

    private var lastScale: [Int: CGFloat] = [:]
    private var lastPoints: [Int: CGFloat] = [:]

    // MARK: requests

    private func enqueue(_ key: Key, points: CGFloat, scale: CGFloat, stamp: Date?) {
        lastScale[key.pixels] = scale
        lastPoints[key.pixels] = points
        pixelsByPath[key.path, default: []].insert(key.pixels)
        if pixelsByPath.count > 30_000 { pixelsByPath.removeAll(keepingCapacity: true) }
        guard !inFlight.contains(key) else { return }
        if let waiting = queue.firstIndex(where: { $0.key == key }) { queue.remove(at: waiting) }  // newest first: ask again, at the top
        queue.append((key, points, scale, stamp))
        if queue.count > Self.maxQueued { queue.removeFirst(queue.count - Self.maxQueued / 2) }
        pump()
    }

    private func pump() {
        while inFlight.count < Self.maxInFlight, let job = queue.popLast() {
            inFlight.insert(job.key)
            requests += 1
            colorWhenAsked[job.key.path] = Self.colorNow(of: job.key.path)
            let url = URL(fileURLWithPath: job.key.path, isDirectory: true)
            Task { [weak self] in
                let made = await Self.generate(url: url, points: job.points, scale: job.scale, pixels: job.key.pixels)
                self?.arrived(job.key, made, stamp: job.stamp, points: job.points)
            }
        }
    }

    private func arrived(_ key: Key, _ made: BakedIcon?, stamp: Date?, points: CGFloat) {
        inFlight.remove(key)
        defer { pump() }
        guard let made else {
            failures += 1
            // keep what is shown; a stale slot stops asking until it is invalidated again, and a folder with no picture at all is
            // not asked for on every paint (`failedAt`)
            restart.remove(key)
            if slots[key] != nil {
                slots[key]?.stale = false
                slots[key]?.made = Date()
            } else {
                if failedAt.count > 2_000 { failedAt.removeAll(keepingCapacity: true) }
                failedAt[key] = Date()
            }
            return
        }
        arrivals += 1
        let image = NSImage(cgImage: made.image, size: NSSize(width: points, height: points))
        tick += 1
        let cost = made.image.width * made.image.height * 4
        if let old = slots[key] { totalCost -= old.cost }
        slots[key] = Slot(image: image, stamp: stamp, stale: false, tick: tick, cost: cost, made: Date())
        totalCost += cost
        trim()
        if restart.remove(key) != nil {
            slots[key]?.stale = true
            enqueue(key, points: points, scale: lastScale[key.pixels] ?? Self.defaultScale, stamp: stamp)
        }
        changed.insert(key.path)
        scheduleNotify()
    }

    /// One notification for a burst of answers.
    private var changed = Set<String>()
    private var notifyScheduled = false

    private func scheduleNotify() {
        guard !notifyScheduled else { return }
        notifyScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self else { return }
            self.notifyScheduled = false
            let paths = self.changed
            self.changed = []
            guard !paths.isEmpty else { return }
            FolderIconsGeneration.shared.bump(for: paths)
            NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["paths": paths])
        }
    }

    /// The least recently used pictures go when memory is over its limit.
    private func trim() {
        guard totalCost > Self.costLimit else { return }
        let oldest = slots.sorted { $0.value.tick < $1.value.tick }
        for (key, slot) in oldest {
            guard totalCost > Self.costLimit * 3 / 4 else { break }
            slots[key] = nil
            totalCost -= slot.cost
        }
    }

    /// What Quick Look answered: the icon as a bitmap of the size asked for (sendable across the actors).
    struct BakedIcon: Sendable { let image: CGImage }

    /// Quick Look's icon of the folder, off the main thread, drawn into a bitmap of exactly `pixels` (Quick Look answers a bigger one
    /// than a small row needs; 256 × 256 × 4 bytes per folder would be 8 MB for 32 folders).
    @concurrent private static func generate(url: URL, points: CGFloat, scale: CGFloat, pixels: Int) async -> BakedIcon? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: points, height: points), scale: scale, representationTypes: .icon)
        let source: CGImage? = await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.cgImage)
            }
        }
        guard let source else { return nil }
        if source.width <= pixels, source.height <= pixels { return BakedIcon(image: source) }
        let space = source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard
            let context = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return BakedIcon(image: source) }
        context.interpolationQuality = .high
        // keep the picture's proportions: it is square for a folder, but never stretch whatever Quick Look answers
        let ratio = CGFloat(source.width) / CGFloat(max(1, source.height))
        let box = ratio >= 1 ? CGSize(width: CGFloat(pixels), height: CGFloat(pixels) / ratio) : CGSize(width: CGFloat(pixels) * ratio, height: CGFloat(pixels))
        context.draw(
            source, in: CGRect(x: (CGFloat(pixels) - box.width) / 2, y: (CGFloat(pixels) - box.height) / 2, width: box.width, height: box.height))
        return BakedIcon(image: context.makeImage() ?? source)
    }

    // MARK: for the test driver

    /// The icon as it would be drawn right now, without asking for anything (`nil` = not known yet).
    func cachedImage(forPath path: String, points: CGFloat) -> (image: NSImage, stale: Bool)? {
        let wanted = Int((points * Self.defaultScale).rounded())
        guard let sizes = pixelsByPath[path], let pixels = sizes.contains(wanted) ? wanted : sizes.min(by: { abs($0 - wanted) < abs($1 - wanted) }),
            let slot = slots[Key(path: path, pixels: pixels)]
        else { return nil }
        return (slot.image, slot.stale)
    }

    var cachedCount: Int { slots.count }
}

extension FolderIcons {
    /// A watcher that was only just started is blind until it is live: look at the child folders whose icons were asked for once more
    /// by their modification time (a `stat` each, the cached ones only) and ask again for the ones that changed in the meantime.
    func verifyChildren(of folder: URL) {
        let prefix = folder.path == "/" ? "/" : folder.path + "/"
        var changed: [String] = []
        for (path, stamp) in knownStamps(under: prefix) {
            var info = stat()
            guard stat(path, &info) == 0 else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
            if abs(modified.timeIntervalSince(stamp)) > 0.01 {
                changed.append(path)
                for pixels in pixelsByPath[path] ?? [] { slots[Key(path: path, pixels: pixels)]?.stamp = modified }
            }
        }
        invalidate(paths: changed)
    }
}

/// A counter SwiftUI can observe: bumped when folder icons arrive, so a card that drew a folder's icon in its `body` draws it again.
@Observable
final class FolderIconsGeneration {
    static let shared = FolderIconsGeneration()
    private(set) var value = 0
    /// The paths a SwiftUI body drew a folder icon of (`touch`): only an arrival for one of them redraws those bodies — a scroll through a
    /// big folder, answered folder by folder, does not redraw the preview card and the status bar every 30 ms.
    @ObservationIgnored private var observed = Set<String>()

    /// Called while drawing the icon of `path` (inside a body, it makes the body depend on `value`).
    func touch(_ path: String) {
        if observed.count > 20_000 { observed.removeAll(keepingCapacity: true) }
        observed.insert(path)
        _ = value
    }

    func bump(for paths: Set<String>) {
        if !observed.isDisjoint(with: paths) { value += 1 }
    }
}
