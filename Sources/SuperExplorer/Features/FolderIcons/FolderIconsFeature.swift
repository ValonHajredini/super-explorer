import AppKit
import SuperExplorerCore

/// Folders look like Finder's (X16): the paper sheet in a folder that holds something, and a colour of their own. The icon is Quick Look's
/// (`FolderIcons`); the colour is the folder's colour tag (`FolderColor`, `FolderColorMenu`). See CLAUDE.md ▸ Folder icons and colours.
final class FolderIconsFeature: Feature {
    override class func register(in app: AppRegistry) {
        // a folder whose tags changed (by us, Finder or a terminal) is drawn again — the colour is the colour tag
        NotificationCenter.default.addObserver(forName: TagStore.didChange, object: nil, queue: .main) { note in
            let paths = note.userInfo?["paths"] as? Set<String> ?? []
            MainActor.assumeIsolated { FolderIcons.shared.tagsChanged(paths: paths) }
        }
        _ = FolderIconSurfaces.shared

        FolderColorMenu.register(in: app)

        app.testState.add(TestStateContribution(id: "folderIcons") { FolderIconsTestState.snapshot() })
    }
}
