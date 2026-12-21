import Foundation

/// A top-level item the offer names (NB4, rule book §9.3): its name as the sender calls it and whether it is a folder.
public struct SuperDropOfferItem: Equatable, Sendable {
    public var name: String
    public var isFolder: Bool

    public init(name: String, isFolder: Bool = false) {
        self.name = name
        self.isFolder = isFolder
    }
}

/// What an `offer` says (NB4, rule book §9.3): **only a summary**, so the receiver's question can appear at once. The whole list follows in
/// `list` messages. One file is a transfer of one item. Fields NB6 (resume) and NB7 will use are NOT here: they are reserved names that a
/// reader ignores (§9.7).
public struct SuperDropOffer: Equatable, Sendable {
    /// The transfer's id: 32 lowercase hex digits, chosen by the sender, random.
    public var id: String
    /// The number of files in the whole transfer.
    public var count: Int
    /// The number of folders, at any depth.
    public var folders: Int
    /// The sum of the sizes of all files, in bytes.
    public var size: Int64
    /// The number of top-level items (what the person picked).
    public var top: Int
    /// The first `maxItems` top-level items, in list order (the question shows them).
    public var items: [SuperDropOfferItem]
    /// How many links the sender left out (§9.9).
    public var links: Int
    /// The size of the biggest file of the transfer (0 = the sender did not say): a receiver whose file system cannot hold it says no before the person is asked (§10.3).
    public var largest: Int64
    /// A type identifier (a UTI such as `com.adobe.pdf`, or a file extension) for the card's picture; only for one file; may be empty.
    public var kind: String
    /// NB16 (§23.8): the one-time ticket of a passed-on question the person already accepted (32 lowercase hex digits); empty = an ordinary question.
    public var ticket: String

    public init(
        id: String, count: Int, folders: Int, size: Int64, top: Int, items: [SuperDropOfferItem], links: Int = 0, largest: Int64 = 0, kind: String = "", ticket: String = ""
    ) {
        self.ticket = ticket
        self.id = id
        self.count = count
        self.folders = folders
        self.size = size
        self.top = top
        self.items = items
        self.links = links
        self.largest = largest
        self.kind = kind
    }

    /// A transfer of one file (what NB2 sent).
    public init(id: String, name: String, size: Int64, kind: String = "") {
        self.init(id: id, count: 1, folders: 0, size: size, top: 1, items: [SuperDropOfferItem(name: name)], kind: kind)
    }

    /// The name of the first item (the one-file card, the notification of a transfer of one).
    public var name: String { items.first?.name ?? "" }
    /// Files plus folders: the "N items" of the card (§9.4).
    public var itemCount: Int { count + folders }
    /// One file and nothing else: the card says "a file".
    public var isOneFile: Bool { top == 1 && count == 1 && folders == 0 }

    public static let maxNameBytes = 1024
    public static let maxKindBytes = 255
    /// The names the offer lists.
    public static let maxItems = 20
    /// JSON numbers are doubles on some platforms: a size is exact up to 2^53 − 1.
    public static let maxSize: Int64 = 9_007_199_254_740_991

    /// A fresh transfer id.
    public static func makeID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return SuperDropHex.encode(bytes)
    }
}

/// One entry of the list (§9.10): a file with its size, or a folder.
public struct SuperDropEntry: Equatable, Sendable {
    /// The path relative to the transfer, components joined by `/`.
    public var path: String
    /// The size of the file's own bytes (the big attributes of `mac` follow them in the same stream, rule book §12).
    public var size: Int64
    public var isFolder: Bool
    /// A symbolic link: its target text (NB5b, rule book §12.3). A link has no size.
    public var link: String?
    /// What the Mac keeps besides the bytes (NB5b, rule book §12.2); `nil` = nothing to say.
    public var mac: SuperDropMacData?

    public var isLink: Bool { link != nil }
    /// Bytes this entry puts on the line: the file's own and its big attributes.
    public var streamSize: Int64 { size + (mac?.bigBytes ?? 0) }

    public init(path: String, size: Int64 = 0, isFolder: Bool = false, link: String? = nil, mac: SuperDropMacData? = nil) {
        self.path = path
        self.size = (isFolder || link != nil) ? 0 : size
        self.isFolder = isFolder
        self.link = link
        self.mac = mac
    }
}

/// Why the receiver said no (the `reason` of a `decline`; absent = the person pressed Decline).
public enum SuperDropDeclineReason: String, Equatable, Sendable {
    /// Not enough room on the receiving computer.
    case space
    /// The receiving computer is busy with another question (one at a time per sender) or has too many connections.
    case busy
    /// A file of the transfer is bigger than the receiving volume can hold (`max` says how big a file may be there, §10.3).
    case size
}

/// What the receiver tells the sender in `saved` about the names it had to change (rule book §9.3, §11.5). Both members are the receiver's own words: a sender that
/// ignores them still has its `saved`. At most `SuperDropList.maxReported` changes are listed; `count` is how many there were.
public struct SuperDropNamesReport: Equatable, Sendable {
    public var count: Int
    public var changes: [SuperDropNameChange]
    public init(count: Int, changes: [SuperDropNameChange]) {
        self.count = count
        self.changes = changes
    }
}

