import Foundation

// NB16 (rule book §23.9–§23.10): the small "who is near" message the computers that keep Bluetooth watch pass on, and what a computer makes of it.
// Only rotating tokens and distances travel in it: never a name, never a key, never an ID.

public enum SuperDropWhoIsNear {
    public static let version: UInt8 = 1
    public static let type: UInt8 = 3
    /// At most this many entries in one message (header 15 bytes + 27 per entry: 663 bytes at most).
    public static let maxEntries = 24
    public static let entryBytes = 27
    public static let headerBytes = 15
    /// §23.10: an entry that came through this many computers is not passed on again (steps = age + 1, at most `SuperDropPassOn.maxSteps`).
    public static let maxAge = SuperDropPassOn.maxSteps - 1
    /// A computer sends its message this often while it keeps watch, and a far computer's entry lives this long after it was last heard.
    public static let sendSeconds = 15.0
    public static let entrySeconds = 60.0
    /// The most far computers a computer keeps entries for (a building has few; a hostile flood is cut here).
    public static let farCapacity = 64
    /// A distance is a count of decimetres in 16 bits (6,553 m at most), never below 0.1 m.
    public static let maxDecimetres = 65535

    public struct Entry: Equatable, Sendable {
        /// The two computers the distance is between, as the 12-byte tokens they advertise.
        public var a: [UInt8]
        public var b: [UInt8]
        public var decimetres: UInt16
        /// 0 = measured by the sender of the message; each pass adds one.
        public var age: UInt8
        public init(a: [UInt8], b: [UInt8], decimetres: UInt16, age: UInt8) {
            self.a = a
            self.b = b
            self.decimetres = decimetres
            self.age = age
        }
        public var metres: Double { Double(decimetres) / 10 }
        public var steps: Int { Int(age) + 1 }
    }

    public struct Message: Equatable, Sendable {
        public var from: [UInt8]
        public var entries: [Entry]
        public init(from: [UInt8], entries: [Entry]) {
            self.from = from
            self.entries = entries
        }
    }

    public static func decimetres(metres: Double) -> UInt16 { UInt16(min(Double(maxDecimetres), max(1, (metres * 10).rounded()))) }

    public static func encode(_ message: Message) -> [UInt8]? {
        guard message.from.count == SuperDropPassOn.tokenBytes, message.entries.count <= maxEntries else { return nil }
        var out: [UInt8] = [version, type] + message.from + [UInt8(message.entries.count)]
        for e in message.entries {
            guard e.a.count == SuperDropPassOn.tokenBytes, e.b.count == SuperDropPassOn.tokenBytes, Int(e.age) <= maxAge else { return nil }
            out += e.a + e.b + SuperDropPassOnBytes.u16(e.decimetres) + [e.age]
        }
        return out
    }

    public static func parse(_ bytes: [UInt8]) -> Message? {
        var r = SuperDropPassOnBytes.Reader(bytes)
        guard r.u8() == version, r.u8() == type, let from = r.take(SuperDropPassOn.tokenBytes), let count = r.u8(), Int(count) <= maxEntries else { return nil }
        var entries: [Entry] = []
        for _ in 0..<Int(count) {
            guard let a = r.take(SuperDropPassOn.tokenBytes), let b = r.take(SuperDropPassOn.tokenBytes), let d = r.u16(), let age = r.u8(), Int(age) <= maxAge else { return nil }
            entries.append(Entry(a: a, b: b, decimetres: d, age: age))
        }
        guard r.remaining == 0 else { return nil }
        return Message(from: from, entries: entries)
    }

    /// What to say next: the sender's own measurements (age 0, `me` first) and what it heard that may still travel (age + 1), newest first, cut at `maxEntries`.
    /// An entry already about `me` or naming `me` twice is not repeated; the same pair keeps its nearest age.
    public static func compose(me: [UInt8], measured: [(token: [UInt8], metres: Double)], learned: [Entry]) -> Message {
        var entries: [Entry] = measured.map { Entry(a: me, b: $0.token, decimetres: decimetres(metres: $0.metres), age: 0) }
        var seen = Set(entries.map { pairKey($0.a, $0.b) })
        for e in learned.sorted(by: { $0.age < $1.age }) where Int(e.age) + 1 <= maxAge {
            let key = pairKey(e.a, e.b)
            if e.a == me || e.b == me || seen.contains(key) { continue }
            seen.insert(key)
            entries.append(Entry(a: e.a, b: e.b, decimetres: e.decimetres, age: e.age + 1))
        }
        return Message(from: me, entries: Array(entries.prefix(maxEntries)))
    }

