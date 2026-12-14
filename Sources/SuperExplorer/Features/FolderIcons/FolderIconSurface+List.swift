import AppKit
import SuperExplorerCore

/// The list view's side of X16: its folder rows get Quick Look's icon in place when it arrives (no reload: the selection, a name being
/// edited and the scroll position stay), and its folder is watched for changes inside the child folders it lists.
extension ListViewController: FolderIconSurface {
    var folderIconParents: [URL] { [context.pane.path] }

    var folderIconPoints: CGFloat { Metrics.rowIconSize }

    var shownFolderIcons: [(path: String, image: NSImage?)] { shownIcons() }

    func folderIconsChanged(_ paths: Set<String>) {
        refreshIcons(of: paths)
    }
}
