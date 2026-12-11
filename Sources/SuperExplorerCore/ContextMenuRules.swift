import Foundation

/// Which lines of Finder's right-click menu a selection gets — pure, so the rules are tested without a window.
public enum ContextMenuRules {
    /// Open With ▸: documents and packages that are documents. Never a folder, an application (it is opened, not "opened with"),
    /// or a link (its original is what would open).
    public static func showsOpenWith(_ selection: [FileEntry]) -> Bool {
        !selection.isEmpty
            && selection.allSatisfy { !$0.isDirectory && !$0.isLink && !Packages.isApplication(name: $0.name, isPackage: $0.isPackage) }
    }

    /// Open in New Tab / Window: every selected item is a real folder.
    public static func showsOpenInNewTab(_ selection: [FileEntry]) -> Bool {
        !selection.isEmpty && selection.allSatisfy { $0.isDirectory && !$0.isLink }
    }

    /// Show Package Contents: exactly one package (a link to one is not — "Show Original" first).
    public static func showsShowPackageContents(_ selection: [FileEntry]) -> Bool {
        selection.count == 1 && selection[0].isPackage && !selection[0].isLink
    }

    /// Show Original: exactly one alias or symbolic link.
    public static func showsShowOriginal(_ selection: [FileEntry]) -> Bool {
        selection.count == 1 && selection[0].isLink
    }
}

/// The wording of the menu lines that name what they act on, the way Finder words them.
public enum ContextMenuTitles {
    public static func compress(_ names: [String]) -> String {
        names.count == 1 ? "Compress “\(names[0])”" : "Compress \(names.count) Items"
    }

    public static func copyAsPathname(_ names: [String]) -> String {
        names.count == 1 ? "Copy “\(names[0])” as Pathname" : "Copy \(names.count) Items as Pathnames"
    }

    public static func openInNewTab(count: Int) -> String { count == 1 ? "Open in New Tab" : "Open in New Tabs" }
    public static func openInNewWindow(count: Int) -> String { count == 1 ? "Open in New Window" : "Open in New Windows" }

    /// What "Copy as Pathname" puts on the pasteboard: the POSIX paths, one per line.
    public static func pathnames(_ urls: [URL]) -> String { urls.map(\.path).joined(separator: "\n") }
}
