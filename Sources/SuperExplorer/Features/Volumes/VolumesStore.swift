import AppKit
import Observation
import SuperExplorerCore

/// The Locations: this Mac's boot volume and every drive, disk image and network share that is mounted, with their free
/// space. One store for the app. It follows `NSWorkspace`'s didMount / didUnmount / didRename notifications — plug a drive
/// in and its row appears, eject it and the row goes and any pane that was inside it moves home.
///
/// Under `SE_E2E=1` with `SE_VOLUMES_DIR` the list is that folder's contents instead (see `VolumeLister.fixture`), a change
/// to the folder counts as a mount / unmount, and Eject only records the request (a drive whose folder holds a file named
/// `.busy` refuses, like a drive some program is using) — a test removes the folder to "unplug" it.
@Observable
final class VolumesStore {
    static let shared = VolumesStore()

    private(set) var volumes: [VolumeInfo] = []
    /// Eject requests the fixture mode recorded (the test state reports them), as the paths asked about.
    private(set) var recordedEjects: [String] = []

    @ObservationIgnored private var ejectedFixtureDrives = Set<String>()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var fixtureDirectory: URL?
    @ObservationIgnored private var folderWatcher: DispatchSourceFileSystemObject?

    private init() {}

    // MARK: start

    func start() {
        guard !started else { return }
        started = true
        fixtureDirectory = AppServices.shared.environment.volumesDir
        // this Mac is there from the first frame; the rest of the list (and every number) is read off the main thread
        if let directory = fixtureDirectory {
            // a test never shows the developer's own disk name, not even for the first frame (a local temp folder: instant)
            volumes = VolumeLister.fixture(directory, capacity: false)
        } else {
            volumes = [VolumeInfo(name: FileManager.default.displayName(atPath: "/"), path: "/", kind: .boot)]
        }
        Task { await refresh() }

        if let directory = fixtureDirectory {
            watchFixture(directory)
        } else {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in await self?.refresh() }
                }
            }
        }
    }

    /// The stand-in for mount notifications: a change in the volumes folder.
    private func watchFixture(_ directory: URL) {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in await self?.refresh() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        folderWatcher = source
    }

    // MARK: reading

    /// The volume a folder lives on.
    func volume(for url: URL) -> VolumeInfo? { VolumeList.volume(for: url.path, in: volumes) }

    /// Read every volume again (off the main thread) and publish what changed. Several asks at once collapse into one more pass.
    func refresh() async {
        guard started else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            let fresh = await Self.read(fixture: fixtureDirectory, ejected: ejectedFixtureDrives)
            // a fixture drive that is gone from the folder is "plugged in again" the next time the folder has it
            if fixtureDirectory != nil { ejectedFixtureDrives.formIntersection(Set(fresh.map { ($0.path as NSString).lastPathComponent })) }
            apply(fresh)
        } while refreshAgain
    }

    /// Re-read just the free space of the volume `url` is on (navigation, the disk card's 30 s tick) — no full listing, so a
    /// slow network share is not asked about every time a folder opens.
    func refreshCapacity(for url: URL) async {
        guard let volume = volume(for: url) else { return }
        let numbers = await Self.capacity(of: volume.path)
        guard let index = volumes.firstIndex(where: { $0.path == volume.path }) else { return }
        guard volumes[index].total != numbers.total || volumes[index].available != numbers.available else { return }
        volumes[index].total = numbers.total
        volumes[index].available = numbers.available
    }

    @concurrent
    private nonisolated static func capacity(of path: String) async -> (total: Int64?, available: Int64?) {
        VolumeLister.capacity(ofVolumeAt: path)
    }

    @concurrent
    private nonisolated static func read(fixture: URL?, ejected: Set<String>) async -> [VolumeInfo] {
        if let fixture { return VolumeLister.fixture(fixture, capacity: true, ejected: ejected) }
        return VolumeLister.system(capacity: true)
    }

    private func apply(_ fresh: [VolumeInfo]) {
        guard fresh != volumes else { return }
        let gone = VolumeList.removed(from: volumes, to: fresh).filter { $0.kind != .boot }
        volumes = fresh
        if !gone.isEmpty { moveAwayFrom(gone) }
    }

    /// A pane that was browsing a volume that is no longer there goes home (there is no folder left to show).
    private func moveAwayFrom(_ gone: [VolumeInfo]) {
        let home = AppServices.shared.environment.home
        for controller in AppServices.shared.windows.controllers {
            let model = controller.context.model
            for tab in model.state.tabs {
                for pane in tab.panes where gone.contains(where: { $0.contains(pane.path.path) }) {
                    model.navigate(pane.id, to: home, replace: true)
                }
            }
        }
    }

    // MARK: ejecting

    enum EjectOutcome: Sendable {
        case ejected
        /// The system's own words, when it gave any.
        case failed(String?)
    }

    /// Unmount and eject `volume` (`NSWorkspace.unmountAndEjectDevice`). When it fails — a program is using it — a sheet
    /// on `window` says so in plain words.
    func eject(_ volume: VolumeInfo, in window: NSWindow?) {
        guard volume.canEject else { return }
        Task {
            let outcome: EjectOutcome
            if fixtureDirectory != nil {
                recordedEjects.append(volume.path)
                let busy = FileManager.default.fileExists(atPath: URL(fileURLWithPath: volume.path).appendingPathComponent(".busy").path)
                if !busy { ejectedFixtureDrives.insert(volume.url.lastPathComponent) }
                outcome = busy ? .failed(nil) : .ejected
            } else {
                outcome = await Self.unmount(volume.url)
            }
            switch outcome {
            case .ejected:
                await refresh()
            case .failed(let reason):
                let message = EjectFailure.message(volumeName: volume.name, systemDescription: reason)
                PlainAlert.present(on: window, title: message.title, detail: message.detail, buttons: [String(localized: "OK")]) { _ in }
            }
        }
    }

    @concurrent
    private nonisolated static func unmount(_ url: URL) async -> EjectOutcome {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
            return .ejected
        } catch {
            return .failed((error as NSError).localizedFailureReason ?? error.localizedDescription)
        }
    }
}
