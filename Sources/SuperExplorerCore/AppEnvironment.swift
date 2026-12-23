import Foundation

/// The environment variables Super Explorer honours (all `SE_*`; documented in CLAUDE.md). Parsed from a plain
/// dictionary so it is unit-testable.
public struct AppEnvironment: Sendable, Equatable {
    public enum Appearance: String, Sendable { case light, dark }

    /// `SE_START_PATH` — the folder the first window opens (default: home).
    public var startPath: URL
    /// `SE_USER_DATA` — settings / session root (default `~/Library/Application Support/Super Explorer`).
    public var userData: URL
    /// `SE_HOME` — the folder Favorites treat as home, so tests never show the developer's real folders.
    public var home: URL
    /// `SE_APPEARANCE` — `light` | `dark` pins the appearance; `nil` follows macOS.
    public var appearance: Appearance?
    /// `SE_E2E=1` — windows show without activating the app, and the test driver starts.
    public var isE2E: Bool
    /// `SE_E2E_SOCKET` — where the test driver listens.
    public var e2eSocketPath: String?
    /// `SE_WATCH_START_DELAY_MS` — **only with `SE_E2E=1`**: the FSEvents stream of a newly watched folder starts this long
    /// late, which makes the "blind until live" gap deterministic for tests (`DirectoryVerify`). 0 otherwise.
    public var watchStartDelayMilliseconds: Int
    /// `SE_TRASH_DIR` — **only with `SE_E2E=1`**: "move to the Trash" moves items into this folder instead of the real Trash, so a
    /// test never touches the developer's. Under e2e without it the folder is `<userData>/Trash`; outside e2e it is `nil` (the real Trash).
    public var trashDirectory: URL?
    /// Where an app opened from a disk image is installed (X15): `/Applications`. `SE_APPLICATIONS_DIR` — **only with `SE_E2E=1`**:
    /// another folder, so a test never installs into the developer's; under e2e without it `<userData>/Applications`.
    public var applicationsDirectory = URL(fileURLWithPath: "/Applications", isDirectory: true)
    /// `SE_PASTEBOARD` — **only with `SE_E2E=1`**: the name of the pasteboard ⌘C / ⌘X / ⌘V use instead of the general one, so a test
    /// never reads or overwrites the developer's clipboard. Under e2e without it a private one named after the socket is used;
    /// outside e2e it is `nil` (the general pasteboard, shared with Finder).
    public var pasteboardName: String?
    /// `SE_COPY_THROTTLE_MS` — **only with `SE_E2E=1`**: every copy pauses this long after each 256 KiB it writes (and never clones), so a
    /// test can watch and cancel a copy of a few megabytes (TR1). 0 otherwise — a real run cannot be slowed by a stray variable.
    public var copyThrottleMilliseconds: Int

    /// `SE_E2E_CONFIRM_QUIT=1` — **only with `SE_E2E=1`**: ⌘Q asks about a busy terminal, as it does for the user (TM2). Without it a
    /// test's own quit is never held back.
    public var confirmsQuit: Bool = true

    /// `SE_VOLUMES_DIR` — **only with `SE_E2E=1`**: the Locations section lists this folder's contents as the mounted volumes
    /// (a symlink to `/` names the boot volume, every other folder is a drive) instead of the real ones, so a test never
    /// shows the developer's drives. nil otherwise.
    public var volumesDir: URL?
    /// `SE_SUGGEST_DELAY_MS` — **only with `SE_E2E=1`**: Go to Folder holds every folder-suggestion answer back this long, the way
    /// a busy machine or a slow disk does, so a test can prove that Enter never takes a late, older answer (Q2.12). 0 otherwise.
    public var suggestDelayMilliseconds: Int

    /// `SE_SPOTLIGHT_ROOT` — **only with `SE_E2E=1`**: "This Mac" searches this folder with the folder walk instead of asking Spotlight
    /// (a test's fixture under `/private/tmp` is not indexed, and the real index would show the developer's files). nil otherwise.
    public var spotlightRoot: URL?