/// Why a side cancelled (the `reason` of a `cancel`, §9.3). An unknown word is read as no reason.
public enum SuperDropCancelReason: String, Equatable, Sendable {
    /// A person pressed Cancel.
    case person
    /// The disk failed (read or write).
    case disk
    case busy
}

/// A file whose size is not what the list said (NB6, rule book §13.6): the list index and the size it has now.
public struct SuperDropSizeChange: Equatable, Sendable {
    public var index: Int
    public var size: Int64
    public init(index: Int, size: Int64) {
        self.index = index
        self.size = size
    }
}

/// A file the receiver will not take at its new size (`go`, rule book §13.6): why, and for `size` how big a file may be there.
public struct SuperDropSkip: Equatable, Sendable {
    public var index: Int
    public var reason: SuperDropDeclineReason
    public var max: Int64?
    public init(index: Int, reason: SuperDropDeclineReason, max: Int64? = nil) {
        self.index = index
        self.reason = reason
        self.max = max
    }
}

/// One message of a Super Drop connection: the JSON object of a control frame. `t` names the message; unknown fields are ignored.
public enum SuperDropMessage: Equatable, Sendable {
    case hello(versions: [Int], name: String, os: String)
    case offer(SuperDropOffer)
    /// A part of the list of everything that is sent (§9.10).
    case list(id: String, part: Int, entries: [SuperDropEntry], last: Bool)
    /// `tok` (NB8, §15.2): the line token the receiver hands out when both computers speak `lines`; an extra line proves it belongs to the transfer with it.
    case accept(id: String, tok: String? = nil)
    /// `max`: with the reason `size`, the largest file the receiving volume can hold, in bytes.
    /// `wait` (NB7, §14.7): with the reason `busy`, how many seconds until the sender may ask again (a stranger who asked too often).
    case decline(id: String, reason: SuperDropDeclineReason?, max: Int64? = nil, wait: Int? = nil)
    /// Either side stops the transfer.
    case cancel(id: String, reason: SuperDropCancelReason? = nil)
    /// The bytes of file entry `index` follow. `at` (NB6, §13.4): the offset of the first data frame, 0 for a file that starts from its first byte.
    case file(id: String, index: Int, at: Int64 = 0)
    /// File entry `index` is complete; `sha256` is the SHA-256 of its bytes.
    case fileEnd(id: String, index: Int, sha256: String)
    /// The sender has sent every file.
    case done(id: String)
    /// The receiver has everything, every file checked, every item in place.
    /// `names`: what the receiver changed in the names (absent when it changed none).
    case saved(id: String, names: SuperDropNamesReport? = nil)
    /// A failure. `code`: `version` · `checksum` · `size` · `protocol` · `busy` · `space` · `disk` · `internal`; the connection is closed after it.
    /// `index`: the list index of the file it concerns, if any.
    case error(code: String, id: String?, index: Int? = nil)
    /// Keep-alive (NB6, §13.2).
    case ping
    /// Sender, first message of a new line: continue transfer `id` (§13.4).
    case resume(id: String)
    /// Receiver: file entry `next` is the first that is not whole and checked, `at` bytes of it are safe on disk (§13.4).
    case have(id: String, next: Int, at: Int64)
    /// Sender: the files whose size is not what the list said (§13.6).
    case change(id: String, files: [SuperDropSizeChange])
    /// Receiver: the answer to `change` — the files it will not take.
    /// `tok` (NB8, §15.2): as in `accept`, for a continued transfer.
    case go(id: String, skip: [SuperDropSkip], tok: String? = nil)
    /// NB8 (§15.3), sender, first message of an extra line: this line belongs to transfer `id`; `tok` is the token the receiver handed out.
    case join(id: String, tok: String)
    /// NB8, receiver: the extra line is part of the transfer now.
    case joined(id: String)
    /// NB7 (rule book §14.3): the sender's commitment to its nonce — `commit` is 64 lower-case hex digits. `alone`: no offer follows, the line only pairs.
    case pair(commit: String, alone: Bool = false)
    /// The responder's nonce (64 hex digits).
    case pairNonce(nonce: String)
    /// The initiator's nonce, opening its commitment (64 hex digits).
    case pairOpen(nonce: String)
    /// "They match" (`ok: true`) or "They don't match" (`ok: false`): this side's person pressed it.
    case pairMatch(ok: Bool)
    /// The receiver asks the sender to start a pairing (§14.4).
    case pairWant
    /// NB13 (rule book §20.4.3): what this computer measured by Bluetooth, said only to a computer that trusts it.
    case near(epoch: UInt64, entries: [SuperDropNearEntry])
}

/// One line of a `near` message: "from here I measured the computer `id` at `metres`, from `samples` samples" (§20.4.3).
public struct SuperDropNearEntry: Equatable, Sendable {
    public var id: String
    public var metres: Double
    public var samples: Int
    public init(id: String, metres: Double, samples: Int) {
        self.id = id
        self.metres = metres
        self.samples = samples
    }
    public static let maxEntries = 64
    public static let maxBytes = 8 * 1024
}

