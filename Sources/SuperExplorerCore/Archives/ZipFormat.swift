import Foundation

/// One entry of a ZIP archive's table of contents (the central directory), as the reader hands it out. Nothing of its data is read.
public struct ZipEntry: Sendable, Equatable {
    /// The name as stored (decoded), with a trailing `/` for a folder.
    public var name: String
    public var isDirectory: Bool
    /// Unpacked size (0 for a folder).
    public var size: UInt64
    /// Packed size (0 for a folder).
    public var packedSize: UInt64
    public var modified: Date?
    /// 0 = stored, 8 = deflate.
    public var method: UInt16
    public var flags: UInt16
    public var crc32: UInt32
    /// Where the entry's local header is, from the start of the file (already corrected for data in front of the archive).
    public var localHeaderOffset: UInt64
    /// Unix permission bits and type (`st_mode`), when the archive was made on a Unix / macOS host.
    public var unixMode: UInt16?

    public init(
        name: String, isDirectory: Bool, size: UInt64 = 0, packedSize: UInt64 = 0, modified: Date? = nil, method: UInt16 = 0,
        flags: UInt16 = 0, crc32: UInt32 = 0, localHeaderOffset: UInt64 = 0, unixMode: UInt16? = nil
    ) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.packedSize = packedSize
        self.modified = modified
        self.method = method
        self.flags = flags
        self.crc32 = crc32
        self.localHeaderOffset = localHeaderOffset
        self.unixMode = unixMode
    }

    public var isEncrypted: Bool { flags & 0x1 != 0 }

    public var isSymlink: Bool { unixMode.map { UInt32($0) & UInt32(S_IFMT) == UInt32(S_IFLNK) } ?? false }

    /// What macOS adds beside the real contents: the `__MACOSX/` folder (Archive Utility) and `._name` AppleDouble files
    /// (`ditto -c -k`). `ditto` folds them back into the files' attributes; they are never shown and never counted.
    public var isMacMetadata: Bool { ZipNames.isMacMetadata(name) }
}

/// Sizes in a ZIP are whatever the file says (ZIP64: any 64-bit number), so they are summed without ever trapping on overflow.
public enum ZipSizes {
    public static func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }
}

/// The table of contents of an archive, possibly cut short.
public struct ZipDirectory: Sendable, Equatable {
    /// What was read, in the archive's order (macOS metadata left out).
    public var entries: [ZipEntry]
    /// How many entries the archive has (macOS metadata left out). Exact when `!truncated`, else the archive's own count minus the
    /// metadata entries met on the way.
    public var total: Int
    /// `entries` holds only the first ones: the reader stopped at the limit.
    public var truncated: Bool
    /// The archive's comment is not read; what is here is the sum of what the entries claim to hold when unpacked.
    public var totalSize: UInt64 { entries.reduce(0) { ZipSizes.add($0, $1.size) } }
    public var totalPackedSize: UInt64 { entries.reduce(0) { ZipSizes.add($0, $1.packedSize) } }

    public init(entries: [ZipEntry], total: Int, truncated: Bool) {
        self.entries = entries
        self.total = total
        self.truncated = truncated
    }
}

/// Names inside archives: the extension list of what the preview opens, macOS metadata, legacy encodings.
public enum ZipNames {
    /// What the archive renderer claims by extension (Hap's `ZIP_EXTENSIONS`): `.zip` and the formats that are zips by another
    /// name. Office documents (`docx`, `xlsx`, …) are documents, not archives: they keep their own previews.
    public static let extensions: Set<String> = ["zip", "jar", "war", "ear", "apk", "ipa", "epub", "xpi", "crx", "nupkg", "whl"]

    public static func isArchiveExtension(_ ext: String) -> Bool { extensions.contains(ext.lowercased()) }

    /// Is this name (a path inside an archive) something macOS added: `__MACOSX/…` or an AppleDouble `._name`?
    public static func isMacMetadata(_ name: String) -> Bool {
        if name.hasPrefix("__MACOSX/") || name == "__MACOSX" { return true }
        let last = name.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        return last.hasPrefix("._")
    }

    /// Decode a stored name. Flag bit 11 says UTF-8; without it a name that happens to be valid UTF-8 is read as UTF-8 (what almost
    /// every tool writes), and only a name that is not is read as the format's legacy code page, IBM 437.
    public static func decode(_ bytes: [UInt8], utf8Flag: Bool) -> String {
        if let text = String(bytes: bytes, encoding: .utf8) { return text }  // valid UTF-8 (a NUL stays: the safety check looks for it)
        if utf8Flag { return String(decoding: bytes, as: UTF8.self) }
        return String(bytes.map { $0 < 0x80 ? Character(UnicodeScalar($0)) : cp437[Int($0) - 0x80] })
    }

    /// IBM code page 437, the upper half (0x80…0xFF).
    static let cp437: [Character] = Array(
        "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u{00A0}")
}
