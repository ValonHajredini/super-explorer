import Foundation

// NB9 (rule book §16.6): where received files go. The choice is a path and a bookmark in the settings namespace `superdrop-receive`; the app writes it, the login
// helper reads it. Anything wrong with it falls back to Downloads — files are never lost and a transfer never fails for it.

/// The saved choice: nil `path` = Downloads.
public struct SuperDropReceiveChoice: Codable, Equatable, Sendable {
    public var path: String?
    /// A bookmark of the folder (made when it was chosen) finds it again after a rename or a move.
    public var bookmark: Data?
    /// The folder the person was already told was unusable (§16.6: told once). Cleared the moment the folder works again or the person chooses another.
    public var toldAbout: String?

    public init(path: String? = nil, bookmark: Data? = nil, toldAbout: String? = nil) {
        self.path = path
        self.bookmark = bookmark
        self.toldAbout = toldAbout
    }
}

/// Why a chosen folder cannot be used.
public enum SuperDropReceiveProblem: String, Codable, Equatable, Sendable {
    case missing
    case notAFolder
    case notWritable

    /// Plain words, for the line in Settings and on the map; `name` is the folder's name.
    public func sentence(folderName name: String) -> String {
        switch self {
        case .missing: String(localized: "“\(name)” is not there any more, so received files go to Downloads.")
        case .notAFolder: String(localized: "“\(name)” is not a folder, so received files go to Downloads.")
        case .notWritable: String(localized: "“\(name)” can’t be written to, so received files go to Downloads.")
        }
    }
}

/// Where files go right now.
public struct SuperDropReceiveResolution: Equatable, Sendable {
    public var folder: URL
    /// The folder the person chose, when it cannot be used (then `folder` is Downloads).
    public var unusable: (path: String, problem: SuperDropReceiveProblem)?
    /// The person chose a folder of their own and it is the one in use.
    public var isChosen: Bool

    public static func == (a: Self, b: Self) -> Bool {
        a.folder == b.folder && a.isChosen == b.isChosen && a.unusable?.path == b.unusable?.path && a.unusable?.problem == b.unusable?.problem
    }
}

public enum SuperDropReceiveFolder {
    public static let namespace = "superdrop-receive"

    /// What is wrong with `url` as a place to receive files, `nil` when it is fine (an existing folder the user can enter and write in; a link to such a folder is fine).
    public static func problem(with url: URL) -> SuperDropReceiveProblem? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .missing }
        guard isDirectory.boolValue else { return .notAFolder }
        guard access(url.path, W_OK | X_OK) == 0 else { return .notWritable }
        return nil
    }

    /// The folder in use. `downloads` is the fallback (and what no choice means). The bookmark finds a chosen folder that was renamed or moved.
    public static func resolve(_ choice: SuperDropReceiveChoice, downloads: URL) -> SuperDropReceiveResolution {
        guard let path = choice.path, !path.isEmpty else { return SuperDropReceiveResolution(folder: downloads, unusable: nil, isChosen: false) }
        let chosen = URL(fileURLWithPath: path, isDirectory: true)
        let first = problem(with: chosen)
        if first == nil { return SuperDropReceiveResolution(folder: chosen, unusable: nil, isChosen: true) }
        if first == .missing, let data = choice.bookmark {
            var stale = false
            if let found = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
                problem(with: found) == nil
            {
                return SuperDropReceiveResolution(folder: found, unusable: nil, isChosen: true)
            }
        }
        return SuperDropReceiveResolution(folder: downloads, unusable: (path, first ?? .missing), isChosen: false)
    }

    /// A choice for `folder` (made when the person picks it).
    public static func choice(for folder: URL) -> SuperDropReceiveChoice {
        let bookmark = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return SuperDropReceiveChoice(path: folder.path, bookmark: bookmark, toldAbout: nil)
    }

    /// The problem the person must be told about now, or `nil` (nothing is wrong, or they were told already — §16.6).
    public static func notice(for resolution: SuperDropReceiveResolution, choice: SuperDropReceiveChoice) -> (path: String, problem: SuperDropReceiveProblem)? {
        guard let unusable = resolution.unusable, choice.toldAbout != unusable.path else { return nil }
        return unusable
    }

    /// What the choice becomes when it is looked at: told once about an unusable folder, forgotten again when the folder works.
    public static func noting(_ choice: SuperDropReceiveChoice, resolution: SuperDropReceiveResolution) -> SuperDropReceiveChoice {
        var next = choice
        if let unusable = resolution.unusable { next.toldAbout = unusable.path } else { next.toldAbout = nil }
        return next
    }
}

/// The store both the app and the helper read (`readOnly` for the helper).
public struct SuperDropReceiveStore: Sendable {
    private let settings: SettingsStore
    public let readOnly: Bool

    public init(settings: SettingsStore, readOnly: Bool = false) {
        self.settings = settings
        self.readOnly = readOnly
    }

    public func choice() -> SuperDropReceiveChoice { settings.get(SuperDropReceiveFolder.namespace, fallback: SuperDropReceiveChoice()) }

    public func save(_ choice: SuperDropReceiveChoice) {
        guard !readOnly, choice != self.choice() else { return }
        try? settings.set(SuperDropReceiveFolder.namespace, choice)
    }

    /// The folder files go to right now (Downloads when nothing is chosen or the chosen folder cannot be used).
    public func resolve(environment: AppEnvironment) -> SuperDropReceiveResolution {
        SuperDropReceiveFolder.resolve(choice(), downloads: SuperDropReceiving.downloadsFolder(environment: environment))
    }
}
