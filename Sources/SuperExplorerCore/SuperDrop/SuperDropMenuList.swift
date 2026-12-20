import Foundation

/// **The list of computers every "send from here" place offers (NB11, rule book §18.1).** One pure function, so a right-click menu, the File
/// menu, the Drop Stack's button, the sidebar and the map's drop all agree: trusted first (with the check), the others by name, grey
/// computers shown and disabled, blocked ones never listed, at most `menuCap`, the rest behind "Other Computers…".
public enum SuperDropMenuList {
    /// The most computers a menu lists; a sidebar shows `sidebarCap`.
    public static let menuCap = 12
    public static let sidebarCap = 8

    /// What the list knows of one computer (the map's model, plus what the trust book says).
    public struct Candidate: Equatable, Sendable {
        public var id: SuperDropID
        public var name: String
        public var isTrusted: Bool
        public var isBlocked: Bool
        /// `nil` = announces now; a date = a grey computer (§17.3).
        public var lastSeen: Date?
        public init(id: SuperDropID, name: String, isTrusted: Bool = false, isBlocked: Bool = false, lastSeen: Date? = nil) {
            self.id = id
            self.name = name
            self.isTrusted = isTrusted
            self.isBlocked = isBlocked
            self.lastSeen = lastSeen
        }
    }

    public struct Entry: Equatable, Sendable, Identifiable {
        public var id: SuperDropID
        public var name: String
        public var isTrusted: Bool
        /// A grey computer is listed and cannot be chosen.
        public var isEnabled: Bool
        public var lastSeen: Date?
    }

    public struct Result: Equatable, Sendable {
        public var entries: [Entry]
        /// How many computers did not fit (they are reached with "Other Computers…" / "More…").
        public var hidden: Int
        /// Nobody to list: the menu says "No computers nearby".
        public var isEmpty: Bool { entries.isEmpty }
        /// The menu has "Other Computers…" whenever there is at least one computer (it opens the map in choose mode).
        public var offersOthers: Bool { !entries.isEmpty }
        /// Computers that can be chosen right now.
        public var choosable: [Entry] { entries.filter(\.isEnabled) }
    }

    /// Rule book §18.1: announcing + trusted (by name), announcing + not trusted (by name), then grey ones (trusted by construction, by
    /// name); blocked never. Names compare without case and accents, then by ID.
    public static func build(_ candidates: [Candidate], limit: Int = menuCap) -> Result {
        let visible = candidates.filter { !$0.isBlocked }
        func rank(_ c: Candidate) -> Int { c.lastSeen != nil ? 2 : (c.isTrusted ? 0 : 1) }
        let sorted = visible.sorted { a, b in
            let (ra, rb) = (rank(a), rank(b))
            if ra != rb { return ra < rb }
            let (fa, fb) = (key(a.name), key(b.name))
            if fa != fb { return fa < fb }
            return a.id.string < b.id.string
        }
        let shown = sorted.prefix(max(0, limit)).map {
            Entry(id: $0.id, name: $0.name, isTrusted: $0.isTrusted, isEnabled: $0.lastSeen == nil, lastSeen: $0.lastSeen)
        }
        return Result(entries: Array(shown), hidden: max(0, sorted.count - shown.count))
    }

    private static func key(_ name: String) -> String { name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
}

/// What may be sent from a selection or a drop (NB11, rule book §18.1): files, folders and packages that exist and can be read. A link,
/// something that is gone and something the person may not read are not offered (the walk of §9.3 would leave them out anyway).
public enum SuperDropSendable {
    public static func items(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls where url.isFileURL {
            let path = url.path
            guard seen.insert(path).inserted, isSendable(path) else { continue }
            result.append(url)
        }
        return result
    }

    public static func isSendable(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { return false }
        return access(path, R_OK) == 0
    }
}

/// The words of the choose-mode strip (§18.3) and of the menus (§18.1), in one place, so the Mac app and the tests say the same.
public enum SuperDropSendText {
    public static var submenuTitle: String { String(localized: "Send with Super Drop") }
    public static var chooseCommandTitle: String { String(localized: "Send with Super Drop…") }
    public static var otherComputers: String { String(localized: "Other Computers…") }
    public static var openSuperDrop: String { String(localized: "Open Super Drop") }
    public static var nobodyNearby: String { String(localized: "No computers nearby") }
    public static var more: String { String(localized: "More…") }

    /// "Report.pdf" in quotes for one thing, else "3 items" (the number of top-level items).
    public static func what(names: [String]) -> String {
        names.count == 1 ? "“\(names[0])”" : Formatting.itemCount(names.count)
    }

    /// "Choose a computer to send “Report.pdf”" / "Choose a computer to send 3 items".
    public static func chooseStrip(names: [String]) -> String {
        let what = what(names: names)
        return String(localized: "Choose a computer to send \(what)")
    }
}
