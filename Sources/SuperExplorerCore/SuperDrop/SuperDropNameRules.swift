import Foundation

/// Which system a transfer is received on. The rules of both are pure (this file) and tested on `docs/superdrop/samples/names.json`: the Mac
/// app applies `.mac` when it receives; `.windows` is the checked reference of what the Windows app must do, and what the end-to-end tests
/// make a Mac receiver apply (`SE_SUPERDROP_RECEIVER_RULES=windows`, e2e only). Rule book §11.
public enum SuperDropSystem: String, Sendable, Equatable, CaseIterable {
    case mac
    case windows
}

/// The name rules of one receiving system (rule book §11): what one component of a list becomes on that system, and how two names that
/// have become one are told apart. **Deterministic**: two apps given the same input write the same name. Pure, no file system.
public struct SuperDropNameRules: Sendable, Equatable {
    public static let mac = SuperDropNameRules(system: .mac)
    public static let windows = SuperDropNameRules(system: .windows)

    public let system: SuperDropSystem

    public init(system: SuperDropSystem) { self.system = system }

    public static func rules(for system: SuperDropSystem) -> SuperDropNameRules { SuperDropNameRules(system: system) }

    /// The longest component: 255 UTF-8 bytes on the Mac, 255 UTF-16 code units on Windows.
    public static let maxComponent = 255
    /// What a short extension may be: the last `.` and at most 16 more units, no white space.
    public static let maxExtension = 17
    /// Room kept for the working folder of the transfer (about 64) and the number a taken name gets (8) when the whole path is limited.
    public static let pathReserve = 72
    /// The longest whole path: the Mac's `PATH_MAX` of 1024 includes the NUL, Windows' `MAX_PATH` of 260 too.
    public static func maxPath(of system: SuperDropSystem) -> Int { system == .mac ? 1023 : 259 }
    /// What a folder's path leaves for what is below it.
    public static let folderHeadroom = 64
    /// The least room a whole path is given, however long the destination is.
    public static let minimumBudget = 100
    /// A component is never given less room than this (a number and a letter must still fit).
    public static let minimumComponent = 8

    /// The units a name is measured in on this system.
    public func length(_ text: String) -> Int { system == .mac ? text.utf8.count : text.utf16.count }

    func length(_ scalar: Unicode.Scalar) -> Int {
        system == .mac ? (scalar.value < 0x80 ? 1 : scalar.value < 0x800 ? 2 : scalar.value < 0x10000 ? 3 : 4) : (scalar.value > 0xFFFF ? 2 : 1)
    }

    func length(_ scalars: [Unicode.Scalar]) -> Int { scalars.reduce(0) { $0 + length($1) } }

    /// The room for the path of an entry: the longest path (components joined by `/`) the receiver accepts below a destination folder whose
    /// own path is `destinationLength` units long.
    public func pathBudget(destinationLength: Int) -> Int {
        max(Self.maxPath(of: system) - destinationLength - 1 - Self.pathReserve, Self.minimumBudget)
    }

    // MARK: one component

    /// What one component becomes. `topLevel`: the component names an item of the transfer itself (no folder above it).
    ///
    /// 1. Controls (U+0001–U+001F, U+007F–U+009F) and the bidirectional overrides, embeddings and isolates (U+202A–U+202E, U+2066–U+2069) are removed.
    /// 2. Windows: `< > : " / \ | ? *` become `_`; trailing dots and spaces are removed.
    /// 3. Mac, top-level only: leading dots are removed.
    /// 4. A name that is now empty, `.` or `..` is `File`.
    /// 5. Windows: a reserved device name gets `_` after its stem (`CON.txt` becomes `CON_.txt`).
    /// 6. The name is cut to 255 units on a character boundary, a short extension kept (Windows: trailing dots and spaces go again).
    ///
    /// `changed` is true when the result is not the input, scalar by scalar (not Swift's canonical equality: NFC and NFD are different bytes).
    public func component(_ raw: String, topLevel: Bool) -> (name: String, changed: Bool) {
        var scalars = Array(raw.unicodeScalars).filter { !Self.isRemoved($0) }
        if system == .windows {
            scalars = scalars.map { Self.windowsForbidden.contains($0) ? "_" : $0 }
            while let last = scalars.last, last == "." || last == " " { scalars.removeLast() }
        } else if topLevel {
            while scalars.first == "." { scalars.removeFirst() }
        }
        if scalars.isEmpty || scalars == ["."] || scalars == [".", "."] { scalars = Array("File".unicodeScalars) }
        if system == .windows { scalars = Self.avoidingReserved(scalars) }
        scalars = fit(scalars, to: Self.maxComponent)
        if system == .windows { scalars = settledForWindows(scalars, limit: Self.maxComponent, empty: "File") }
        let name = String(String.UnicodeScalarView(scalars))
        return (name, scalars != Array(raw.unicodeScalars))
    }

    static func isRemoved(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return value < 0x20 || (0x7F...0x9F).contains(value) || (0x202A...0x202E).contains(value) || (0x2066...0x2069).contains(value)
    }

    static let windowsForbidden: Set<Unicode.Scalar> = ["<", ">", ":", "\"", "/", "\\", "|", "?", "*"]