/// NB13 (§20.3.5, §20.4): the Bluetooth members of a hello. `signalLine`: the line exists only for them (`sig:1`); `key`: the sender's signal key S (`sk`);
/// `epoch` / `tokens`: the 24-digit token parts of epoch `be` and `be`+1.
public struct SuperDropHelloSignal: Equatable, Sendable {
    public var signalLine = false
    public var key: Data?
    public var epoch: UInt64?
    public var tokens: [String] = []
    public init(signalLine: Bool = false, key: Data? = nil, epoch: UInt64? = nil, tokens: [String] = []) {
        self.signalLine = signalLine
        self.key = key
        self.epoch = epoch
        self.tokens = tokens
    }
    public var isEmpty: Bool { !signalLine && key == nil && epoch == nil }
}

/// Why a control frame is not a message the reader understands: the connection is closed with no answer (§9.1).
public enum SuperDropMessageError: Error, Equatable, Sendable {
    case notJSON
    case missing(String)
    case invalid(String)
    case unknownType(String)
}

public enum SuperDropMessages {
    /// How much of a `list` part a sender fills (a control message may hold 64 KiB), and how many entries it holds at most.
    public static let listPartBytes = 60_000
    public static let listPartEntries = 2_000
    /// How much of the `names` report of a `saved` is written (the rest of the frame is the message itself).
    public static let reportBytes = 56_000

    // MARK: reading

    /// Does this hello say `resume: 1` (§13.2)? Anything else — no member, another number — is "this computer does not speak resume".
    public static func helloAdvertisesResume(_ json: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "hello",
            let raw = object["resume"], let value = SuperDropJSON.integer(raw)
        else { return false }
        return value == 1
    }