    /// `SE_LAUNCHER_DEFAULTS` — **only with `SE_E2E=1`**: the launcher's default set is these candidate ids
    /// (`LauncherDefaults.candidates`, comma-separated, e.g. `terminal`) instead of every ranked app installed on this Mac, so a
    /// screenshot never shows the developer's own apps. `installed` (or unset) = the real detection. E2EKit sets `terminal`.
    public var launcherDefaultIDs: [String]?

    /// `SE_NEW_TABS` (`desktop`, `current`, `home`, `windows`) — **only with `SE_E2E=1`**: where ⌘T and "+" open, whatever the settings
    /// say (TB4). E2EKit sets `windows`, so a test's new tab stays in its fixture; empty = the settings decide. nil otherwise.
    public var newTabs: AppPreferences.NewTabs?

    /// `SE_SCREENCAPTURE_PATH` — **only with `SE_E2E=1`**: the program the app runs where it would run `/usr/sbin/screencapture` (the driver's
    /// compositor screenshots, the Quick Look panel and menu captures), so a test can stand a helper in that never ends and prove the
    /// app does not wait for it for ever (FLK). nil otherwise — a real run cannot be pointed at another program by a stray variable.
    public var screencaptureExecutable: URL?
    /// `SE_SCREENCAPTURE_TIMEOUT_MS` — **only with `SE_E2E=1`**: how long the app waits for one capture before it ends the helper
    /// (default 15 s, `WindowCapture.defaultTimeoutSeconds`), so a test of that deadline need not wait 15 s. nil otherwise.
    public var screencaptureTimeoutSeconds: TimeInterval?

