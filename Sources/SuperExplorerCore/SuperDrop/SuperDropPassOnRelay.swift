import Foundation

// NB16 (rule book §23.7–§23.9): what a computer that passes envelopes on may decide, and what it remembers while it does. A relay reads only the outer header;
// it never opens a sealed part it is not addressed to, and everything it keeps is bounded and expires.

/// The limits of §23.7, in one place.
public enum SuperDropPassOnLimits {
    /// The duplicate-check set: at most this many message numbers, each kept this long (the envelope itself lives 30 s).
    public static let seenCapacity = 512
    public static let seenSeconds = 60.0
    /// A computer passes on at most this many envelopes in a minute for one recipient token, and this many in all.
    public static let perRecipientPerMinute = 6
    public static let totalPerMinute = 30
    /// The same for what a computer ORIGINATES (its own sends), so a loop in the app cannot flood the air.
    public static let ownPerMinute = 12
    /// At most this many short connections are open at once for passing on.
    public static let concurrentPasses = 3
    /// The receiver's replay set: numbers it has opened, each kept this long (longer than the envelope's life plus skew).
    public static let replayCapacity = 256
    public static let replaySeconds = 120.0
    /// The one-time ticket's life and the most that wait at once.
    public static let ticketSeconds = 120.0
    public static let ticketCapacity = 16
}

/// What a relay does with an envelope it hears.
public enum SuperDropPassOnDecision: Equatable, Sendable {
    /// It is for this computer: open it (the caller then runs the admitter).
    case open
    /// Pass it on to the computers within reach, with one hop fewer.
    case pass(SuperDropPassOnEnvelope)
    /// Do nothing, and say why in the counts.
    case drop(SuperDropPassOnDrop)
}

public enum SuperDropPassOnDrop: String, Equatable, Sendable, CaseIterable {
    case malformed, expired, duplicate, noHopsLeft, rateLimited, switchedOff, nobody, noOneToPassTo
}

/// A bounded set of recent message numbers with an expiry: the duplicate check of a relay and the replay check of a receiver.
public struct SuperDropPassOnNumbers: Sendable {
    private var entries: [(number: String, at: Date)] = []
    public let capacity: Int
    public let seconds: Double

    public init(capacity: Int, seconds: Double) {
        self.capacity = capacity
        self.seconds = seconds
    }

    public var count: Int { entries.count }

    private mutating func expire(now: Date) { entries.removeAll { now.timeIntervalSince($0.at) > seconds || $0.at.timeIntervalSince(now) > seconds } }

    public func contains(_ number: [UInt8], now: Date) -> Bool {
        let key = SuperDropSignal.hex(number)
        return entries.contains { $0.number == key && abs(now.timeIntervalSince($0.at)) <= seconds }
    }

    /// `true` when the number is new (and is now kept); `false` for one already seen. The oldest goes first when full.
    public mutating func insert(_ number: [UInt8], now: Date) -> Bool {
        expire(now: now)
        let key = SuperDropSignal.hex(number)
        if entries.contains(where: { $0.number == key }) { return false }
        entries.append((key, now))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        return true
    }
}

/// A sliding one-minute count, per key and in all.
public struct SuperDropPassOnRate: Sendable {
    private var hits: [(key: String, at: Date)] = []
    public let perKey: Int
    public let total: Int

    public init(perKey: Int = SuperDropPassOnLimits.perRecipientPerMinute, total: Int = SuperDropPassOnLimits.totalPerMinute) {
        self.perKey = perKey
        self.total = total
    }

    private mutating func expire(now: Date) { hits.removeAll { now.timeIntervalSince($0.at) >= 60 } }

    /// Count one pass for `key` unless a limit is reached; a refused one is not counted.
    public mutating func allow(key: String, now: Date) -> Bool {
        expire(now: now)
        guard hits.count < total, hits.filter({ $0.key == key }).count < perKey else { return false }
        hits.append((key, now))
        return true
    }

    public func used(now: Date) -> Int { hits.filter { now.timeIntervalSince($0.at) < 60 }.count }
}

/// What the relay engine keeps (§23.7). Pure: the clock, the computer's current tokens and its switches are handed in, never read.
public struct SuperDropPassOnRelay: Sendable {
    public struct Counts: Equatable, Sendable {
        public var heard = 0
        public var passed = 0
        public var opened = 0
        public var dropped: [String: Int] = [:]
    }

    public var seen = SuperDropPassOnNumbers(capacity: SuperDropPassOnLimits.seenCapacity, seconds: SuperDropPassOnLimits.seenSeconds)
    public var rate = SuperDropPassOnRate()
    public private(set) var counts = Counts()

