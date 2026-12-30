import Foundation

/// One entry of the Favorites in Finder's sidebar: the name Finder shows and the folder it stands for.
public struct FinderFavorite: Codable, Sendable, Equatable {
    public var name: String
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// The rules of "Import Favorites from Finder" (FI1): what is offered, what starts ticked, and when the app asks by itself.
public enum FinderFavorites {
    /// The name of iCloud Drive's folder on disk: nothing anybody should read in a sidebar.
    static let cloudDriveFolder = "com~apple~CloudDocs"

    /// What the import offers: the folders of Finder's list that are not in the sidebar yet, in Finder's order, each once.
    /// Recents, AirDrop and saved searches are no folders and an app is a file; what is in the Trash is gone. Whether a path is a folder on
    /// disk was asked by whoever read the list (off the main thread).
    public static func offer(_ found: [FinderFavorite], pinned: PinnedFolders) -> [PinnedFolder] {
        let usable = found.filter { item in
            item.path.hasPrefix("/") && !PinnedFolders.isInTrash(item.path) && !isFindersOwn(item.path)
                && !Packages.isPackageName((item.path as NSString).lastPathComponent)
        }
        let fresh = pinned.unpinned(usable.map(\.path))
        return fresh.map { path in
            let isCloudDrive = (path as NSString).lastPathComponent == cloudDriveFolder
            return PinnedFolder(path: PathUtil.normalize(path), label: isCloudDrive ? usable.first { $0.path == path }?.name : nil)
        }
    }

    /// Finder keeps Recents and its other built-in searches as items inside its own bundle.
    static func isFindersOwn(_ path: String) -> Bool {
        path.hasPrefix("/System/Library/CoreServices/") || ["cannedSearch", "savedSearch"].contains((path as NSString).pathExtension)
    }

    /// Everything starts ticked but the folders Super Explorer's own list begins with: one of those is only offered because the user took it
    /// out of the sidebar.
    public static func startsTicked(_ folder: PinnedFolder, home: URL) -> Bool { !PinnedFolders.defaults(home: home).contains(folder.path) }
}

/// What the app remembers about the question (settings namespace `finder-import`). A record of any kind means it is never asked again by itself;
/// File ▸ Import Favorites from Finder… asks at any time.
public struct FinderImportRecord: Codable, Equatable, Sendable {
    public static let namespace = "finder-import"

    public enum Answer: String, Codable, Sendable {
        /// The dialog is, or was, on screen and nothing was answered (a quit or a crash meanwhile).
        case shown
        case imported
        case declined
        /// Everything in Finder's list was in the sidebar already: there was nothing to ask.
        case nothingNew = "nothing-new"
    }

    public var answer: Answer

    public init(answer: Answer) { self.answer = answer }

    /// An answer this version does not know is still an answer.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        answer = (try? c.decodeIfPresent(Answer.self, forKey: .answer)) ?? .shown
    }
}

/// What the app does by itself about the import at launch.
public enum FinderImportDecision: Equatable, Sendable {
    /// Not yet: Finder's list is still being read, the windows are not there, or Welcome is (it comes first).
    case wait
    case ask
    /// Nothing to offer: remember that, so a later change in Finder does not raise a question out of nowhere.
    case recordNothingNew
    /// Asked before, or Finder's list could not be read (the next launch tries again).
    case nothing

    /// - Parameters:
    ///   - offered: how many folders there are to offer; `nil` = Finder's list could not be read.
    public static func decide(
        record: FinderImportRecord?, isRead: Bool, offered: Int?, windowsAreUp: Bool, welcomeComesFirst: Bool
    ) -> FinderImportDecision {
        guard record == nil else { return .nothing }
        guard isRead else { return .wait }
        guard let offered else { return .nothing }
        guard offered > 0 else { return .recordNothingNew }
        return windowsAreUp && !welcomeComesFirst ? .ask : .wait
    }
}
