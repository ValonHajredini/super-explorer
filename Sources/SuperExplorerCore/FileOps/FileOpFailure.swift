import Foundation

/// What an operation was doing when it failed (the wording of the alert follows it).
public enum FileOpAction: Sendable, Equatable {
    case paste, move, copy, duplicate, rename, trash, create, extract, compress, saveAs
}

/// One item an operation could not handle, and why — in a form that turns into plain words for an alert. Never a raw
/// `NSError` text: "The operation couldn't be completed. (NSCocoaErrorDomain error 513.)" tells a user nothing.
public struct FileOpFailure: Error, Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case folderIntoItself
        case permissionDenied
        case notFound
        case diskFull
        case readOnlyVolume
        case nameTooLong
        case nameTaken
        case inUse
        case notAFolder
        case cannotCopyThisKind
        /// A move across disks copied the item but could not remove the original (the item is now in both places).
        case originalKept(String)
        case changedWhileCopying
        /// Refused on purpose, already in words ("it is the startup disk").
        case refused(String)
        case other(String)
    }

    /// The item that failed.
    public let url: URL
    public let reason: Reason

    public init(url: URL, reason: Reason) {
        self.url = url
        self.reason = reason
    }

    /// Classify an error from `FileManager` / `POSIXError` / `CocoaError` (looking through `NSUnderlyingErrorKey`).
    public init(url: URL, error: Error) {
        if let failure = error as? FileOpFailure {
            self = failure
            return
        }
        self.init(url: url, reason: Reason(error: error))
    }

    public var name: String { url.lastPathComponent }
}

extension FileOpFailure.Reason {
    public init(error: Error) {
        let ns = error as NSError
        if let code = Self.posixCode(of: ns), let known = Self(posix: code) {
            self = known
            return
        }
        if ns.domain == NSCocoaErrorDomain, let known = Self(cocoa: ns.code) {
            self = known
            return
        }
        self = .other(Self.plainText(of: ns))
    }

    init?(posix code: Int32) {
        switch code {
        case EACCES, EPERM: self = .permissionDenied
        case ENOENT: self = .notFound
        case ENOSPC, EDQUOT: self = .diskFull
        case EROFS: self = .readOnlyVolume
        case ENAMETOOLONG: self = .nameTooLong
        case EEXIST, ENOTEMPTY: self = .nameTaken
        case EBUSY, ETXTBSY: self = .inUse
        case ENOTDIR: self = .notAFolder
        default: return nil
        }
    }

    init?(cocoa code: Int) {
        switch code {
        case CocoaError.fileWriteNoPermission.rawValue, CocoaError.fileReadNoPermission.rawValue: self = .permissionDenied
        case CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue: self = .notFound
        case CocoaError.fileWriteOutOfSpace.rawValue: self = .diskFull
        case CocoaError.fileWriteVolumeReadOnly.rawValue: self = .readOnlyVolume
        case CocoaError.fileWriteFileExists.rawValue: self = .nameTaken
        case CocoaError.fileWriteInvalidFileName.rawValue: self = .nameTooLong
        default: return nil
        }
    }

    private static func posixCode(of error: NSError) -> Int32? {
        if error.domain == NSPOSIXErrorDomain { return Int32(error.code) }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { return posixCode(of: underlying) }
        return nil
    }

    /// The system's own sentence, without the "(NSCocoaErrorDomain error N.)" tail.
    private static func plainText(of error: NSError) -> String {
        let text = error.localizedDescription
        return text.isEmpty ? "something went wrong" : text
    }

    /// A sentence that says why, for the second line of an alert.
    public var sentence: String {
        switch self {
        case .folderIntoItself: return "A folder can’t contain itself."
        case .permissionDenied: return "You don’t have permission to do that."
        case .notFound: return "It isn’t there any more."
        case .diskFull: return "There isn’t enough space on the disk."
        case .readOnlyVolume: return "The disk is read-only."
        case .nameTooLong: return "The name is too long."
        case .nameTaken: return "An item with that name already exists."
        case .inUse: return "The item is in use."
        case .notAFolder: return "The destination isn’t a folder."
        case .cannotCopyThisKind: return "This kind of item can’t be copied."
        case .originalKept(let why): return "It was copied, but the original couldn’t be removed (\(why))."
        case .changedWhileCopying: return "It changed while it was being copied, so the original was kept."
        case .refused(let words): return words.prefix(1).uppercased() + words.dropFirst() + "."
        case .other(let text): return text.hasSuffix(".") ? text : text + "."
        }
    }
}

/// The wording of a failure alert: a bold first line and a sentence under it.
public struct FileOpAlertText: Sendable, Equatable {
    public var title: String
    public var detail: String
}

public enum FileOpMessages {
    /// The alert for `failures` (never empty) of an `action`. One item names it; several count them and list the first few.
    public static func alert(for failures: [FileOpFailure], action: FileOpAction) -> FileOpAlertText {
        precondition(!failures.isEmpty, "no failure to describe")
        if failures.count == 1, let only = failures.first {
            if only.reason == .folderIntoItself {
                let verb = action == .move ? "move" : (action == .copy ? "copy" : "paste")
                return FileOpAlertText(
                    title: "You can’t \(verb) “\(only.name)” here because a folder can’t contain itself.", detail: "")
            }
            if case .nameTaken = only.reason, action == .rename {
                return FileOpAlertText(
                    title: "The name “\(only.name)” is already taken.", detail: "Please choose a different name.")
            }
            return FileOpAlertText(title: "“\(only.name)” \(didNot(action)).", detail: only.reason.sentence)
        }
        let title = "\(failures.count) items \(didNot(action))."
        var lines = failures.prefix(3).map { "“\($0.name)”: \($0.reason.sentence)" }
        if failures.count > 3 { lines.append("and \(failures.count - 3) more") }
        return FileOpAlertText(title: title, detail: lines.joined(separator: "\n"))
    }

    /// "couldn’t be copied" and its siblings.
    static func didNot(_ action: FileOpAction) -> String {
        switch action {
        case .paste, .copy: return "couldn’t be copied"
        case .move: return "couldn’t be moved"
        case .duplicate: return "couldn’t be duplicated"
        case .rename: return "couldn’t be renamed"
        case .trash: return "couldn’t be moved to the Trash"
        case .create: return "couldn’t be created"
        case .extract: return "couldn’t be extracted"
        case .compress: return "couldn’t be compressed"
        case .saveAs: return "couldn’t be saved"
        }
    }
}