    public init() {}

    private mutating func drop(_ why: SuperDropPassOnDrop) -> SuperDropPassOnDecision {
        counts.dropped[why.rawValue, default: 0] += 1
        return .drop(why)
    }

    /// The decision for one envelope heard (§23.7). Order: bytes, time, duplicate, is it mine, hops, switches, rate. Only the outer header is read.
    /// - `myTokens`: the 12-byte tokens this computer advertises for the epochs it still answers to (hex), so the envelope's recipient can be recognised.
    /// - `passesForOthers`: "Help pass signals on" (and a network that is not Nobody).
    public mutating func decide(
        _ bytes: [UInt8], now: Date, myTokens: Set<String>, passesForOthers: Bool, nobodyHere: Bool = false, anyoneToPassTo: Bool = true
    ) -> SuperDropPassOnDecision {
        counts.heard += 1
        guard case .success(let envelope) = SuperDropPassOnEnvelope.parse(bytes) else { return drop(.malformed) }
        let h = envelope.header
        let t = now.timeIntervalSince1970
        // The outer expiry is the relay's own check: never past, and never further ahead than the life plus the skew.
        if t > Double(h.expiry) || Double(h.expiry) - t > Double(SuperDropPassOn.lifetime + SuperDropPassOn.skew) { return drop(.expired) }
        // A duplicate is dropped whether it is for this computer or not: the same number twice means the second is an echo of the first.
        guard seen.insert(h.number, now: now) else { return drop(.duplicate) }
        if myTokens.contains(SuperDropSignal.hex(h.recipient)) {
            counts.opened += 1
            return .open
        }
        guard passesForOthers else { return drop(.switchedOff) }
        guard !nobodyHere else { return drop(.nobody) }
        guard let next = envelope.passed() else { return drop(.noHopsLeft) }
        guard anyoneToPassTo else { return drop(.noOneToPassTo) }
        guard rate.allow(key: SuperDropSignal.hex(h.recipient), now: now) else { return drop(.rateLimited) }
        counts.passed += 1
        return .pass(next)
    }
}

/// The one-time ticket of §23.8: made by the receiver of a passed-on question when it accepts, presented by the sender on the TLS line so the same question is not asked twice.
public struct SuperDropPassOnTickets: Sendable {
    struct Entry: Sendable {
        var ticket: [UInt8]
        var sender: SuperDropID
        var digest: [UInt8]
        var made: Date
    }
    private var entries: [Entry] = []

    public init() {}
    public var count: Int { entries.count }

    private mutating func expire(now: Date) { entries.removeAll { now.timeIntervalSince($0.made) > SuperDropPassOnLimits.ticketSeconds } }

    /// Remember a new ticket for `sender`, bound to the digest of what was asked (so it opens that question and no other).
    public mutating func make(sender: SuperDropID, digest: [UInt8], now: Date, random: [UInt8]) -> [UInt8]? {
        guard random.count == 16 else { return nil }
        expire(now: now)
        entries.append(Entry(ticket: random, sender: sender, digest: digest, made: now))
        if entries.count > SuperDropPassOnLimits.ticketCapacity { entries.removeFirst(entries.count - SuperDropPassOnLimits.ticketCapacity) }
        return random
    }

    /// Spend a ticket: `true` once, for the same sender and the same digest, within its life. Every other try is `false` and a wrong try spends nothing.
    public mutating func spend(_ ticket: [UInt8], sender: SuperDropID, digest: [UInt8], now: Date) -> Bool {
        expire(now: now)
        guard let index = entries.firstIndex(where: { $0.ticket == ticket }) else { return false }
        guard entries[index].sender == sender, entries[index].digest == digest else { return false }
        entries.remove(at: index)
        return true
    }
}

/// §23.8 "network first": how a send to a computer that is not near is routed.
public enum SuperDropPassOnRoute: Equatable, Sendable {
    /// The ordinary NB2 line: the computer is on the map by the network, or was typed (NB12).
    case network
    /// A sealed question over Bluetooth, to the computer's token.
    case passOn(token: [UInt8], steps: Int)
    /// Nothing reaches it.
    case unreachable

    public static func choose(onNetwork: Bool, passedOn: (token: [UInt8], steps: Int)?, haveKey: Bool, helpAllowed: Bool) -> SuperDropPassOnRoute {
        if onNetwork { return .network }
        if helpAllowed, haveKey, let passedOn { return .passOn(token: passedOn.token, steps: passedOn.steps) }
        return .unreachable
    }
}
