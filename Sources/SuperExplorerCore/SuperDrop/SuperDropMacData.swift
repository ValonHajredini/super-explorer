import Foundation

/// What a Mac keeps about an item beyond its bytes (NB5b, rule book §12): dates, permission bits, the hidden and locked flags and the extended
/// attributes (Finder tags, comment, custom icon, resource fork…). One value per list entry, written as the `m` member of the entry.
public struct SuperDropMacData: Equatable, Sendable {
    /// A small extended attribute: its value travels inside the list.
    public struct Attribute: Equatable, Sendable {
        public var name: String
        public var value: Data
        public init(name: String, value: Data) {
            self.name = name
            self.value = value
        }
    }

    /// A big extended attribute (a resource fork, a custom icon): only its size is in the list, the bytes follow the file's own in the data frames.
    public struct Big: Equatable, Sendable {
        public var name: String
        public var size: Int64
        public init(name: String, size: Int64) {
            self.name = name
            self.size = size
        }
    }

    /// Creation and modification, milliseconds since 1970.
    public var created: Int64?
    public var modified: Int64?
    /// The permission bits exactly as the sender holds them (0…0o7777 on the wire); `nil` = the default of the entry (files 0644, folders 0755).
    public var mode: Int?
    /// `flagHidden` | `flagLocked`; every other bit is ignored.
    public var flags: Int
    public var attributes: [Attribute]
    public var big: [Big]
    /// The true name of the entry's last component when it holds a control character (`Icon\r`): the path carries it with each of them replaced by `_`.
    public var macName: String?

    public static let flagHidden = 1
    public static let flagLocked = 2

    public init(
        created: Int64? = nil, modified: Int64? = nil, mode: Int? = nil, flags: Int = 0, attributes: [Attribute] = [], big: [Big] = [],
        macName: String? = nil
    ) {
        self.created = created
        self.modified = modified
        self.mode = mode
        self.flags = flags & (Self.flagHidden | Self.flagLocked)
        self.attributes = attributes
        self.big = big
        self.macName = macName
    }

    /// Bytes the big attributes add to the file's own stream.
    public var bigBytes: Int64 { big.reduce(0) { $0 + $1.size } }
    /// Bytes the small attributes weigh in the list (names and values).
    public var inlineBytes: Int { attributes.reduce(0) { $0 + $1.name.utf8.count + $1.value.count } }
    public var isHidden: Bool { flags & Self.flagHidden != 0 }
    public var isLocked: Bool { flags & Self.flagLocked != 0 }
}

/// The limits of Mac data and the one deny list (rule book §12.4 and §12.5). Every number is checked by the receiver BEFORE a byte is written.
public enum SuperDropMacRules {
    /// Attributes (small and big) of one entry.
    public static let maxAttributes = 64
    /// Big attributes of one entry.
    public static let maxBigAttributes = 16
    /// A name of an attribute, in UTF-8 bytes (the system's own limit is 127).
    public static let maxNameBytes = 127
    /// A small attribute's value; anything bigger travels as a big one.
    public static let maxInlineValue = 2048
    /// Names and values of all small attributes of one entry.
    public static let maxInlineTotal = 16 * 1024
    /// One big attribute (a 16 MiB resource fork must travel).
    public static let maxBigValue: Int64 = 64 * 1024 * 1024
    /// All big attributes of one entry.
    public static let maxBigPerEntry: Int64 = 128 * 1024 * 1024
    /// All big attributes of a transfer.
    public static let maxBigPerTransfer: Int64 = 1024 * 1024 * 1024
    /// All small attributes of a transfer (this is memory: the receiver holds the list).
    public static let maxInlinePerTransfer = 64 * 1024 * 1024
    /// The mac name of an entry's last component.
    public static let maxMacNameBytes = 255

    /// A name the receiver may ever pass to the system: UTF-8, 1…127 bytes, no control character.
    public static func isValidName(_ name: String) -> Bool {
        let count = name.utf8.count
        guard count >= 1, count <= maxNameBytes else { return false }
        for scalar in name.unicodeScalars where scalar.properties.generalCategory == .control { return false }
        return true
    }

    /// A name that is never sent and never applied (rule book §12.5). The comparison ignores case.
    public static func isDenied(_ name: String) -> Bool {
        let lower = name.lowercased()
        if deniedNames.contains(lower) { return true }
        for prefix in deniedPrefixes where lower.hasPrefix(prefix) { return true }
        return false
    }

