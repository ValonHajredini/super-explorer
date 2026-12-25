import Foundation

/// One entry of the sidebar's Locations: this Mac's boot volume, or a drive / disk image / network share that is mounted.
public struct VolumeInfo: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        /// The volume macOS runs from (`/`).
        case boot
        /// Another disk inside the Mac.
        case internalDisk
        /// A USB / Thunderbolt drive, a disk image, a card.
        case external
        /// A file server (SMB, NFS, WebDAV…) or a virtual file system.
        case network
    }

    public var id: String { path }
    public var name: String
    /// The mount point, normalised (`/`, `/Volumes/Samsung T7`).
    public var path: String
    /// Other paths that mean the same volume: macOS keeps `/Volumes/Macintosh HD` as a link to `/`.
    public var aliasPaths: [String]
    public var kind: Kind
    /// Total and free space, nil until they have been read.
    public var total: Int64?
    public var available: Int64?
    /// Show an eject button: everything that can be unmounted — not the volume macOS runs from, not a disk inside the Mac.
    public var canEject: Bool

    public init(
        name: String, path: String, aliasPaths: [String] = [], kind: Kind, total: Int64? = nil, available: Int64? = nil,
        canEject: Bool? = nil
    ) {
        self.name = name
        self.path = PathUtil.normalize(path)
        self.aliasPaths = aliasPaths.map(PathUtil.normalize)
        self.kind = kind
        self.total = total
        self.available = available
        self.canEject = canEject ?? (kind == .external || kind == .network)
    }

    public var url: URL { PathUtil.url(path) }
    public var mountPaths: [String] { [path] + aliasPaths }

    /// The SF Symbol Finder's sidebar uses for it.
    public var symbol: String {
        switch kind {
        case .boot, .internalDisk: return "internaldrive"
        case .external: return "externaldrive"
        case .network: return "server.rack"
        }
    }

    /// Is `path` this volume's mount point, or anywhere below it?
    public func contains(_ path: String) -> Bool {
        let p = PathUtil.normalize(path)
        return mountPaths.contains { Self.mount($0, holds: p) }
    }

    static func mount(_ mount: String, holds normalizedPath: String) -> Bool {
        mount == "/" || normalizedPath == mount || normalizedPath.hasPrefix(mount + "/")
    }

    /// Used / total as a fraction for a capacity bar; nil until both numbers are known.
    public var usedFraction: Double? {
        guard let total, let available, total > 0 else { return nil }
        return min(1, max(0, Double(total - available) / Double(total)))
    }
}

/// How full a volume is. A value of its own (X28): which drives there are changes when one is plugged in, how full they are changes whenever
/// any program writes a file — a view that lists the drives must not be redrawn for that.
public struct VolumeSpace: Sendable, Equatable {
    public var total: Int64?
    public var available: Int64?

    public init(total: Int64? = nil, available: Int64? = nil) {
        self.total = total
        self.available = available
    }

    /// Would anybody see a difference? The finest text that shows the free space (a tooltip's "412,34 GB available") moves in steps of
    /// 10 MB; the few kilobytes every program on the Mac writes all the time are no reason to draw anything again.
    public func looksLike(_ other: VolumeSpace) -> Bool {
        guard total == other.total else { return false }
        guard let available, let others = other.available else { return available == other.available }
        return available == others || Formatting.formatSize(available) == Formatting.formatSize(others)
    }
}

extension VolumeInfo {
    public var space: VolumeSpace {
        get { VolumeSpace(total: total, available: available) }
        set { (total, available) = (newValue.total, newValue.available) }
    }

    /// The same volume without how full it is: what a list of the drives is made of.
    public var withoutSpace: VolumeInfo {
        var volume = self
        volume.space = VolumeSpace()
        return volume
    }
}

public enum VolumeList {
    /// The boot volume first, then the disks inside the Mac, the external drives, the network — each by name
    /// (Finder's order, the way `localizedStandardCompare` reads names).
    public static func sorted(_ volumes: [VolumeInfo]) -> [VolumeInfo] {
        func rank(_ kind: VolumeInfo.Kind) -> Int {
            switch kind {
            case .boot: return 0
            case .internalDisk: return 1
            case .external: return 2
            case .network: return 3
            }
        }
        return volumes.sorted { a, b in
            if rank(a.kind) != rank(b.kind) { return rank(a.kind) < rank(b.kind) }
            let order = a.name.localizedStandardCompare(b.name)
            return order != .orderedSame ? order == .orderedAscending : a.path < b.path
        }
    }

    /// The volume a path lives on: the one with the longest matching mount path (`/` matches everything, so the boot
    /// volume is what is left when no other mount fits). Nil when nothing is listed yet.
    public static func volume(for path: String, in volumes: [VolumeInfo]) -> VolumeInfo? {
        var best: (volume: VolumeInfo, length: Int)?
        let p = PathUtil.normalize(path)
        for volume in volumes {
            for mount in volume.mountPaths where VolumeInfo.mount(mount, holds: p) {
                if best == nil || mount.count > best!.length { best = (volume, mount.count) }
            }
        }
        return best?.volume
    }

    /// The volumes in `old` that `new` no longer has (unmounted or ejected).
    public static func removed(from old: [VolumeInfo], to new: [VolumeInfo]) -> [VolumeInfo] {
        let paths = Set(new.map(\.path))
        return old.filter { !paths.contains($0.path) }
    }
}

public enum DiskUsage {
    /// "120 GB available of 494 GB" — the disk card's line. Nil until both numbers are known.
    public static func caption(available: Int64?, total: Int64?) -> String? {
        guard let available, let total, total > 0 else { return nil }
        return String(localized: "\(size(max(0, available))) available of \(size(total))")
    }

    /// A size for a card as narrow as the sidebar: whole gigabytes from 1 GB up ("119 GB", "995 GB", "2 TB"), where the
    /// list's Size column would say "119,23 GB". Units and digits still come from the system's formatter.
    static func size(_ bytes: Int64) -> String {
        let gigabyte: Int64 = 1_000_000_000
        return Formatting.formatSize(bytes >= gigabyte ? (bytes + gigabyte / 2) / gigabyte * gigabyte : bytes)
    }
}

/// What an eject that did not work says, in plain words.
public enum EjectFailure {
    /// `title` names the volume; `detail` is the system's own explanation when it gave a readable one.
    public static func message(volumeName: String, systemDescription: String?) -> (title: String, detail: String) {
        let title = String(localized: "“\(volumeName)” couldn’t be ejected.")
        let fallback = String(localized: "One or more programs may be using it. Quit them, or close their windows on it, and try again.")
        guard let raw = systemDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return (title, fallback) }
        // Cocoa's catch-all ("The operation couldn’t be completed. (NSCocoaErrorDomain error 5.)") says nothing
        let technical = raw.contains("Domain") || raw.contains("error ") || raw.localizedCaseInsensitiveContains("couldn’t be completed")
            || raw.localizedCaseInsensitiveContains("couldn't be completed")
        return (title, technical ? fallback : raw)
    }
}