    /// How many lines at once this computer takes for one transfer (NB8, §15.1): the hello's `lines` member, 1…4; no member or anything else = 1.
    public static func helloLines(_ json: Data) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "hello",
            let raw = object["lines"], let value = SuperDropJSON.integer(raw), (1...4).contains(value)
        else { return 1 }
        return Int(value)
    }

    /// `{"t":"error","code":"busy"[,"wait":N]}` — the answer to a computer that must not be told anything (§14.7, §19.4).
    public static func encodeBusy(wait: Int?) -> Data {
        var fields = [("t", SuperDropJSON.quote("error")), ("code", SuperDropJSON.quote("busy"))]
        if let wait, (1...86_400).contains(wait) { fields.append(("wait", String(wait))) }
        return Data(("{" + fields.map { "\(SuperDropJSON.quote($0.0)):\($0.1)" }.joined(separator: ",") + "}").utf8)
    }

    /// The `wait` an `error busy` carries (1…86,400 seconds), else nil.
    public static func errorWait(_ json: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "error",
            let raw = object["wait"], let value = SuperDropJSON.integer(raw), (1...86_400).contains(value)
        else { return nil }
        return Int(value)
    }

    /// NB12 (§19.4): the app version a hello says (`av`), when it is a good one.
    public static func helloAppVersion(_ json: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "hello",
            let text = object["av"] as? String
        else { return nil }
        return SuperDropAppVersion.valid(text)
    }

    /// NB12 (§19.4): the oldest protocol number a hello says it still speaks (`vmin`), else 1; never above its newest `v`.
    public static func helloOldest(_ json: Data, newest: Int) -> Int {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "hello",
            let raw = object["vmin"], let value = SuperDropJSON.integer(raw)
        else { return 1 }
        return SuperDropAppVersion.oldest(Int(clamping: value), newest: newest)
    }

    /// NB13 (§20.3.5, §20.4): the Bluetooth members of a hello. A member that is not as the rule book says is ignored, never an error.
    public static func helloSignal(_ json: Data) -> SuperDropHelloSignal {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "hello" else { return SuperDropHelloSignal() }
        var out = SuperDropHelloSignal()
        if let raw = object["sig"], let value = SuperDropJSON.integer(raw), value == 1 { out.signalLine = true }
        if let text = object["sk"] as? String, !(object["sk"] is NSNumber), let key = SuperDropSignalKeys.parse(text) { out.key = key }
        if let raw = object["be"], let value = SuperDropJSON.integer(raw), value >= 0,
            let list = object["bt"] as? [Any], list.count == 2
        {
            let tokens = list.compactMap { $0 as? String }.filter { SuperDropHex.isLower($0, length: 24) }
            if tokens.count == 2 {
                out.epoch = UInt64(value)
                out.tokens = tokens
            }
        }
        return out
    }

    /// Does this hello say `pair: 1` (§14.2)? Only then does the other computer take `pair`, `pairnonce`, `pairopen`, `pairmatch` and `pairwant`.
    public static func helloAdvertisesPairing(_ json: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any], object["t"] as? String == "hello",
            let raw = object["pair"], let value = SuperDropJSON.integer(raw)
        else { return false }
        return value == 1
    }

    /// §20.4.3: a `near` is taken only if it is exactly as said — a bad id, a distance outside 0.1…40.0, a count outside 1…65535, a repeated id, more than 64 entries
    /// or more than 8 KiB is malformed.
    static func decodeNear(_ object: [String: Any], size: Int) -> Result<SuperDropMessage, SuperDropMessageError> {
        guard size <= SuperDropNearEntry.maxBytes else { return .failure(.invalid("near")) }
        guard let rawEpoch = object["e"], let epoch = SuperDropJSON.integer(rawEpoch), epoch >= 0 else { return .failure(.invalid("e")) }
        guard let list = object["l"] as? [Any], list.count <= SuperDropNearEntry.maxEntries else { return .failure(.invalid("l")) }
        var seen = Set<String>()
        var entries: [SuperDropNearEntry] = []
        for item in list {
            guard let entry = item as? [String: Any], let id = entry["id"] as? String, id.utf8.count == 35, seen.insert(id).inserted,
                let rawD = entry["d"] as? NSNumber, CFGetTypeID(rawD) != CFBooleanGetTypeID(), (0.1...40.0).contains(rawD.doubleValue),
                let rawN = entry["n"], let n = SuperDropJSON.integer(rawN), (1...65_535).contains(n)
            else { return .failure(.invalid("l")) }
            entries.append(SuperDropNearEntry(id: id, metres: rawD.doubleValue, samples: Int(n)))
        }
        return .success(.near(epoch: UInt64(epoch), entries: entries))
    }

    public static func decode(_ json: Data) -> Result<SuperDropMessage, SuperDropMessageError> {
        guard json.count <= SuperDropFrame.maxControlBytes,
            let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        else { return .failure(.notJSON) }
        // readers disagree about a member that appears twice (first wins, last wins): so it is refused (rule book §9.1)
        if SuperDropJSON.hasDuplicateMember(json) { return .failure(.invalid("duplicate member")) }
        guard let type = object["t"] as? String else { return .failure(.missing("t")) }

        func string(_ key: String, maxBytes: Int = 4096) -> Result<String, SuperDropMessageError> {
            guard let value = object[key] else { return .failure(.missing(key)) }
            guard let text = value as? String, !(value is NSNumber), text.utf8.count <= maxBytes else { return .failure(.invalid(key)) }
            return .success(text)
        }
        func transferID() -> Result<String, SuperDropMessageError> {
            switch string("id", maxBytes: 64) {
            case .success(let id): return SuperDropHex.isLower(id, length: 32) ? .success(id) : .failure(.invalid("id"))
            case .failure(let error): return .failure(error)
            }
        }
        /// The `tok` member (NB8): 32 lower-case hex digits, else nil (absent or not a token).
        func token() -> String? {
            guard let text = object["tok"] as? String, !(object["tok"] is NSNumber), SuperDropHex.isLower(text, length: 32) else { return nil }
            return text
        }
        /// A whole number member in `range`.
        func number(_ key: String, in range: ClosedRange<Int64>, from source: [String: Any]? = nil) -> Result<Int64, SuperDropMessageError> {
            guard let raw = (source ?? object)[key] else { return .failure(.missing(key)) }
            guard let value = SuperDropJSON.integer(raw), range.contains(value) else { return .failure(.invalid(key)) }
            return .success(value)
        }

        switch type {
        case "hello":
            guard let raw = object["v"] else { return .failure(.missing("v")) }
            guard let list = raw as? [Any], !list.isEmpty, list.count <= 16 else { return .failure(.invalid("v")) }
            var versions: [Int] = []
            for item in list {
                guard let number = SuperDropJSON.integer(item), (1...65535).contains(number) else { return .failure(.invalid("v")) }
                versions.append(Int(number))
            }
            // the name and the system are the computer's own words (§2.2): cleaned and cut like the hello of the announcement
            let name = (object["name"] as? String).flatMap { SuperDropName.fromWire(Data($0.utf8)) } ?? ""
            let os = ((object["os"] as? String) ?? "").utf8.count <= 16 ? asciiLowercased((object["os"] as? String) ?? "") : ""
            return .success(.hello(versions: versions, name: name, os: os))
        case "offer":
            return decodeOffer(object, id: transferID(), number: number)
        case "list":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            guard case .success(let part) = number("part", in: 0...Int64(SuperDropPaths.maxEntries)) else { return .failure(failure(number("part", in: 0...1))) }
            guard let raw = object["entries"] else { return .failure(.missing("entries")) }
            guard let list = raw as? [Any], !list.isEmpty, list.count <= listPartEntries else { return .failure(.invalid("entries")) }
            var entries: [SuperDropEntry] = []
            entries.reserveCapacity(list.count)
            for element in list {
                guard let entry = element as? [String: Any], let path = entry["p"] as? String, !(entry["p"] is NSNumber),
                    path.utf8.count <= SuperDropPaths.maxPathBytes
                else { return .failure(.invalid("entries")) }
                let folder: Bool
                if let flag = entry["d"] {
                    guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return .failure(.invalid("entries")) }
                    folder = number.boolValue
                } else {
                    folder = false
                }
                var mac: SuperDropMacData?
                if let raw = entry["l"] {
                    // a link: its target, no size, no folder flag (§12.3); it may carry dates and small attributes
                    guard !folder, entry["s"] == nil, let target = raw as? String, !(raw is NSNumber), target.utf8.count <= SuperDropLinkRules.maxTargetBytes
                    else { return .failure(.invalid("entries")) }
                    if let m = entry["m"] {
                        guard let decoded = SuperDropMacCodec.decode(m, isFolder: false, isLink: true) else { return .failure(.invalid("entries")) }
                        mac = decoded
                    }
                    entries.append(SuperDropEntry(path: path, link: target, mac: mac))
                    continue
                }
                if let m = entry["m"] {
                    guard let decoded = SuperDropMacCodec.decode(m, isFolder: folder, isLink: false) else { return .failure(.invalid("entries")) }
                    mac = decoded
                }
                if folder {
                    guard entry["s"] == nil else { return .failure(.invalid("entries")) }  // a folder has no size
                    entries.append(SuperDropEntry(path: path, isFolder: true, mac: mac))
                } else {
                    guard case .success(let size) = number("s", in: 0...SuperDropOffer.maxSize, from: entry) else { return .failure(.invalid("entries")) }
                    entries.append(SuperDropEntry(path: path, size: size, mac: mac))
                }
            }
            var last = false
            if let flag = object["last"] {
                guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return .failure(.invalid("last")) }
                last = number.boolValue
            }
            return .success(.list(id: id, part: Int(part), entries: entries, last: last))
        case "file", "fileend":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            guard case .success(let index) = number("i", in: 0...Int64(SuperDropPaths.maxEntries)) else { return .failure(failure(number("i", in: 0...1))) }
            if type == "file" {
                var at: Int64 = 0
                if let raw = object["at"] {
                    guard let value = SuperDropJSON.integer(raw), (0...SuperDropOffer.maxSize).contains(value) else { return .failure(.invalid("at")) }
                    at = value
                }
                return .success(.file(id: id, index: Int(index), at: at))
            }
            guard let hash = object["sha256"] else { return .failure(.missing("sha256")) }
            guard let digest = hash as? String, !(hash is NSNumber), SuperDropHex.isLower(digest, length: 64) else { return .failure(.invalid("sha256")) }
            return .success(.fileEnd(id: id, index: Int(index), sha256: digest))
        case "accept", "done", "saved":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id):
                switch type {
                case "accept": return .success(.accept(id: id, tok: token()))
                case "done": return .success(.done(id: id))
                default: return .success(.saved(id: id, names: decodeNames(object["names"])))
                }
            }
        case "join":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            guard let tok = token() else { return .failure(.invalid("tok")) }
            return .success(.join(id: id, tok: tok))
        case "joined":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id): return .success(.joined(id: id))
            }
        case "ping":
            return .success(.ping)
        case "resume":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id): return .success(.resume(id: id))
            }
        case "have":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            guard case .success(let next) = number("next", in: 0...Int64(SuperDropPaths.maxEntries)) else { return .failure(failure(number("next", in: 0...1))) }
            guard case .success(let at) = number("at", in: 0...SuperDropOffer.maxSize) else { return .failure(failure(number("at", in: 0...1))) }
            return .success(.have(id: id, next: Int(next), at: at))
        case "change":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            guard let raw = object["files"] else { return .failure(.missing("files")) }
            guard let list = raw as? [Any], list.count <= listPartEntries else { return .failure(.invalid("files")) }
            var files: [SuperDropSizeChange] = []
            for element in list {
                guard let item = element as? [String: Any], let rawIndex = item["i"], let index = SuperDropJSON.integer(rawIndex),
                    (0...Int64(SuperDropPaths.maxEntries)).contains(index), let rawSize = item["s"], let size = SuperDropJSON.integer(rawSize),
                    (0...SuperDropOffer.maxSize).contains(size)
                else { return .failure(.invalid("files")) }
                files.append(SuperDropSizeChange(index: Int(index), size: size))
            }
            return .success(.change(id: id, files: files))
        case "go":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            var skip: [SuperDropSkip] = []
            if let raw = object["skip"] {
                guard let list = raw as? [Any], list.count <= listPartEntries else { return .failure(.invalid("skip")) }
                for element in list {
                    guard let item = element as? [String: Any], let rawIndex = item["i"], let index = SuperDropJSON.integer(rawIndex),
                        (0...Int64(SuperDropPaths.maxEntries)).contains(index), let word = item["reason"] as? String,
                        let reason = SuperDropDeclineReason(rawValue: word), reason == .space || reason == .size
                    else { return .failure(.invalid("skip")) }
                    var max: Int64?
                    if reason == .size, let rawMax = item["max"], let value = SuperDropJSON.integer(rawMax), (0...SuperDropOffer.maxSize).contains(value) { max = value }
                    skip.append(SuperDropSkip(index: Int(index), reason: reason, max: max))
                }
            }
            return .success(.go(id: id, skip: skip, tok: token()))
        case "pair":
            guard case .success(let commit) = string("commit", maxBytes: 64), SuperDropHex.isLower(commit, length: 64) else { return .failure(.invalid("commit")) }
            var alone = false
            if let flag = object["alone"] {
                guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return .failure(.invalid("alone")) }
                alone = number.boolValue
            }
            return .success(.pair(commit: commit, alone: alone))
        case "pairnonce", "pairopen":
            guard case .success(let nonce) = string("n", maxBytes: 64), SuperDropHex.isLower(nonce, length: 64) else { return .failure(.invalid("n")) }
            return .success(type == "pairnonce" ? .pairNonce(nonce: nonce) : .pairOpen(nonce: nonce))
        case "pairmatch":
            guard let flag = object["ok"] else { return .failure(.missing("ok")) }
            guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return .failure(.invalid("ok")) }
            return .success(.pairMatch(ok: number.boolValue))
        case "pairwant":
            return .success(.pairWant)
        case "near":
            return decodeNear(object, size: json.count)
        case "cancel":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id):
                // an unknown reason is read as no reason: a later app may have more of them
                let reason = (object["reason"] as? String).flatMap { SuperDropCancelReason(rawValue: $0) }
                return .success(.cancel(id: id, reason: reason))
            }
        case "decline":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id):
                // an unknown reason is read as no reason: a later app may have more of them
                let reason = (object["reason"] as? String).flatMap { SuperDropDeclineReason(rawValue: $0) }
                var max: Int64?
                if reason == .size, let raw = object["max"], let value = SuperDropJSON.integer(raw), (0...SuperDropOffer.maxSize).contains(value) { max = value }
                var wait: Int?
                if reason == .busy, let raw = object["wait"], let value = SuperDropJSON.integer(raw), (1...86_400).contains(value) { wait = Int(value) }
                return .success(.decline(id: id, reason: reason, max: max, wait: wait))
            }
        case "error":
            switch string("code", maxBytes: 32) {
            case .failure(let error): return .failure(error)
            case .success(let code):
                let id = (object["id"] as? String).flatMap { SuperDropHex.isLower($0, length: 32) ? $0 : nil }
                let index = object["index"].flatMap { SuperDropJSON.integer($0) }.flatMap { (0...Int64(SuperDropPaths.maxEntries)).contains($0) ? Int($0) : nil }
                return .success(.error(code: code, id: id, index: index))
            }
        default:
            return .failure(.unknownType(String(type.prefix(32))))
        }
    }

    private static func decodeOffer(
        _ object: [String: Any], id: Result<String, SuperDropMessageError>,
        number: (String, ClosedRange<Int64>, [String: Any]?) -> Result<Int64, SuperDropMessageError>
    ) -> Result<SuperDropMessage, SuperDropMessageError> {
        guard case .success(let id) = id else { return .failure(failure(id)) }
        let cap = Int64(SuperDropPaths.maxEntries)
        guard case .success(let count) = number("count", 0...cap, nil) else { return .failure(failure(number("count", 0...cap, nil))) }
        guard case .success(let folders) = number("folders", 0...cap, nil) else { return .failure(failure(number("folders", 0...cap, nil))) }
        guard case .success(let size) = number("size", 0...SuperDropOffer.maxSize, nil) else { return .failure(failure(number("size", 0...SuperDropOffer.maxSize, nil))) }
        guard case .success(let top) = number("top", 1...cap, nil) else { return .failure(failure(number("top", 1...cap, nil))) }
        guard count + folders <= cap, top <= count + folders else { return .failure(.invalid("count")) }
        guard let rawItems = object["items"] else { return .failure(.missing("items")) }
        guard let list = rawItems as? [Any], list.count == min(Int(top), SuperDropOffer.maxItems) else { return .failure(.invalid("items")) }
        var items: [SuperDropOfferItem] = []
        for element in list {
            guard let item = element as? [String: Any], let name = item["name"] as? String, !(item["name"] is NSNumber), !name.isEmpty,
                name.utf8.count <= SuperDropOffer.maxNameBytes
            else { return .failure(.invalid("items")) }
            var folder = false
            if let flag = item["folder"] {
                guard let number = flag as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return .failure(.invalid("items")) }
                folder = number.boolValue
            }
            items.append(SuperDropOfferItem(name: name, isFolder: folder))
        }
        var links = 0
        if let raw = object["links"] {
            guard let value = SuperDropJSON.integer(raw), (0...cap).contains(value) else { return .failure(.invalid("links")) }
            links = Int(value)
        }
        var kind = ""
        if let rawKind = object["kind"] {
            guard let text = rawKind as? String, !(rawKind is NSNumber), text.utf8.count <= SuperDropOffer.maxKindBytes else { return .failure(.invalid("kind")) }
            kind = text
        }
        var largest: Int64 = 0
        if let raw = object["largest"] {
            guard let value = SuperDropJSON.integer(raw), (0...SuperDropOffer.maxSize).contains(value) else { return .failure(.invalid("largest")) }
            largest = value
        }
        var ticket = ""
        if let raw = object["tkt"] as? String, raw.count == 32, raw.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) { ticket = raw }  // anything else is no ticket
        return .success(
            .offer(SuperDropOffer(id: id, count: Int(count), folders: Int(folders), size: size, top: Int(top), items: items, links: links, largest: largest, kind: kind, ticket: ticket)))
    }

    /// The `names` member of `saved`, read leniently: a report that is not well formed is no report (the transfer is saved either way, §9.8).
    private static func decodeNames(_ raw: Any?) -> SuperDropNamesReport? {
        guard let object = raw as? [String: Any], let rawCount = object["n"], let count = SuperDropJSON.integer(rawCount),
            (1...Int64(SuperDropPaths.maxEntries)).contains(count)
        else { return nil }
        var changes: [SuperDropNameChange] = []
        for element in (object["list"] as? [Any] ?? []).prefix(SuperDropList.maxReported) {
            guard let item = element as? [String: Any], let from = item["from"] as? String, let to = item["to"] as? String,
                from.utf8.count <= SuperDropPaths.maxPathBytes, to.utf8.count <= SuperDropPaths.maxPathBytes
            else { continue }
            changes.append(SuperDropNameChange(from: from, to: to))
        }
        return SuperDropNamesReport(count: Int(count), changes: changes)
    }

    private static func failure<T>(_ result: Result<T, SuperDropMessageError>) -> SuperDropMessageError {
        if case .failure(let error) = result { return error }
        return .notJSON
    }

    // MARK: writing

    /// The JSON text of a message, keys in the order the rule book shows them (a reader must not depend on it; the sample file does).
    /// `resume`: add the `resume:1` hello member (§13.2) — a hello is the only message it changes.
    /// `lines`: with `resume`, add the `lines:N` hello member (NB8, §15.1); 0 adds none.
    public static func encode(_ message: SuperDropMessage, resume: Bool = false, pair: Bool = false, lines: Int = 0, signal: SuperDropHelloSignal? = nil) -> Data {
        var fields: [(String, String)] = []
        func text(_ value: String) -> String { SuperDropJSON.quote(value) }
        switch message {
        case .hello(let versions, let name, let os):
            // `resume: 1` (NB6, §13.2): this computer speaks the resume section
            fields = [("t", text("hello")), ("v", "[" + versions.map(String.init).joined(separator: ",") + "]"), ("name", text(name)), ("os", text(os))]
            if let av = SuperDropVersions.appVersion { fields.append(("av", text(av))) }  // NB12 (§19.4)
            if SuperDropVersions.oldest > 1 { fields.append(("vmin", String(SuperDropVersions.oldest))) }
            if resume { fields.append(("resume", "1")) }
            if pair { fields.append(("pair", "1")) }  // NB7 (§14.2): this computer speaks the pairing section
            if lines > 1 { fields.append(("lines", String(min(4, lines)))) }  // NB8 (§15.1): this computer takes up to N lines for one transfer
            if let signal {  // NB13 (§20.3.5, §20.4)
                if signal.signalLine { fields.append(("sig", "1")) }
                if let key = signal.key, key.count == 32 { fields.append(("sk", text(SuperDropSignal.hex(key)))) }
                if let epoch = signal.epoch, signal.tokens.count == 2 {
                    fields.append(("be", String(epoch)))
                    fields.append(("bt", "[" + signal.tokens.map(text).joined(separator: ",") + "]"))
                }
            }
        case .offer(let offer):
            let items = offer.items.map { item in
                "{\"name\":\(text(item.name))" + (item.isFolder ? ",\"folder\":true}" : "}")
            }
            fields = [
                ("t", text("offer")), ("id", text(offer.id)), ("count", String(offer.count)), ("folders", String(offer.folders)),
                ("size", String(offer.size)), ("top", String(offer.top)), ("items", "[" + items.joined(separator: ",") + "]"),
            ]
            if offer.links > 0 { fields.append(("links", String(offer.links))) }
            if offer.largest > 0 { fields.append(("largest", String(offer.largest))) }
            if !offer.kind.isEmpty { fields.append(("kind", text(offer.kind))) }
            if !offer.ticket.isEmpty { fields.append(("tkt", text(offer.ticket))) }
        case .list(let id, let part, let entries, let last):
            let rows = entries.map { entry in
                let mac = entry.mac.map { ",\"m\":" + SuperDropMacCodec.json($0) } ?? ""
                if let link = entry.link { return "{\"p\":\(text(entry.path)),\"l\":\(text(link))\(mac)}" }
                return entry.isFolder ? "{\"p\":\(text(entry.path)),\"d\":true\(mac)}" : "{\"p\":\(text(entry.path)),\"s\":\(entry.size)\(mac)}"
            }
            fields = [("t", text("list")), ("id", text(id)), ("part", String(part)), ("entries", "[" + rows.joined(separator: ",") + "]")]
            if last { fields.append(("last", "true")) }
        case .accept(let id, let tok):
            fields = [("t", text("accept")), ("id", text(id))]
            if let tok { fields.append(("tok", text(tok))) }
        case .join(let id, let tok): fields = [("t", text("join")), ("id", text(id)), ("tok", text(tok))]
        case .joined(let id): fields = [("t", text("joined")), ("id", text(id))]
        case .decline(let id, let reason, let max, let wait):
            fields = [("t", text("decline")), ("id", text(id))]
            if let reason { fields.append(("reason", text(reason.rawValue))) }
            if reason == .size, let max { fields.append(("max", String(max))) }
            if reason == .busy, let wait { fields.append(("wait", String(wait))) }
        case .cancel(let id, let reason):
            fields = [("t", text("cancel")), ("id", text(id))]
            if let reason { fields.append(("reason", text(reason.rawValue))) }
        case .file(let id, let index, let at):
            fields = [("t", text("file")), ("id", text(id)), ("i", String(index))]
            if at > 0 { fields.append(("at", String(at))) }
        case .fileEnd(let id, let index, let sha256):
            fields = [("t", text("fileend")), ("id", text(id)), ("i", String(index)), ("sha256", text(sha256))]
        case .done(let id): fields = [("t", text("done")), ("id", text(id))]
        case .saved(let id, let names):
            fields = [("t", text("saved")), ("id", text(id))]
            if let names, names.count > 0 {
                // the frame holds 64 KiB: the list stops before it would not fit (the count still says how many there were)
                var rows: [String] = []
                var bytes = 0
                for change in names.changes.prefix(SuperDropList.maxReported) {
                    let row = "{\"from\":\(text(change.from)),\"to\":\(text(change.to))}"
                    if bytes + row.utf8.count > reportBytes { break }
                    bytes += row.utf8.count + 1
                    rows.append(row)
                }
                fields.append(("names", "{\"n\":\(names.count),\"list\":[" + rows.joined(separator: ",") + "]}"))
            }
        case .error(let code, let id, let index):
            fields = [("t", text("error")), ("code", text(code))]
            if let id { fields.append(("id", text(id))) }
            if let index { fields.append(("index", String(index))) }
        case .ping: fields = [("t", text("ping"))]
        case .resume(let id): fields = [("t", text("resume")), ("id", text(id))]
        case .have(let id, let next, let at): fields = [("t", text("have")), ("id", text(id)), ("next", String(next)), ("at", String(at))]
        case .change(let id, let files):
            fields = [("t", text("change")), ("id", text(id)), ("files", "[" + files.map { "{\"i\":\($0.index),\"s\":\($0.size)}" }.joined(separator: ",") + "]")]
        case .go(let id, let skip, let tok):
            fields = [("t", text("go")), ("id", text(id))]
            if let tok { fields.append(("tok", text(tok))) }
            if !skip.isEmpty {
                let rows = skip.map { item in
                    "{\"i\":\(item.index),\"reason\":\(text(item.reason.rawValue))" + (item.reason == .size ? item.max.map { ",\"max\":\($0)" } ?? "" : "") + "}"
                }
                fields.append(("skip", "[" + rows.joined(separator: ",") + "]"))
            }
        case .pair(let commit, let alone):
            fields = [("t", text("pair")), ("commit", text(commit))]
            if alone { fields.append(("alone", "true")) }
        case .pairNonce(let nonce): fields = [("t", text("pairnonce")), ("n", text(nonce))]
        case .pairOpen(let nonce): fields = [("t", text("pairopen")), ("n", text(nonce))]
        case .pairMatch(let ok): fields = [("t", text("pairmatch")), ("ok", ok ? "true" : "false")]
        case .pairWant: fields = [("t", text("pairwant"))]
        case .near(let epoch, let entries):
            let rows = entries.map { "{\"id\":\(text($0.id)),\"d\":\(String(format: "%.1f", $0.metres)),\"n\":\($0.samples)}" }
            fields = [("t", text("near")), ("e", String(epoch)), ("l", "[" + rows.joined(separator: ",") + "]")]
        }
        return Data(("{" + fields.map { "\(SuperDropJSON.quote($0.0)):\($0.1)" }.joined(separator: ",") + "}").utf8)
    }

    public static func frame(_ message: SuperDropMessage) -> Data { SuperDropFrame.control(encode(message)).encoded() }
}