    private static let deniedNames: Set<String> = [
        "com.apple.quarantine",  // the receiver's own mark replaces it
        "com.apple.provenance",  // belongs to the machine that made the file
        "com.apple.macl",  // which apps may open the file: a grant of the sender's computer
        "com.apple.rootless",  // system integrity: only the system may set it
        "com.apple.lastuseddate#ps",  // when the sender last opened it
        "com.apple.metadata:kmditemwherefroms",  // where the sender downloaded it from: its browsing history
        "com.apple.metadata:kmditemdownloadeddate",  // when it did: the same history
        "com.apple.metadata:kmditemresumablecopy",  // a half-finished Finder copy of the sender
        "com.apple.application-instance",  // the sender's running instance of an app
        SuperDropMacStream.standInAttribute.lowercased(),  // the e2e Windows stand-in's own store: never an ordinary attribute of a Mac to Mac send
    ]

    private static let deniedPrefixes: [String] = [
        "com.apple.system.",  // the system's own (access control lists, protection…)
        "com.apple.finder.copy.",  // Finder's bookkeeping of a copy under way
        "com.apple.metadata:kmdlabel_",  // Spotlight's label: tied to the sender's index
        "com.apple.fileprovider.",  // cloud storage state of the sender
        "com.apple.diskimages.",  // disk image checksums of the sender
        "com.apple.appstore.",  // purchase records of the sender
    ]
}

/// `m` as JSON text, and back (rule book §12.2).
public enum SuperDropMacCodec {
    /// The JSON object of `mac`, members in a fixed order (`c t o f a x n`); small attributes sorted by name.
    public static func json(_ mac: SuperDropMacData) -> String {
        var fields: [String] = []
        if let created = mac.created { fields.append("\"c\":\(created)") }
        if let modified = mac.modified { fields.append("\"t\":\(modified)") }
        if let mode = mac.mode { fields.append("\"o\":\(mode)") }
        if mac.flags != 0 { fields.append("\"f\":\(mac.flags)") }
        if !mac.attributes.isEmpty {
            let rows = mac.attributes.sorted { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
                .map { SuperDropJSON.quote($0.name) + ":\"" + $0.value.base64EncodedString() + "\"" }
            fields.append("\"a\":{" + rows.joined(separator: ",") + "}")
        }
        if !mac.big.isEmpty {
            let rows = mac.big.map { "{\"n\":\(SuperDropJSON.quote($0.name)),\"s\":\($0.size)}" }
            fields.append("\"x\":[" + rows.joined(separator: ",") + "]")
        }
        if let name = mac.macName { fields.append("\"n\":" + SuperDropJSON.quote(name)) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    /// A rough upper bound of what `json` writes (for cutting the list into parts without building every entry's text twice).
    public static func estimatedBytes(_ mac: SuperDropMacData) -> Int {
        var bytes = 50
        for attribute in mac.attributes { bytes += attribute.name.utf8.count * 2 + (attribute.value.count + 2) / 3 * 4 + 12 }
        for item in mac.big { bytes += item.name.utf8.count * 2 + 40 }
        if let name = mac.macName { bytes += name.utf8.count * 6 + 10 }
        return bytes
    }

    /// Read the `m` member of an entry; `nil` = invalid (the whole list is refused). Unknown members are ignored. A folder or a link has no big attributes.
    public static func decode(_ raw: Any, isFolder: Bool, isLink: Bool) -> SuperDropMacData? {
        guard let object = raw as? [String: Any] else { return nil }
        let limit: Int64 = 1 << 53
        func integer(_ key: String, in range: ClosedRange<Int64>) -> Int64?? {
            guard let value = object[key] else { return .some(nil) }
            guard let number = SuperDropJSON.integer(value), range.contains(number) else { return nil }
            return .some(number)
        }
        guard let created = integer("c", in: -limit...limit), let modified = integer("t", in: -limit...limit),
            let mode = integer("o", in: 0...0o7777), let flags = integer("f", in: 0...255)
        else { return nil }
        var result = SuperDropMacData(created: created, modified: modified, mode: mode.map(Int.init), flags: Int(flags ?? 0))
        var names = Set<String>()
        if let small = object["a"] {
            guard let table = small as? [String: Any], table.count <= SuperDropMacRules.maxAttributes else { return nil }
            var total = 0
            for (name, value) in table {
                guard SuperDropMacRules.isValidName(name), let text = value as? String, !(value is NSNumber),
                    text.utf8.count <= (SuperDropMacRules.maxInlineValue + 2) / 3 * 4,
                    let bytes = Data(base64Encoded: text), bytes.count <= SuperDropMacRules.maxInlineValue
                else { return nil }
                total += name.utf8.count + bytes.count
                if total > SuperDropMacRules.maxInlineTotal { return nil }
                names.insert(name)
                result.attributes.append(.init(name: name, value: bytes))
            }
            result.attributes.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
        }
        if let rows = object["x"] {
            guard !isFolder, !isLink, let list = rows as? [Any], list.count <= SuperDropMacRules.maxBigAttributes,
                list.count + result.attributes.count <= SuperDropMacRules.maxAttributes
            else { return nil }
            var total: Int64 = 0
            for element in list {
                guard let row = element as? [String: Any], let name = row["n"] as? String, !(row["n"] is NSNumber), SuperDropMacRules.isValidName(name),
                    let rawSize = row["s"], let size = SuperDropJSON.integer(rawSize), size >= 1, size <= SuperDropMacRules.maxBigValue,
                    names.insert(name).inserted
                else { return nil }
                total += size
                if total > SuperDropMacRules.maxBigPerEntry { return nil }
                result.big.append(.init(name: name, size: size))
            }
        }
        if let value = object["n"] {
            guard let name = value as? String, !(value is NSNumber), isValidMacName(name) else { return nil }
            result.macName = name
        }
        return result
    }

    /// The true name of a component (rule book §12.6): one name, no `/`, no NUL, not `.` or `..`, at most 255 bytes.
    public static func isValidMacName(_ name: String) -> Bool {
        let count = name.utf8.count
        guard count >= 1, count <= SuperDropMacRules.maxMacNameBytes, name != ".", name != ".." else { return false }
        return !name.utf8.contains(where: { $0 == UInt8(ascii: "/") || $0 == 0 })
    }

    /// A name with each control character replaced by `_` (the form the path carries, rule book §12.6).
    public static func substituted(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return name }
        var out = String.UnicodeScalarView()
        for scalar in name.unicodeScalars { out.append(scalar.properties.generalCategory == .control ? "_" : scalar) }
        return String(out)
    }
}

/// Dates on the wire.
public enum SuperDropMacTime {
    public static func milliseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1000 + Int64(time.tv_nsec) / 1_000_000 }

    public static func timespec(milliseconds: Int64) -> timespec {
        var seconds = milliseconds / 1000
        var rest = milliseconds % 1000
        if rest < 0 {
            rest += 1000
            seconds -= 1
        }
        return Darwin.timespec(tv_sec: Int(seconds), tv_nsec: Int(rest) * 1_000_000)
    }
}

extension SuperDropMacRules {
    /// The mode a receiver gives an item (rule book §12.7): what the sender holds, cut to owner `rwx` and group / other `r-x` — never a setuid, setgid or
    /// sticky bit, never group or other write — and the owner always keeps read and write (a folder: all three), so the receiver can always use and
    /// remove what it received (a read-only item is what *locked* is for). `nil` = the entry said nothing: files `0644`, folders `0755`.
    public static func safeMode(_ sent: Int?, isFolder: Bool) -> mode_t {
        guard let sent else { return isFolder ? 0o755 : 0o644 }
        return mode_t(sent & 0o755) | (isFolder ? 0o700 : 0o600)
    }

