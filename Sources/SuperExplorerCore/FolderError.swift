import Foundation

/// Plain words for "Super Explorer could not read this folder" (R1; Hap's Q2.4 `folderError`). Pure: the empty state shows what
/// `describeFolderError` returns, the unit tests check it without a window.

/// The System Settings ▸ Privacy & Security pane a folder error can send the user to. The URLs are FIXED here — nothing the
/// user, a file name or a folder path says is ever part of one.
public enum PrivacyPane: String, Sendable, CaseIterable {
    /// Desktop, Documents, Downloads, removable and network volumes: one switch per app.
    case filesAndFolders
    /// Everything else macOS keeps private (`EPERM` outside the folders above): the app needs Full Disk Access.
    case fullDiskAccess

    public var url: URL {
        switch self {
        case .filesAndFolders: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
        case .fullDiskAccess: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        }
    }

    /// The pane's name in System Settings.
    public var settingsName: String {
        switch self {
        case .filesAndFolders: String(localized: "Files & Folders")
        case .fullDiskAccess: String(localized: "Full Disk Access")
        }
    }
}

/// What the empty state of an unreadable folder says.
public struct FolderErrorView: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// `ENOENT`: the folder is not there any more.
        case gone
        /// `EPERM`: macOS (TCC) has not let the app in.
        case protected
        /// `EACCES`: the folder's own permissions say no.
        case denied
        /// `ENOTDIR`: a file took the folder's name.
        case notFolder
        case other
    }

    public var kind: Kind
    /// An SF Symbol name.
    public var symbol: String
    /// A few words: what kind of trouble this is.
    public var title: String
    /// The sentence that names the folder and says what is wrong.
    public var message: String
    /// One more sentence: what to do about it. `nil` = none.
    public var hint: String?
    /// The raw system text, small and muted — only for errors there are no plain words for.
    public var technical: String?
    /// Offer an **Open Privacy Settings** button that opens this pane.
    public var privacy: PrivacyPane?

    public init(
        kind: Kind, symbol: String, title: String, message: String, hint: String? = nil, technical: String? = nil,
        privacy: PrivacyPane? = nil
    ) {
        self.kind = kind
        self.symbol = symbol
        self.title = title
        self.message = message
        self.hint = hint
        self.technical = technical
        self.privacy = privacy
    }
}

public enum FolderErrors {
    /// The `errno` behind a failed listing, whatever Foundation wrapped it in: a Cocoa file error carries it as its underlying POSIX
    /// error (`NSCocoaErrorDomain` 257 → `NSPOSIXErrorDomain` 13), a missing folder as the classic `fnfErr`. `nil` = none we can name.
    public static func posixCode(of error: Error) -> Int32? {
        var current: NSError? = error as NSError
        var depth = 0
        var cocoa: Int32?
        while let e = current, depth < 6 {
            switch e.domain {
            case NSPOSIXErrorDomain:
                return Int32(truncatingIfNeeded: e.code)
            case NSOSStatusErrorDomain:
                // `fnfErr` / `dirNFErr` / `nsvErr`: "not found" in the old File Manager's words
                if [-43, -120, -35].contains(e.code) { return ENOENT }
            case NSCocoaErrorDomain:
                // asked last: a Cocoa code only says what the underlying POSIX error says, less exactly
                if cocoa == nil { cocoa = cocoaMapping(e.code) }
            default:
                break
            }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return cocoa
    }

    private static func cocoaMapping(_ code: Int) -> Int32? {
        switch code {
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError: ENOENT
        // no underlying POSIX error to tell "the folder says no" (EACCES) from "macOS says no" (EPERM): the first is the common one
        case NSFileReadNoPermissionError: EACCES
        default: nil
        }
    }

    /// The folder was there and is not any more (or something that is no folder took its name): the pane should step away.
    public static func isGone(_ posix: Int32?) -> Bool { posix == ENOENT || posix == ENOTDIR }

    /// Folders macOS asks about before an app may read them (Files & Folders): the user's Desktop, Documents and Downloads, and
    /// removable / network volumes. `home` = the user's home folder; `volumes` = where disks are mounted.
    public static func isPrivacyGuarded(_ path: String, home: String, volumes: [String] = ["/Volumes"]) -> Bool {
        let path = PathUtil.normalize(path)
        for volumes in volumes.map(PathUtil.normalize) where path != volumes && path.hasPrefix(volumes + "/") { return true }
        guard !home.isEmpty else { return false }
        let base = PathUtil.normalize(home)
        return ["Desktop", "Documents", "Downloads"].contains { name in
            path == "\(base)/\(name)" || path.hasPrefix("\(base)/\(name)/")
        }
    }

    /// The name a folder goes by in the message.
    public static func name(of path: String) -> String {
        PathUtil.folderTitle(PathUtil.url(path))
    }
}

/// What the empty state says about `path`, which failed to list with `code` (an `errno`: `FolderErrors.posixCode(of:)`).
/// `rawMessage` is the system's own text, kept only for errors there are no plain words for. `home` = the user's home folder.
public func describeFolderError(
    path: String, code: Int32?, rawMessage: String = "", home: String, volumes: [String] = ["/Volumes"]
) -> FolderErrorView {
    let name = FolderErrors.name(of: path)
    switch code {
    case ENOENT:
        return FolderErrorView(
            kind: .gone, symbol: "questionmark.folder", title: String(localized: "Folder Not Found"),
            message: String(localized: "“\(name)” no longer exists."),
            hint: String(localized: "It was moved, renamed or deleted."))
    case ENOTDIR:
        return FolderErrorView(
            kind: .notFolder, symbol: "doc", title: String(localized: "Not a Folder"),
            message: String(localized: "“\(name)” is a file, not a folder."))
    case EPERM:
        // macOS (TCC) said no: the user has not allowed the app in, or declined the question
        let pane: PrivacyPane = FolderErrors.isPrivacyGuarded(path, home: home, volumes: volumes) ? .filesAndFolders : .fullDiskAccess
        return FolderErrorView(
            kind: .protected, symbol: "hand.raised", title: String(localized: "Access Needed"),
            message: String(localized: "Super Explorer can’t open “\(name)” because macOS hasn’t given it access."),
            hint: String(localized: "Turn on Super Explorer under \(pane.settingsName) in Privacy & Security settings."),
            privacy: pane)
    case EACCES:
        return FolderErrorView(
            kind: .denied, symbol: "lock", title: String(localized: "No Permission"),
            message: String(localized: "You don’t have permission to see the contents of “\(name)”."))
    default:
        return FolderErrorView(
            kind: .other, symbol: "exclamationmark.triangle", title: String(localized: "Can’t Open Folder"),
            message: String(localized: "Super Explorer can’t open “\(name)”."), technical: rawMessage.isEmpty ? nil : rawMessage)
    }
}