public enum SuperDropJSON {
    /// Does any object in the text (already known to be valid JSON) have the same member name twice? Names are compared after their escapes
    /// are read (`"\u0074"` is `t`). Every object is looked at, the entries of a `list` and the items of an `offer` included: readers disagree
    /// about which of two equal members wins, and a path or a size is not a thing to be ambiguous about.
    public static func hasDuplicateMember(_ json: Data) -> Bool {
        let bytes = [UInt8](json)
        // one set per open container; an array's stays empty (a string in an array is never followed by a colon)
        var stack: [Set<String>] = []
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "["): stack.append([])
            case UInt8(ascii: "}"), UInt8(ascii: "]"): if !stack.isEmpty { stack.removeLast() }
            case UInt8(ascii: "\""):
                var j = i + 1
                var escaped = false
                while j < bytes.count, bytes[j] != UInt8(ascii: "\"") {
                    if bytes[j] == UInt8(ascii: "\\") {
                        escaped = true
                        j += 2
                    } else {
                        j += 1
                    }
                }
                guard j < bytes.count else { return false }
                var k = j + 1
                while k < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[k]) { k += 1 }
                if k < bytes.count, bytes[k] == UInt8(ascii: ":"), !stack.isEmpty {
                    let name: String
                    if escaped {
                        let literal = Data(bytes[i...j])
                        guard let wrapped = try? JSONSerialization.jsonObject(with: Data("[".utf8) + literal + Data("]".utf8)) as? [String],
                            let first = wrapped.first
                        else { return false }
                        name = first
                    } else {
                        name = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)  // no escape: the bytes are the name (the cheap, usual case)
                    }
                    if !stack[stack.count - 1].insert(name).inserted { return true }
                }
                i = j
            default: break
            }
            i += 1
        }
        return false
    }

    /// A JSON string literal: `"` and `\` and the control characters escaped, everything else as UTF-8.
    public static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    /// A JSON number that is a whole number, as an `Int64` (not a boolean, not 1.5; 3.0 is read as 3 as every JSON reader does).
    static func integer(_ value: Any) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) <= 9_007_199_254_740_992 else { return nil }
        return number.int64Value
    }
}

public enum SuperDropHex {
    public static func encode(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    public static func decode(_ text: String) -> [UInt8]? {
        guard text.utf8.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var iterator = text.utf8.makeIterator()
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: c - 0x30
            case 0x61...0x66: c - 0x61 + 10
            case 0x41...0x46: c - 0x41 + 10
            default: nil
            }
        }
        while let high = iterator.next(), let low = iterator.next() {
            guard let h = nibble(high), let l = nibble(low) else { return nil }
            out.append(h << 4 | l)
        }
        return out
    }

    /// Exactly `length` digits of `0-9a-f` (lower case only: every app writes and compares the same text).
    public static func isLower(_ text: String, length: Int) -> Bool {
        text.utf8.count == length && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}