    /// Does a Windows computer keep Mac data beside the item (rule book §12.8)? Only when there is something it cannot hold itself: attributes,
    /// permission bits, a link, or a Mac name that differs.
    public static func needsStream(_ mac: SuperDropMacData?, link: String?) -> Bool {
        if link != nil { return true }
        guard let mac else { return false }
        return !mac.attributes.isEmpty || !mac.big.isEmpty || mac.mode != nil || mac.macName != nil
    }
}

/// The Mac data a Windows computer keeps unchanged in an alternate data stream named `superdrop.mac` (rule book §12.8) and sends back as it came.
/// On a Mac (the e2e's stand-in for Windows) the same bytes are one extended attribute of the same name.
public struct SuperDropMacStream: Equatable, Sendable {
    public static let name = "superdrop.mac"
    public var mac: SuperDropMacData
    /// Every attribute's value, small and big.
    public var values: [String: Data]
    public var link: String?

    public init(mac: SuperDropMacData, values: [String: Data], link: String?) {
        self.mac = mac
        self.values = values
        self.link = link
    }

    /// `{"v":1,"c":…,"t":…,"o":…,"f":…,"a":{name:base64},"l":"target","n":"Mac name"}` (members only when there is something to say).
    public func encode() -> Data {
        var fields = ["\"v\":1"]
        if let value = mac.created { fields.append("\"c\":\(value)") }
        if let value = mac.modified { fields.append("\"t\":\(value)") }
        if let value = mac.mode { fields.append("\"o\":\(value)") }
        if mac.flags != 0 { fields.append("\"f\":\(mac.flags)") }
        if !values.isEmpty {
            let rows = values.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }.map { SuperDropJSON.quote($0.key) + ":\"" + $0.value.base64EncodedString() + "\"" }
            fields.append("\"a\":{" + rows.joined(separator: ",") + "}")
        }
        if let link { fields.append("\"l\":" + SuperDropJSON.quote(link)) }
        if let name = mac.macName { fields.append("\"n\":" + SuperDropJSON.quote(name)) }
        return Data(("{" + fields.joined(separator: ",") + "}").utf8)
    }

