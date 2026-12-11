import Foundation

/// One entry of the sidebar's Favorites list.
public struct FavoriteSpec: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let url: URL

    public init(id: String, title: String, url: URL) {
        self.id = id
        self.title = title
        self.url = url
    }

    /// Home, Desktop, Documents, Downloads, Applications — the default Favorites, Home first. `home` is the folder
    /// Favorites treat as home (`SE_HOME` in tests); Applications is the system one.
    public static func defaults(home: URL, applications: URL = URL(fileURLWithPath: "/Applications", isDirectory: false)) -> [FavoriteSpec] {
        let h = home.fileNormalized
        return [
            FavoriteSpec(id: "home", title: h.lastPathComponent, url: h),
            FavoriteSpec(id: "desktop", title: String(localized: "Desktop"), url: h.appendingPathComponent("Desktop", isDirectory: false)),
            FavoriteSpec(id: "documents", title: String(localized: "Documents"), url: h.appendingPathComponent("Documents", isDirectory: false)),
            FavoriteSpec(id: "downloads", title: String(localized: "Downloads"), url: h.appendingPathComponent("Downloads", isDirectory: false)),
            FavoriteSpec(id: "applications", title: String(localized: "Applications"), url: applications.fileNormalized),
        ]
    }
}
