import Foundation

public enum UndoDirection: Sendable, Equatable {
    case undo, redo
}

/// Why one item of an undo / redo was left alone — in plain words, and whether it can ever work again.
public struct UndoFailure: Error, Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// The item is not where the operation left it (gone, moved on since).
        case notThere(URL)
        /// Something else has that name now: a different file / folder than the one the operation touched.
        case replaced(URL)
        /// What the operation created has been changed since (something added, removed or edited): it is the user's now.
        case changed(URL)
        /// The place the item goes back to is taken. Nothing is ever overwritten.
        case nameTaken(URL)
        /// The folder the item goes back to is gone.
        case folderGone(URL)
        /// The item is not in the Trash any more (or never will be found there).
        case notInTrash(URL)
        /// The change was not recorded completely (an item we cannot identify).
        case notRecorded
        /// macOS keeps the Trash from the app and no way round it worked.
        case trashClosed
        /// …and the user did not let the app ask Finder to do it.
        case finderDenied
        /// A system error, in the system's words.
        case other(URL?, String)
    }

    public var reason: Reason

    public init(_ reason: Reason) { self.reason = reason }

    /// Can this never be undone / redone any more? An entry whose every item fails like this is forgotten instead of blocking the
    /// history; a refusal that may pass (a taken name, a missing folder, a closed Trash) leaves it where it was.
    public var isStale: Bool {
        switch reason {
        case .notThere, .replaced, .changed, .notInTrash, .notRecorded: true
        case .nameTaken, .folderGone, .trashClosed, .finderDenied, .other: false
        }
    }

    public var isTrashClosed: Bool { reason == .trashClosed || reason == .finderDenied }

    private static func quoted(_ url: URL) -> String { "“\(url.lastPathComponent)”" }

    /// One sentence, with a full stop.
    public var sentence: String {
        switch reason {
        case .notThere(let url): String(localized: "\(Self.quoted(url)) is not there any more.")
        case .replaced(let url): String(localized: "\(Self.quoted(url)) was replaced since, so it was left alone.")
        case .changed(let url): String(localized: "\(Self.quoted(url)) has changed since, so it was left alone.")
        case .nameTaken(let url):
            String(localized: "An item named \(Self.quoted(url)) already exists in “\(url.deletingLastPathComponent().lastPathComponent)”.")
        case .folderGone(let url): String(localized: "The folder \(Self.quoted(url)) is not there any more.")
        case .notInTrash(let url): String(localized: "\(Self.quoted(url)) is not in the Trash any more.")
        case .notRecorded: String(localized: "This change was not recorded completely.")
        case .trashClosed:
            String(localized: "macOS keeps the Trash closed to Super Explorer. Open the Trash in Finder to take the item out.")
        case .finderDenied:
            String(
                localized:
                    "Allow Super Explorer to control Finder (System Settings ▸ Privacy & Security ▸ Automation) so it can put items back, or open the Trash in Finder."
            )
        case .other(let url, let message):
            url.map { String(localized: "\(Self.quoted($0)): \(message)") } ?? message
        }
    }

    /// An error thrown by a system call, as a failure of `url`.
    static func system(_ error: any Error, url: URL?) -> UndoFailure {
        if let failure = error as? UndoFailure { return failure }
        let text = FileOpFailure(url: url ?? URL(fileURLWithPath: "/"), error: error).reason.sentence
        return UndoFailure(.other(nil, text))
    }
}
