import Foundation

/// Who the Mac's "Show in Finder" belongs to (X7). The system keeps the answer in one global preference, `NSFileViewer`: the
/// bundle identifier of the app that comes forward when another app says "Show in Finder" / "Reveal in Finder"
/// (`NSWorkspace.activateFileViewerSelecting(_:)`, `selectFile(_:inFileViewerRootedAtPath:)`). No value (or Finder's own
/// identifier) = Finder. ForkLift and Path Finder use the same key.
///
/// Everything here is pure: the settings checkbox only asks "what do I show, and what do I write?". Reading and writing the real
/// preference is the app's (`Features/FileViewer`), and under e2e it never touches the real one.
public struct FileViewerSetting: Equatable, Sendable {
    /// The preference's key in the global domain.
    public static let key = "NSFileViewer"
    /// Finder's bundle identifier: the value that means "Finder" when somebody spelt it out.
    public static let finderID = "com.apple.finder"

    /// Who holds the setting.
    public enum Owner: Equatable, Sendable {
        /// Nobody set it (or it says Finder): the system's own Finder.
        case finder
        /// Super Explorer.
        case us
        /// Another app, by bundle identifier (ForkLift, Path Finder…).
        case other(String)
    }

    /// What to do with the preference.
    public enum Write: Equatable, Sendable {
        /// Leave it alone.
        case leave
        /// Remove the key: Finder again.
        case remove
        /// Set it to this bundle identifier.
        case set(String)
    }

    /// Our own bundle identifier (`Bundle.main.bundleIdentifier`; never typed by hand).
    public var ownID: String
    /// What the preference holds now; `nil` = no key.
    public var current: String?

    public init(ownID: String, current: String?) {
        self.ownID = ownID
        self.current = current
    }

    /// An identifier as written in a preference: no stray spaces; empty = none. Bundle identifiers are case-insensitive to the system.
    static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    public var owner: Owner {
        guard let value = Self.clean(current) else { return .finder }
        if Self.same(value, ownID) { return .us }
        if Self.same(value, Self.finderID) { return .finder }
        return .other(value)
    }

    /// The checkbox: on only while Super Explorer itself holds the setting.
    public var isOn: Bool { owner == .us }

    /// The identifier of the app that holds it, when it is neither Finder nor us (the "Now: ForkLift" line).
    public var otherID: String? {
        if case .other(let id) = owner { return id }
        return nil
    }

    /// Ticking the checkbox: Super Explorer takes it, whoever had it.
    public var writeOnTick: Write { isOn ? .leave : .set(ownID) }

    /// Unticking: the key goes away — **only while it still names Super Explorer**. Another app's value (ForkLift took it after the box
    /// was last drawn) is never removed or overwritten, and nothing is written when there is no key.
    public var writeOnUntick: Write { isOn ? .remove : .leave }

    /// The value the preference holds after `write`.
    public func value(after write: Write) -> String? {
        switch write {
        case .leave: return current
        case .remove: return nil
        case .set(let id): return id
        }
    }
}