    /// Read a stream back; `nil` when it is not one of ours (it is then ignored). Values over the inline limit become big attributes again.
    public static func decode(_ data: Data) -> SuperDropMacStream? {
        guard data.count <= 400 * 1024 * 1024, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], object["v"] as? Int == 1 else { return nil }
        func integer(_ key: String) -> Int64? { object[key].flatMap { SuperDropJSON.integer($0) } }
        var mac = SuperDropMacData(created: integer("c"), modified: integer("t"), mode: integer("o").map(Int.init), flags: Int(integer("f") ?? 0))
        var values: [String: Data] = [:]
        if let table = object["a"] as? [String: Any] {
            for (name, raw) in table.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
                guard SuperDropMacRules.isValidName(name), let text = raw as? String, let bytes = Data(base64Encoded: text) else { continue }
                values[name] = bytes
                if bytes.count <= SuperDropMacRules.maxInlineValue { mac.attributes.append(.init(name: name, value: bytes)) } else if !bytes.isEmpty {
                    mac.big.append(.init(name: name, size: Int64(bytes.count)))
                }
            }
        }
        if let name = object["n"] as? String, SuperDropMacCodec.isValidMacName(name) { mac.macName = name }
        return SuperDropMacStream(mac: mac, values: values, link: object["l"] as? String)
    }
}

/// What the receiver does with one entry's Mac data once the item exists (rule book §12.7).
public struct SuperDropMacApplication: Sendable {
    /// What the receiving system does with it.
    public enum Mode: Sendable, Equatable {
        /// A Mac: dates, permission bits (cut to what is safe), hidden, and every attribute that is not denied.
        case mac
        /// The Windows stand-in (e2e): dates and hidden only; everything else is kept in ONE attribute (`SuperDropMacStream.standInAttribute`), as Windows keeps it in an NTFS stream.
        case windows
    }

    public var mac: SuperDropMacData
    /// Every attribute's value (the small ones and the big ones), by name.
    public var values: [String: Data]
    public var link: String?
    public var mode: Mode

    public init(mac: SuperDropMacData, values: [String: Data], link: String? = nil, mode: Mode) {
        self.mac = mac
        self.values = values
        self.link = link
        self.mode = mode
    }

    /// The flags that go on at once: hidden (locked comes last, after the item has its name).
    private static let ufHidden: UInt32 = 0x8000

    func apply(fd: Int32, isFolder: Bool, isLink: Bool = false) {
        switch mode {
        case .mac:
            if !isLink {
                for (name, value) in values.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
                    guard SuperDropMacRules.isValidName(name), !SuperDropMacRules.isDenied(name) else { continue }
                    _ = value.withUnsafeBytes { fsetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }  // a volume that refuses is no failure
                }
                // a file is made 0644 and a folder 0755 (less the umask): most items already have the mode, and a `fstat` costs a tenth of a `fchmod`
                let wanted = SuperDropMacRules.safeMode(mac.mode, isFolder: isFolder)
                var current = stat()
                if fstat(fd, &current) != 0 || Int(current.st_mode & 0o7777) != Int(wanted) { fchmod(fd, wanted) }
            }
        case .windows:
            if SuperDropMacRules.needsStream(mac, link: link) {
                let kept = values.filter { SuperDropMacRules.isValidName($0.key) && !SuperDropMacRules.isDenied($0.key) }
                let stream = SuperDropMacStream(mac: mac, values: kept, link: link)
                let bytes = stream.encode()
                _ = bytes.withUnsafeBytes { fsetxattr(fd, SuperDropMacStream.standInAttribute, $0.baseAddress, $0.count, 0, 0) }
            }
        }
        // times, one call: creation and modification (`ATTR_CMN_CRTIME` then `ATTR_CMN_MODTIME` are applied in that order, so the
        // modification date is never earlier than the creation date when the call lands). A date the sender did not give is left as it is.
        if mac.created != nil || mac.modified != nil {
            var wanted = attrlist()
            wanted.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            var stamps: [timespec] = []
            if let created = mac.created {
                wanted.commonattr |= attrgroup_t(ATTR_CMN_CRTIME)
                stamps.append(SuperDropMacTime.timespec(milliseconds: created))
            }
            if let modified = mac.modified {
                wanted.commonattr |= attrgroup_t(ATTR_CMN_MODTIME)
                stamps.append(SuperDropMacTime.timespec(milliseconds: modified))
            }
            _ = stamps.withUnsafeMutableBytes { fsetattrlist(fd, &wanted, $0.baseAddress, $0.count, 0) }
        }
        if mac.isHidden { fchflags(fd, Self.ufHidden) }
    }
}

extension SuperDropMacStream {
    /// The extended attribute the e2e's Windows stand-in keeps the stream in (a Mac has no alternate data streams).
    public static let standInAttribute = "app.superexplorer.superdrop.mac"
}