    /// `SE_UPDATE_FEED` — **only with `SE_E2E=1`**: the address of the release feed the updater asks instead of GitHub's (a test serves one on
    /// this machine, `http://127.0.0.1:<port>/…` is allowed under e2e only). nil otherwise (X19).
    public var updateFeed: URL?
    /// `SE_UPDATE_FIRST_CHECK_MS` / `SE_UPDATE_INTERVAL_MS` — **only with `SE_E2E=1`**: the first automatic update check and the ones after it
    /// come this many ms after the app started / the check before (default 10 s / 6 h). nil otherwise (X19).
    public var updateFirstCheckMilliseconds: Int?
    public var updateIntervalMilliseconds: Int?
    /// `SE_FIRST_RUN=1` — **only with `SE_E2E=1`**: the first-run rule (ON1) applies under e2e too, so Welcome shows for fresh user data. Without
    /// it an e2e run never shows Welcome by itself (every other test starts with fresh user data). False otherwise.
    public var firstRun = false
    /// `SE_SUPERDROP_NETWORK_DIR` — **only with `SE_E2E=1`**: Super Drop announces itself by writing `<folder>/<id>.json` and finds other
    /// computers by watching the folder, instead of Bonjour (so a test never raises the Local Network question). nil otherwise (NB1).
    public var superDropNetworkDir: URL?
    /// `SE_SUPERDROP_HARDWARE_ID` — **only with `SE_E2E=1`**: what Super Drop takes for this machine's hardware ID (the clone rule). nil otherwise (NB1).
    public var superDropHardwareID: String?
    /// `SE_SUPERDROP_NAME` — **only with `SE_E2E=1`**: the computer name Super Drop announces, so two test apps on one Mac tell each other apart. nil otherwise (NB1).
    public var superDropName: String?
    /// `SE_E2E_REAL_BONJOUR=1` — **only with `SE_E2E=1`**: use Bonjour even under e2e (the opt-in test of the real transport). False otherwise (NB1).
    public var superDropRealBonjour = false
    /// `SE_SUPERDROP_ANSWER_TIMEOUT_MS` — **only with `SE_E2E=1`**: how long a question waits for Accept / Decline (default 2 minutes), so a test
    /// can see "No answer" in a second. nil otherwise (NB2).
    public var superDropAnswerTimeoutMilliseconds: Int?
    /// `SE_SUPERDROP_PAIRING_MS` — **only with `SE_E2E=1`**: how long a pairing may take before nothing is trusted (default 2 minutes), so a test sees the timeout (NB7). nil otherwise.
    public var superDropPairingMilliseconds: Int?
    /// `SE_SUPERDROP_CONTACT_LIMIT_MS` — **only with `SE_E2E=1`**: how long a paused transfer waits for the other computer before both say "No contact for 24 hours"
    /// (default 24 hours), so a test sees it in a second (NB6). nil otherwise.
    public var superDropContactLimitMilliseconds: Int?
    /// `SE_SUPERDROP_FREE_BYTES` — **only with `SE_E2E=1`**: what the receiving side takes for the free space of the Downloads folder (a test of
    /// "not enough space"). nil otherwise (NB2).
    public var superDropFreeBytes: Int64?
    /// `SE_SUPERDROP_MAX_FILE_BYTES` — **only with `SE_E2E=1`**: what the receiving side takes for the biggest file its Downloads volume can hold (the real answer is
    /// the volume's own, `volumeMaximumFileSizeKey`), so a test sees "can't store files over 4 GB" without a FAT disk (NB5).
    public var superDropMaxFileBytes: Int64?
    /// `SE_SUPERDROP_LINES` — **only with `SE_E2E=1`**: the most lines this computer uses for one transfer, 1…4; `1` makes it a computer from before NB8 (it says no `lines` in its hello). nil = the default of 4 (NB8).
    public var superDropLines: Int?
    /// `SE_SUPERDROP_ROADS` — **only with `SE_E2E=1`**: the roads this computer declares in the shared folder (`cable`, `wifi`, `other`, comma-separated), each a listener of its own (NB8).
    public var superDropRoads: [SuperDropRoadKind] = []
    /// `SE_SUPERDROP_ROAD_THROTTLE_MS` — **only with `SE_E2E=1`**: a pause in ms after every piece a line sends, by the kind of road it runs on (`wifi=40,cable=2`) (NB8).
    public var superDropRoadThrottle: [SuperDropRoadKind: Int] = [:]
    /// `SE_SUPERDROP_RECEIVER_RULES` (`windows` or `mac`) — **only with `SE_E2E=1`**: the system whose name rules the receiving side applies (NB5). A Mac that applies
    /// `windows` writes the names the Windows app must write, so the whole path of a changed name is tested without a Windows computer.
    public var superDropReceiverRules: SuperDropSystem?
    /// `SE_SUPERDROP_HOSTILE_SENDER=1` — **only with `SE_E2E=1`**: this app offers every item with what a sender that means harm would put on the wire: a quarantine mark of its
    /// own, a setuid / setgid / sticky mode with group write, a `com.apple.macl` (NB5b). The receiving side must apply none of it.
    public var superDropHostileSender: Bool = false
    /// `SE_SUPERDROP_NOTIFICATIONS=allowed|denied|notDetermined` — **only with `SE_E2E=1`**: what the stand-in for the system's notifications says about
    /// this app's permission (default `allowed`). Under e2e nothing is ever posted to the real Notification Center and the real permission is never asked
    /// for. nil outside e2e (NB3).
    public var superDropNotifications: SuperDropNotificationAuthorization?
    /// NB9 (e2e only): the name of the network this app believes it is on (`SE_SUPERDROP_NETWORK_ID`; `none` = one that cannot be fingerprinted).
    public var superDropNetworkID: String?
    /// NB13 (e2e only): the shared folder that stands in for the Bluetooth air; `…_AT` is this app's place in the room ("x,y" metres); `…_STATE` what the stand-in radio says (ready, off, unauthorized, unsupported).
    public var superDropBluetoothDir: URL?
    /// NB14 (§21.9): e2e only — the folder that stands in for the Wi-Fi of the room (the networks, their passwords and the Super Drop network folder each one is).
    public var superDropWifiDir: URL?
    /// NB14 (e2e only): `SE_SUPERDROP_SHARE_HANDSHAKE_MS` — how long a Wi-Fi share channel may take to finish its handshake before it is cut off (default 10 s).
    public var superDropShareHandshakeMilliseconds: Int?
    /// NB15 (e2e only): `SE_SUPERDROP_BT_DUTY_MS` — the login helper's Bluetooth burst and period as "burst:period" in milliseconds (`SuperDropBackgroundWatch.DutyCycle(seam:)`); nil = the real 2 s in 30 s.
    public var superDropBluetoothDuty: String?
    /// NB15 (e2e only): `SE_SUPERDROP_DISCOVERY_DELAY_MS` — the app holds back the answers of its OWN discovery this long after start, so a test sees what the helper's cache alone draws.
    public var superDropDiscoveryDelayMilliseconds: Int?
    public var superDropBluetoothAt: [Double]?
    /// NB16 (e2e only): `SE_SUPERDROP_BLUETOOTH_RANGE` — metres within which two stand-in radios hear each other and can open a link (`SuperDropStandInAir`); nil = everybody hears everybody.
    public var superDropBluetoothRange: Double?
    /// NB16 (e2e only): `SE_SUPERDROP_PASSON_ADDRESSES` — what a passed-on question carries as the sender's addresses: `none` (no address: only a computer already on the receiver's map can be reached) or
    /// `loopback` (127.0.0.1, the address a test app can really be reached at); nil = this Mac's real LAN addresses.
    public var superDropPassOnAddresses: String?
    public var superDropBluetoothState: String?
    /// NB12 (e2e only): `SE_SUPERDROP_PROTOCOLS` — the protocol versions this app says it speaks (`2`, `1,2`), so a test makes a computer that is too new or too old. nil = the real list.
    public var superDropProtocols: [Int]?
    /// NB12 (e2e only): `SE_SUPERDROP_APP_VERSION` — the app version this app announces (`av`), instead of the bundle's.
    public var superDropAppVersion: String?
    /// NB12 (e2e only): `SE_SUPERDROP_DEFAULT_PORT` — the port the directory transport tries first (the real one always tries 45871).
    public var superDropDefaultPort: Int?