    static func pairKey(_ a: [UInt8], _ b: [UInt8]) -> String {
        let x = SuperDropSignal.hex(a), y = SuperDropSignal.hex(b)
        return x < y ? x + y : y + x
    }
}

/// What a computer knows of computers it does not hear itself (§23.10): the entries of "who is near" messages, each with the time it was heard.
/// Pure; the app feeds it messages and asks for the far computers.
public struct SuperDropFarBook: Sendable {
    public struct Far: Equatable, Sendable {
        /// The far computer's token (hex of the 12 bytes) and the relay that told of it (hex), the distance between them in metres and the steps it travelled.
        public var token: String
        public var relay: String
        public var metres: Double
        public var steps: Int
        public var heardAt: Date
    }

    public private(set) var entries: [String: [SuperDropWhoIsNear.Entry]] = [:]   // by the sender of the message (hex)
    private var times: [String: Date] = [:]
    /// Messages this computer refused (malformed or a flood), counted.
    public private(set) var refused = 0

    public init() {}

    /// Keep the newest message of each sender (it replaces the one before), at most `farCapacity` senders (the oldest go).
    public mutating func add(_ bytes: [UInt8], now: Date) {
        guard let message = SuperDropWhoIsNear.parse(bytes) else {
            refused += 1
            return
        }
        let key = SuperDropSignal.hex(message.from)
        entries[key] = message.entries
        times[key] = now
        if entries.count > SuperDropWhoIsNear.farCapacity, let oldest = times.min(by: { $0.value < $1.value })?.key {
            entries[oldest] = nil
            times[oldest] = nil
        }
    }

    public mutating func expire(now: Date) {
        for (key, t) in times where now.timeIntervalSince(t) > SuperDropWhoIsNear.entrySeconds {
            entries[key] = nil
            times[key] = nil
        }
    }

    public mutating func forget(sender: String) {
        entries[sender] = nil
        times[sender] = nil
    }

    /// Every entry still alive as "sender → other token", one per (relay, far) with the lowest steps; `heard` are the tokens this computer hears itself (never "far").
    public func far(now: Date, heard: Set<String>, mine: Set<String>) -> [Far] {
        var best: [String: Far] = [:]
        for (sender, list) in entries {
            guard let t = times[sender], now.timeIntervalSince(t) <= SuperDropWhoIsNear.entrySeconds else { continue }
            for e in list {
                // Age 0: the sender measured (sender, b). Older: the distance is between a and b, told on by the sender.
                let a = SuperDropSignal.hex(e.a), b = SuperDropSignal.hex(e.b)
                for (relay, other) in [(a, b), (b, a)] where relay != other {
                    guard e.age > 0 || relay == sender, !mine.contains(other), !heard.contains(other), other != sender else { continue }
                    let f = Far(token: other, relay: relay, metres: e.metres, steps: e.steps, heardAt: t)
                    let k = other
                    if let old = best[k], (old.steps, old.metres) <= (f.steps, f.metres) { continue }
                    best[k] = f
                }
            }
        }
        return best.values.sorted { ($0.steps, $0.token) < ($1.steps, $1.token) }
    }

    /// The distances for the layout: every live entry as a pair of token texts with a metre length and a weight factor, 0.5 for each step after the first.
    /// `resolve` maps a token to the name the layout uses (a computer's ID text, or `"tok:<token>"` for one that is not drawn); `nil` leaves the entry out.
    public func edges(now: Date, resolve: (String) -> String?) -> [(a: String, b: String, metres: Double, factor: Double)] {
        var out: [String: (a: String, b: String, metres: Double, factor: Double)] = [:]
        for (sender, list) in entries {
            guard let t = times[sender], now.timeIntervalSince(t) <= SuperDropWhoIsNear.entrySeconds else { continue }
            for e in list {
                guard let a = resolve(SuperDropSignal.hex(e.a)), let b = resolve(SuperDropSignal.hex(e.b)), a != b else { continue }
                let factor = pow(0.5, Double(e.steps - 1))
                let key = a < b ? a + "|" + b : b + "|" + a
                if let old = out[key], old.factor >= factor { continue }
                out[key] = (a, b, e.metres, factor)
            }
        }
        return Array(out.values)
    }
}
