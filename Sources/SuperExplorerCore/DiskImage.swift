import DiskArbitration
import Foundation

/// **Opening a disk image installs the app in it (X15).** What is decided here, without a window: whether a file is a disk image,
/// whether it may be opened quietly (never one with a licence to agree to, never an encrypted one), attaching and detaching it
/// (`hdiutil`, by the owner's deadline), what its contents call for, and whether a folder is on an installer disk.
public enum DiskImage {
    public static func isDiskImage(_ url: URL) -> Bool { url.pathExtension.lowercased() == "dmg" }

    /// What the top level of the attached image calls for.
    public enum Plan: Equatable, Sendable {
        /// Exactly one app: copy it to Applications.
        case install(app: URL)
        /// No app and exactly one installer package: hand the package to the system's Installer.
        case runInstaller(package: URL)
        /// Anything else: show what is in it, as before.
        case browse
    }

    public static func plan(roots: [URL]) -> Plan {
        var apps: [URL] = [], packages: [URL] = []
        for root in roots {
            for url in visibleItems(root) {
                switch url.pathExtension.lowercased() {
                case "app" where isRealFolder(url): apps.append(url)
                case "pkg", "mpkg": packages.append(url)
                default: break
                }
            }
        }
        if apps.count == 1 { return .install(app: apps[0]) }
        if apps.isEmpty, packages.count == 1 { return .runInstaller(package: packages[0]) }
        return .browse
    }

    /// Is `path` on an attached disk image that holds an app or an installer at its top? Finder draws such a disk's own installer
    /// window (the arrow to Applications), so the takeover leaves it alone.
    public static func isInstallerDisk(_ path: String, volumes: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true)) -> Bool {
        let base = volumes.path.hasSuffix("/") ? volumes.path : volumes.path + "/"
        guard path.hasPrefix(base), let name = path.dropFirst(base.count).split(separator: "/").first else { return false }
        let root = volumes.appendingPathComponent(String(name), isDirectory: true)
        guard isOnDiskImage(root) else { return false }
        return visibleItems(root).contains { ["app", "pkg", "mpkg"].contains($0.pathExtension.lowercased()) }
    }

    /// Disk Arbitration calls the "device" of an attached image a virtual interface (no Apple event, no helper: it answers at once).
    static func isOnDiskImage(_ volume: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
            let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume as CFURL),
            let description = DADiskCopyDescription(disk) as? [String: Any]
        else { return false }
        return description[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Virtual Interface"
    }

    // MARK: hdiutil

    private static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")

    /// May this image be attached without asking anything? `false` for an encrypted image, one with a licence agreement (the user
    /// has to read and accept that — never the app) and anything `hdiutil` cannot describe.
    public static func canAttachQuietly(_ image: URL) -> Bool {
        let outcome = BoundedProcess.run(
            executable: hdiutil, arguments: ["imageinfo", "-plist", "-stdinpass", image.path], timeout: 60, captureOutput: true)
        guard outcome.succeeded, let info = plist(outcome.output),
            let properties = info["Properties"] as? [String: Any]
        else { return false }
        return properties["Software License Agreement"] as? Bool != true && properties["Encrypted"] as? Bool != true
    }

    /// Attach read-only and out of sight (no Finder window, nothing in the sidebar) under `directory`. Answers where its volumes
    /// are — for an image that was already attached, where they were; empty when it could not be attached.
    public static func attach(_ image: URL, under directory: URL) -> [URL] {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let outcome = BoundedProcess.run(
            executable: hdiutil,
            arguments: [
                "attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-stdinpass", "-plist", "-mountrandom", directory.path,
            ],
            timeout: 180, captureOutput: true)
        guard outcome.succeeded, let info = plist(outcome.output), let entities = info["system-entities"] as? [[String: Any]]
        else { return [] }
        let volumes = entities.compactMap { $0["mount-point"] as? String }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // attached but nothing mounted: let go of the device, or it stays attached with nobody knowing
        if volumes.isEmpty, let device = entities.compactMap({ $0["dev-entry"] as? String }).min(by: { $0.count < $1.count }) {
            eject(device)
        }
        return volumes
    }

    public static func detach(_ volumes: [URL]) {
        for volume in volumes where FileManager.default.fileExists(atPath: volume.path) { eject(volume.path) }
    }

    /// A volume just mounted is often busy for a moment (Spotlight reads it): ask again, and at the last by force — the image is
    /// attached read-only, so nothing can be lost.
    private static func eject(_ target: String) {
        for attempt in 1...4 {
            let arguments = ["detach", target, "-quiet"] + (attempt == 4 ? ["-force"] : [])
            if BoundedProcess.run(executable: hdiutil, arguments: arguments, timeout: 60).succeeded { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    // MARK: quarantine

    private static let quarantine = "com.apple.quarantine"

    /// An app taken out of a downloaded image must stay "downloaded", so macOS still checks it the first time it is opened. The
    /// copy normally carries the mark itself; where it does not, it gets the image's.
    public static func keepQuarantine(from image: URL, on app: URL) {
        let size = getxattr(image.path, quarantine, nil, 0, 0, 0)
        guard size > 0, getxattr(app.path, quarantine, nil, 0, 0, XATTR_NOFOLLOW) < 0 else { return }
        var value = [UInt8](repeating: 0, count: size)
        let read = getxattr(image.path, quarantine, &value, size, 0, 0)
        guard read > 0 else { return }
        _ = value.withUnsafeBytes { setxattr(app.path, quarantine, $0.baseAddress, read, 0, XATTR_NOFOLLOW) }
    }

    // MARK: helpers

    private static func visibleItems(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
    }

    private static func isRealFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    private static func plist(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