    /// The names Windows keeps for devices: the stem of a file name (what is before the first dot, trailing spaces ignored) may not be one of them, in
    /// any case, with any extension. `COM¹ COM² COM³ LPT¹ LPT² LPT³` count, as do `COM0` and `LPT0`, `CONIN$` and `CONOUT$`.
    static let reservedStems: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        for digit in "0123456789" { names.insert("COM\(digit)"); names.insert("LPT\(digit)") }
        for digit in "¹²³" { names.insert("COM\(digit)"); names.insert("LPT\(digit)") }
        return names
    }()

    static func avoidingReserved(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        let stemEnd = scalars.firstIndex(of: ".") ?? scalars.count
        var trimmedEnd = stemEnd
        while trimmedEnd > 0, scalars[trimmedEnd - 1] == " " { trimmedEnd -= 1 }
        // ASCII letters only are folded: that is how the file system compares device names
        let stem = String(String.UnicodeScalarView(scalars[..<trimmedEnd].map { ($0.value >= 0x61 && $0.value <= 0x7A) ? Unicode.Scalar($0.value - 32)! : $0 }))
        guard reservedStems.contains(stem) else { return scalars }
        return Array(scalars[..<trimmedEnd]) + ["_"] + Array(scalars[trimmedEnd...])
    }

    // MARK: extension and cutting

    /// The stem and the short extension of a name (`.pdf`, `.tar`), the extension empty when there is none. A dot at the start or the end is no
    /// extension; neither is a piece with white space or more than 17 units.
    func split(_ scalars: [Unicode.Scalar]) -> (stem: [Unicode.Scalar], ext: [Unicode.Scalar]) {
        guard let dot = scalars.lastIndex(of: "."), dot > 0, dot < scalars.count - 1 else { return (scalars, []) }
        let ext = Array(scalars[dot...])
        guard length(ext) <= Self.maxExtension, !ext.contains(where: { $0.properties.isWhitespace }) else { return (scalars, []) }
        return (Array(scalars[..<dot]), ext)
    }

    /// `scalars` cut to `limit` units on a scalar boundary, the short extension kept (the stem gives way, never to nothing).
    func fit(_ scalars: [Unicode.Scalar], to limit: Int) -> [Unicode.Scalar] {
        guard length(scalars) > limit else { return scalars }
        var (stem, ext) = split(scalars)
        if length(ext) >= limit { (stem, ext) = (scalars, []) }  // a one-unit limit keeps no extension
        return prefix(stem, units: limit - length(ext)) + ext
    }

    func prefix(_ scalars: [Unicode.Scalar], units limit: Int) -> [Unicode.Scalar] {
        var used = 0
        var result: [Unicode.Scalar] = []
        for scalar in scalars {
            let size = length(scalar)
            if used + size > limit { break }
            result.append(scalar)
            used += size
        }
        return result
    }

    /// `name` cut to `limit` units (the short extension kept) — a component that does not fit what is left of the path.
    public func cut(_ name: String, to limit: Int) -> String {
        var scalars = fit(Array(name.unicodeScalars), to: max(limit, 1))
        if system == .windows { scalars = settledForWindows(scalars, limit: max(limit, 1), empty: "_") }
        if scalars.isEmpty { scalars = ["_"] }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Windows, after a cut: trailing dots and spaces go again, and a cut can leave a reserved stem the name did not have before (`NUL` + 252 spaces + `xx`
    /// is cut to `NUL` + spaces, and the spaces go): step 7 is applied again and the name cut again (the `_` is one unit longer), until it holds.
    func settledForWindows(_ input: [Unicode.Scalar], limit: Int, empty: String) -> [Unicode.Scalar] {
        var scalars = input
        for _ in 0..<3 {
            while let last = scalars.last, last == "." || last == " " { scalars.removeLast() }
            if scalars.isEmpty { return Array(empty.unicodeScalars) }
            let fixed = Self.avoidingReserved(scalars)
            if fixed == scalars { return scalars }
            scalars = fit(fixed, to: limit)
        }
        while let last = scalars.last, last == "." || last == " " { scalars.removeLast() }
        return scalars.isEmpty ? Array(empty.unicodeScalars) : scalars
    }

    // MARK: numbers

    /// The name tried the `n`-th time (`n` ≥ 2): "stem 2.ext" for a file, "name 2" for a folder, a name without extension or one that only starts with a dot
    /// (`.gitignore 2`). The stem gives way when the name would become longer than `limit` (255 units, or what is left of the path).
    public func numbered(_ name: String, _ n: Int, isFolder: Bool, limit: Int = SuperDropNameRules.maxComponent) -> String {
        guard n > 1 else { return name }
        let scalars = Array(name.unicodeScalars)
        let (stem, ext) = isFolder ? (scalars, []) : split(scalars)
        let suffix = Array(" \(n)".unicodeScalars)
        let room = max(limit - length(ext) - length(suffix), 1)
        return String(String.UnicodeScalarView(prefix(stem, units: room) + suffix + ext))
    }

    /// Two names are the same name on the receiving system's file system: canonical decomposition and full case folding (`ß` is `ss`, `É` is `é`).
    /// **One key for both systems**: a Windows or Mac volume that is case-insensitive would merge them, and two names that look the same
    /// (`é` composed and decomposed) are one to the person too.
    public static func collisionKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
            .decomposedStringWithCanonicalMapping
    }
}
