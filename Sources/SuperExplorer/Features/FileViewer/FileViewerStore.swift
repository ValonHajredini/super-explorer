import AppKit
import Observation
import SuperExplorerCore

/// Where the "Show in Finder" preference lives (X7). The real one is `NSFileViewer` in the user's global preferences; under e2e the
/// real one is never read or written — a file under `SE_USER_DATA` stands in for it (`e2e-file-viewer.json`, absent = no value).
protocol FileViewerBackend {
    /// What is stored now; `nil` = no value.
    func read() -> String?
    /// Stores `value`; `nil` removes the key.
    func write(_ value: String?)
    /// "system" or "file": which one this is (the test driver).
    var kind: String { get }
}

/// The user's global `NSFileViewer` — what `defaults write -g NSFileViewer -string <id>` sets and `defaults delete -g NSFileViewer` removes.
struct SystemFileViewerBackend: FileViewerBackend {
    var kind: String { "system" }

    func read() -> String? {
        // another process (Terminal, ForkLift) may have changed it: look again before answering
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(
            FileViewerSetting.key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }

    func write(_ value: String?) {
        CFPreferencesSetValue(
            FileViewerSetting.key as CFString, value as CFString?, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}

/// The e2e stand-in: `{"NSFileViewer": "<id>"}` in a file; no file (or no key) = no value. A test seeds and reads it.
struct FileFileViewerBackend: FileViewerBackend {
    let url: URL
    var kind: String { "file" }

    func read() -> String? {
        guard let data = try? Data(contentsOf: url),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return object[FileViewerSetting.key] as? String
    }

    func write(_ value: String?) {
        guard let value else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let data = try? JSONSerialization.data(withJSONObject: [FileViewerSetting.key: value]) { try? data.write(to: url, options: .atomic) }
    }
}

/// The checkbox's model: what the system holds right now, read when the pane appears and when the app comes forward — never kept
/// from an earlier look. Ticking and unticking go through Core's `FileViewerSetting`, which decides what may be written.
@Observable
final class FileViewerStore {
    static let shared = FileViewerStore(
        backend: AppServices.shared.environment.isE2E
            ? FileFileViewerBackend(url: AppServices.shared.environment.userData.appendingPathComponent("e2e-file-viewer.json"))
            : SystemFileViewerBackend(),
        ownID: Bundle.main.bundleIdentifier)

    @ObservationIgnored private let backend: FileViewerBackend
    /// This app's own bundle identifier; `nil` when it runs outside a bundle (a bare `swift run` binary), where the checkbox is off and disabled —
    /// the identifier is never invented, so the Mac's preference can never be pointed at an app that is not this one.
    let ownID: String?
    /// The preference as it was at the last look.
    private(set) var current: String?
    /// How many times the preference was looked at / written (the test driver).
    @ObservationIgnored private(set) var reads = 0
    @ObservationIgnored private(set) var writes = 0

    init(backend: FileViewerBackend, ownID: String?) {
        self.backend = backend
        self.ownID = ownID
        current = backend.read()
    }

    /// Without an identifier of its own the app can neither hold the setting nor be offered it.
    var canSet: Bool { ownID != nil }
    var setting: FileViewerSetting { FileViewerSetting(ownID: ownID ?? "", current: current) }
    var isOn: Bool { canSet && setting.isOn }
    var kind: String { backend.kind }

    /// "ForkLift" for the app that holds it, or its bundle identifier when no app by that identifier is installed.
    var otherName: String? { setting.otherID.map(Self.appName(forBundleID:)) }

    /// Look at the preference again (the pane appeared, the app came forward).
    func refresh() {
        reads += 1
        let now = backend.read()
        if now != current { current = now }
    }

    /// The checkbox was ticked or unticked. The preference is read afresh first, so a change made since the last look decides — an
    /// untick never removes a value that is not ours.
    func set(on: Bool) {
        guard canSet else { return }
        refresh()
        let setting = self.setting
        switch on ? setting.writeOnTick : setting.writeOnUntick {
        case .leave: break
        case .remove:
            backend.write(nil)
            writes += 1
        case .set(let id):
            backend.write(id)
            writes += 1
        }
        refresh()
    }

    /// The name of the app with this bundle identifier, as the Dock shows it; the identifier itself when there is no such app.
    static func appName(forBundleID id: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
        let info = Bundle(url: url)?.infoDictionary
        let name =
            (info?["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info?["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? url.deletingPathExtension().lastPathComponent
        return name
    }
}