    public init(
        startPath: URL, userData: URL, home: URL, appearance: Appearance? = nil, isE2E: Bool = false,
        e2eSocketPath: String? = nil, watchStartDelayMilliseconds: Int = 0,
        trashDirectory: URL? = nil, pasteboardName: String? = nil, volumesDir: URL? = nil, suggestDelayMilliseconds: Int = 0,
        spotlightRoot: URL? = nil, copyThrottleMilliseconds: Int = 0, screencaptureExecutable: URL? = nil,
        screencaptureTimeoutSeconds: TimeInterval? = nil, updateFeed: URL? = nil, updateFirstCheckMilliseconds: Int? = nil,
        updateIntervalMilliseconds: Int? = nil, firstRun: Bool = false
    ) {
        self.firstRun = isE2E && firstRun
        self.updateFeed = isE2E ? updateFeed : nil
        self.updateFirstCheckMilliseconds = isE2E ? updateFirstCheckMilliseconds : nil
        self.updateIntervalMilliseconds = isE2E ? updateIntervalMilliseconds : nil
        self.startPath = startPath
        self.userData = userData
        self.home = home
        self.appearance = appearance
        self.isE2E = isE2E
        self.e2eSocketPath = e2eSocketPath
        self.watchStartDelayMilliseconds = watchStartDelayMilliseconds
        self.trashDirectory = trashDirectory
        self.pasteboardName = pasteboardName
        self.volumesDir = volumesDir
        self.spotlightRoot = spotlightRoot
        self.suggestDelayMilliseconds = suggestDelayMilliseconds
        self.copyThrottleMilliseconds = isE2E ? max(0, copyThrottleMilliseconds) : 0
        self.screencaptureExecutable = isE2E ? screencaptureExecutable : nil
        self.screencaptureTimeoutSeconds = isE2E ? screencaptureTimeoutSeconds : nil
    }

