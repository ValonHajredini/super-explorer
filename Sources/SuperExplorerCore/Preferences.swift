import Foundation

/// The user's settings (Settings, ⌘, — K2; Hap's E14.3), stored as settings namespace `preferences`. The rules of what a new window or
/// tab starts with live here. The Drop Stack's sidebar card is not here: View ▸ Hide Drop Stack owns that choice (`dropstack-card`).
public struct AppPreferences: Codable, Equatable, Sendable {
    public static let namespace = "preferences"

    /// Where ⌘N opens (Finder's "New Finder windows show").
    public enum NewWindows: String, Codable, Sendable, CaseIterable {
        /// The folder of the pane you are in — what the app does until the setting is changed.
        case current
        case home
        /// The chosen `folder`.
        case folder
    }

    /// Where ⌘T and the tab strip's "+" open (TB4).
    public enum NewTabs: String, Codable, Sendable, CaseIterable {
        case desktop
        /// The folder of the pane you are in.
        case current
        case home
        /// Whatever `newWindows` says.
        case windows
    }

    public var newWindows: NewWindows = .current
    public var newTabs: NewTabs = .desktop
    /// The folder of `.folder`, an absolute path. Kept while another choice is selected.
    public var folder: String?
    /// The view (a `views` contribution id) new windows and tabs start in; `nil` = the view of the pane they are opened from.
    public var defaultView: String?
    public var showHidden = false
    /// Ids of the sidebar sections that were switched off.
    public var hiddenSections: Set<String> = []
    /// "Open folders from the Desktop and Finder in Super Explorer" (X8): a Finder window that opens on a folder is closed and the
    /// folder opens here. Off until chosen.
    public var takesOverFinderFolders = false
    /// "Open pictures and videos in Super Explorer's viewer" (X17): opening a picture or a video shows it in the viewer window, which
    /// steps through the folder's other pictures and videos. Off: they open in their default app. On until switched off.
    public var opensPicturesInViewer = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case newWindows, newTabs, folder, defaultView, showHidden, hiddenSections, takesOverFinderFolders, opensPicturesInViewer
    }

    /// A file that was edited by hand or comes from another version: every field that cannot be read is its default.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        newWindows = (try? c.decodeIfPresent(NewWindows.self, forKey: .newWindows)) ?? .current
        newTabs = (try? c.decodeIfPresent(NewTabs.self, forKey: .newTabs)) ?? .desktop
        folder = (try? c.decodeIfPresent(String.self, forKey: .folder)).flatMap { $0.hasPrefix("/") ? $0 : nil }
        defaultView = (try? c.decodeIfPresent(String.self, forKey: .defaultView)) ?? nil
        showHidden = (try? c.decodeIfPresent(Bool.self, forKey: .showHidden)) ?? false
        hiddenSections = Set((try? c.decodeIfPresent([String].self, forKey: .hiddenSections)) ?? [])
        takesOverFinderFolders = (try? c.decodeIfPresent(Bool.self, forKey: .takesOverFinderFolders)) ?? false
        opensPicturesInViewer = (try? c.decodeIfPresent(Bool.self, forKey: .opensPicturesInViewer)) ?? true
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(newWindows, forKey: .newWindows)
        try c.encode(newTabs, forKey: .newTabs)
        try c.encodeIfPresent(folder, forKey: .folder)
        try c.encodeIfPresent(defaultView, forKey: .defaultView)
        try c.encode(showHidden, forKey: .showHidden)
        try c.encode(hiddenSections.sorted(), forKey: .hiddenSections)
        try c.encode(takesOverFinderFolders, forKey: .takesOverFinderFolders)
        try c.encode(opensPicturesInViewer, forKey: .opensPicturesInViewer)
    }

    /// The choice in effect: "a folder" without a folder is the current one.
    public var effectiveNewWindows: NewWindows { newWindows == .folder && folder == nil ? .current : newWindows }

    /// The folder new windows open in when that is the choice; `nil` for the other choices.
    public var chosenFolder: URL? { effectiveNewWindows == .folder ? folder.map(PathUtil.url) : nil }

    /// Where a new tab opens; `nil` = where new windows do (`newWindowFolder`).
    public static func newTabFolder(_ choice: NewTabs, current: URL, home: URL) -> URL? {
        switch choice {
        case .desktop: home.appendingPathComponent("Desktop", isDirectory: true).fileNormalized
        case .current: current
        case .home: home
        case .windows: nil
        }
    }

    /// Where a new window opens. `current` is the folder of the pane it is opened from (with no window: the start folder).
    /// A chosen folder that is gone gives way to `current`.
    public func newWindowFolder(current: URL, home: URL, folderMissing: Bool) -> URL {
        switch effectiveNewWindows {
        case .current: current
        case .home: home
        case .folder: folderMissing ? current : chosenFolder ?? current
        }
    }

    /// The view a new window or tab starts in. `inherited` is the view of the pane it is opened from (`nil` = none); `available`
    /// are the views that exist — a stored view that does not is ignored.
    public func viewMode(inheriting inherited: String?, available: [String]) -> String {
        if let defaultView, available.contains(defaultView) { return defaultView }
        return inherited ?? "list"
    }

    public mutating func choose(folder url: URL) {
        folder = url.fileNormalized.path
        newWindows = .folder
    }

    public func showsSection(_ id: String) -> Bool { !hiddenSections.contains(id) }

    public mutating func setSection(_ id: String, shown: Bool) {
        if shown { hiddenSections.remove(id) } else { hiddenSections.insert(id) }
    }

    /// The chosen folder was renamed or moved by the app: the setting follows it.
    public mutating func follow(_ moves: [PathMove]) {
        guard let folder else { return }
        self.folder = PathRebase.rebase(PathUtil.url(folder), moves).path
    }
}
