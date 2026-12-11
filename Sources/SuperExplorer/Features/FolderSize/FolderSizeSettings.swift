import Foundation
import Observation

/// View ▸ Show Folder Sizes (⌥⌘S): whether the list's Size column is filled for folders. Off by default — like Finder's "Calculate all
/// sizes", measuring every folder of a list is a disk walk each. One choice for the whole app, remembered in settings namespace
/// `folder-size` (`{showInList}`). The folder sizes the status bar, the disk card and the preview show do not depend on it.
@Observable
final class FolderSizeSettings {
    static let shared = FolderSizeSettings()
    static let namespace = "folder-size"

    private struct Stored: Codable { var showInList: Bool }

    /// The list's Size column shows the size of folders (and packages).
    private(set) var showInList: Bool

    private init() {
        showInList = AppServices.shared.settings.get(Self.namespace, fallback: Stored(showInList: false)).showInList
    }

    func setShowInList(_ on: Bool) {
        guard on != showInList else { return }
        showInList = on
        try? AppServices.shared.settings.set(Self.namespace, Stored(showInList: on))
    }
}