    public init(env: [String: String], realHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        func nonEmpty(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        let home = nonEmpty("SE_HOME").map(PathUtil.url) ?? realHome.fileNormalized
        self.home = home
        self.startPath = nonEmpty("SE_START_PATH").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } ?? home
        self.userData =
            nonEmpty("SE_USER_DATA").map { PathUtil.url(($0 as NSString).expandingTildeInPath) }
            ?? realHome.appendingPathComponent("Library/Application Support/Super Explorer", isDirectory: true).fileNormalized
        self.appearance = nonEmpty("SE_APPEARANCE").flatMap { Appearance(rawValue: $0.lowercased()) }
        self.confirmsQuit = env["SE_E2E"] != "1" || env["SE_E2E_CONFIRM_QUIT"] == "1"
        self.isE2E = env["SE_E2E"] == "1"
        self.e2eSocketPath = nonEmpty("SE_E2E_SOCKET")
        self.copyThrottleMilliseconds = (env["SE_E2E"] == "1" ? nonEmpty("SE_COPY_THROTTLE_MS").flatMap { Int($0) } : nil).map { max(0, $0) } ?? 0
        self.watchStartDelayMilliseconds = (env["SE_E2E"] == "1" ? nonEmpty("SE_WATCH_START_DELAY_MS").flatMap { Int($0) } : nil).map { max(0, $0) } ?? 0
        if env["SE_E2E"] == "1" {
            self.trashDirectory =
                nonEmpty("SE_TRASH_DIR").map { PathUtil.url(($0 as NSString).expandingTildeInPath) }
                ?? self.userData.appendingPathComponent("Trash", isDirectory: true).fileNormalized
            // the socket is `<run folder>/driver.sock`: the run folder's name is what tells two test apps apart
            let run = nonEmpty("SE_E2E_SOCKET").map { (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent }
            self.pasteboardName = nonEmpty("SE_PASTEBOARD") ?? "se.e2e.\(run ?? "pid-\(ProcessInfo.processInfo.processIdentifier)")"
            self.applicationsDirectory =
                nonEmpty("SE_APPLICATIONS_DIR").map { PathUtil.url(($0 as NSString).expandingTildeInPath) }
                ?? self.userData.appendingPathComponent("Applications", isDirectory: true).fileNormalized
        } else {
            self.trashDirectory = nil
            self.pasteboardName = nil
        }
        self.superDropNetworkDir = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_NETWORK_DIR").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } : nil
        self.superDropHardwareID = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_HARDWARE_ID") : nil
        self.superDropName = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_NAME") : nil
        self.superDropRealBonjour = env["SE_E2E"] == "1" && env["SE_E2E_REAL_BONJOUR"] == "1"
        self.superDropAnswerTimeoutMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_ANSWER_TIMEOUT_MS").flatMap { Int($0) }.map { max(1, $0) } : nil
        self.superDropPairingMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_PAIRING_MS").flatMap { Int($0) }.map { max(1, $0) } : nil
        self.superDropContactLimitMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_CONTACT_LIMIT_MS").flatMap { Int($0) }.map { max(1, $0) } : nil
        self.superDropFreeBytes = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_FREE_BYTES").flatMap { Int64($0) }.map { max(0, $0) } : nil
        if env["SE_E2E"] == "1" {
            self.superDropLines = nonEmpty("SE_SUPERDROP_LINES").flatMap { Int($0) }.map { min(4, max(1, $0)) }
            self.superDropRoads = (nonEmpty("SE_SUPERDROP_ROADS") ?? "").split(separator: ",").compactMap { SuperDropRoadKind(token: String($0).trimmingCharacters(in: .whitespaces)) }
            var throttle: [SuperDropRoadKind: Int] = [:]
            for part in (nonEmpty("SE_SUPERDROP_ROAD_THROTTLE_MS") ?? "").split(separator: ",") {
                let pair = part.split(separator: "=")
                if pair.count == 2, let kind = SuperDropRoadKind(token: String(pair[0])), let ms = Int(pair[1]) { throttle[kind] = max(0, ms) }
            }
            self.superDropRoadThrottle = throttle
        }
        self.superDropMaxFileBytes = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_MAX_FILE_BYTES").flatMap { Int64($0) }.map { max(0, $0) } : nil
        self.superDropReceiverRules = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_RECEIVER_RULES").flatMap { SuperDropSystem(rawValue: $0.lowercased()) } : nil
        self.superDropHostileSender = env["SE_E2E"] == "1" && env["SE_SUPERDROP_HOSTILE_SENDER"] == "1"
        self.superDropNetworkID = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_NETWORK_ID") : nil
        self.superDropBluetoothDir = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_BLUETOOTH_DIR").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } : nil
        self.superDropWifiDir = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_WIFI_DIR").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } : nil
        self.superDropShareHandshakeMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_SHARE_HANDSHAKE_MS").flatMap { Int($0) }.map { max(1, $0) } : nil
        self.superDropBluetoothAt = env["SE_E2E"] == "1"
            ? nonEmpty("SE_SUPERDROP_BLUETOOTH_AT").flatMap { text -> [Double]? in
                let parts = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                return parts.count == 2 && parts.allSatisfy(\.isFinite) ? parts : nil
            } : nil
        self.superDropPassOnAddresses = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_PASSON_ADDRESSES").flatMap { ["none", "loopback"].contains($0) ? $0 : nil } : nil
        self.superDropBluetoothRange = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_BLUETOOTH_RANGE").flatMap { Double($0) }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } : nil
        self.superDropBluetoothState = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_BLUETOOTH_STATE") : nil
        self.superDropBluetoothDuty = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_BT_DUTY_MS") : nil
        self.superDropDiscoveryDelayMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_DISCOVERY_DELAY_MS").flatMap { Int($0) }.map { min(max(0, $0), 600_000) } : nil
        self.superDropProtocols = env["SE_E2E"] == "1"
            ? nonEmpty("SE_SUPERDROP_PROTOCOLS").map { $0.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 > 0 } }.flatMap { $0.isEmpty ? nil : $0 } : nil
        self.superDropAppVersion = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_APP_VERSION").flatMap { SuperDropAppVersion.valid($0) } : nil
        self.superDropDefaultPort = env["SE_E2E"] == "1" ? nonEmpty("SE_SUPERDROP_DEFAULT_PORT").flatMap { Int($0) }.flatMap { (1...65535).contains($0) ? $0 : nil } : nil
        self.superDropNotifications = env["SE_E2E"] == "1" ? (nonEmpty("SE_SUPERDROP_NOTIFICATIONS").flatMap { SuperDropNotificationAuthorization(rawValue: $0) } ?? .allowed) : nil
        self.volumesDir = env["SE_E2E"] == "1" ? nonEmpty("SE_VOLUMES_DIR").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } : nil
        self.spotlightRoot = env["SE_E2E"] == "1" ? nonEmpty("SE_SPOTLIGHT_ROOT").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } : nil
        if env["SE_E2E"] == "1", let raw = nonEmpty("SE_LAUNCHER_DEFAULTS"), raw != "installed" {
            self.launcherDefaultIDs = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } else {
            self.launcherDefaultIDs = nil
        }
        self.newTabs = env["SE_E2E"] == "1" ? nonEmpty("SE_NEW_TABS").flatMap { AppPreferences.NewTabs(rawValue: $0) } : nil
        self.suggestDelayMilliseconds = (env["SE_E2E"] == "1" ? nonEmpty("SE_SUGGEST_DELAY_MS").flatMap { Int($0) } : nil).map { max(0, $0) } ?? 0
        self.screencaptureExecutable =
            env["SE_E2E"] == "1" ? nonEmpty("SE_SCREENCAPTURE_PATH").map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } : nil
        self.screencaptureTimeoutSeconds =
            env["SE_E2E"] == "1" ? nonEmpty("SE_SCREENCAPTURE_TIMEOUT_MS").flatMap { Double($0) }.map { max(0.05, $0 / 1000) } : nil
        self.updateFeed = env["SE_E2E"] == "1" ? nonEmpty("SE_UPDATE_FEED").flatMap { URL(string: $0) } : nil
        self.updateFirstCheckMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_UPDATE_FIRST_CHECK_MS").flatMap { Int($0) }.map { max(0, $0) } : nil
        self.updateIntervalMilliseconds = env["SE_E2E"] == "1" ? nonEmpty("SE_UPDATE_INTERVAL_MS").flatMap { Int($0) }.map { max(50, $0) } : nil
        self.firstRun = env["SE_E2E"] == "1" && env["SE_FIRST_RUN"] == "1"
    }
}
