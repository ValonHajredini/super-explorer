import AppKit
import SuperExplorerCore

/// Reads the mounted volumes. Pure file system / NSWorkspace work with no state, so it runs off the main thread.
enum VolumeLister {
    private nonisolated static let keys: [URLResourceKey] = [
        .volumeLocalizedNameKey, .volumeNameKey, .volumeIsRootFileSystemKey, .volumeIsInternalKey, .volumeIsLocalKey,
        .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
    ]

    /// The volumes Finder lists: `/` and everything mounted that is not hidden (no Recovery, no installer images, no
    /// `/System/Volumes/*`). `capacity: false` skips the (slower) free-space numbers — the first paint at launch.
    nonisolated static func system(capacity: Bool) -> [VolumeInfo] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [VolumeInfo] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let name = values.volumeLocalizedName ?? values.volumeName ?? url.lastPathComponent
            let isRoot = values.volumeIsRootFileSystem ?? (url.path == "/")
            let kind: VolumeInfo.Kind
            if isRoot {
                kind = .boot
            } else if values.volumeIsLocal == false {
                kind = .network
            } else if values.volumeIsInternal == true, values.volumeIsEjectable != true, values.volumeIsRemovable != true {
                kind = .internalDisk
            } else {
                kind = .external
            }
            out.append(
                VolumeInfo(
                    name: name, path: url.path,
                    // macOS keeps `/Volumes/<boot name>` as a link to `/`
                    aliasPaths: isRoot ? ["/Volumes/\(name)"] : [], kind: kind,
                    total: capacity ? values.volumeTotalCapacity.map(Int64.init) : nil,
                    available: capacity ? values.volumeAvailableCapacityForImportantUsage : nil))
        }
        return VolumeList.sorted(out)
    }

    /// The e2e stand-in (`SE_VOLUMES_DIR`, only under `SE_E2E=1`): a symlink to `/` names the boot volume (else it is
    /// "Macintosh HD"), every other visible folder is a drive. Free space is the real number of the disk the folder is on.
    nonisolated static func fixture(_ directory: URL, capacity: Bool, ejected: Set<String> = []) -> [VolumeInfo] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { !$0.hasPrefix(".") }
        let space = capacity ? Self.space(of: directory) : (nil, nil)
        var bootName = "Macintosh HD"
        var bootAlias: [String] = []
        var drives: [VolumeInfo] = []
        for name in names.sorted() {
            let url = directory.appendingPathComponent(name)
            if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path),
                PathUtil.url(destination).fileNormalized.path == "/" || URL(fileURLWithPath: destination).realPath == "/"
            {
                bootName = name
                bootAlias = [url.path]
                continue
            }
            var isDirectory: ObjCBool = false
            guard !ejected.contains(name), FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue
            else { continue }
            drives.append(VolumeInfo(name: name, path: url.path, kind: .external, total: space.0, available: space.1))
        }
        let boot = VolumeInfo(name: bootName, path: "/", aliasPaths: bootAlias, kind: .boot, total: space.0, available: space.1)
        return VolumeList.sorted([boot] + drives)
    }

    /// Total and available space of the volume mounted at `path` (what the disk card re-reads on navigation and every 30 s).
    nonisolated static func capacity(ofVolumeAt path: String) -> (total: Int64?, available: Int64?) {
        let (total, available) = space(of: URL(fileURLWithPath: path))
        return (total, available)
    }

    private nonisolated static func space(of url: URL) -> (Int64?, Int64?) {
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        return (values?.volumeTotalCapacity.map(Int64.init), values?.volumeAvailableCapacityForImportantUsage)
    }
}
