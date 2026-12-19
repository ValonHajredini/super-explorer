import Foundation

/// A computer on the map (NB1): what its hello said, plus the slot the map gave it.
public struct SuperDropPeer: Equatable, Sendable, Identifiable {
    public var hello: SuperDropHello
    /// The place on the map (`SuperDropMapSlots`), kept for the session.
    public var slot: Int
    public var id: SuperDropID { hello.id }
}

/// What a change to the peer book was (for the test state and the log).
public enum SuperDropPeerChange: Equatable, Sendable {
    case added(SuperDropID)
    case updated(SuperDropID)
    case removed(SuperDropID)
    case unchanged
}

/// Where computers sit on the map (NB1, rule book §5). Me in the middle; the first ring has 8 places, the second 16, then 24 …
/// A computer that appears takes the **next free place in order** and keeps it until the app is closed — it never moves when others come
/// or go (a place of a computer that left is free again and is the next one given out). Placing is the same for every app that draws a map.
public enum SuperDropMapSlots {
    public static let ringCapacities = [8, 16, 24]

    /// Ring index (0 = first) and index inside the ring for a slot number.
    public static func position(of slot: Int) -> (ring: Int, index: Int, count: Int) {
        var rest = slot
        var ring = 0
        while true {
            let count = capacity(ofRing: ring)
            if rest < count { return (ring, rest, count) }
            rest -= count
            ring += 1
        }
    }

    public static func capacity(ofRing ring: Int) -> Int { 8 * (ring + 1) }

    /// The lowest slot number not in `taken`.
    public static func nextFree(taken: Set<Int>) -> Int {
        var slot = 0
        while taken.contains(slot) { slot += 1 }
        return slot
    }

    /// The angle of a slot, in turns clockwise from the top (0…1). The first computer is at the upper right; the places of one ring
    /// go round in steps of 1/count, and every second ring is turned half a step so places of two rings never sit on one spoke.
    public static func angle(of slot: Int) -> Double {
        let p = position(of: slot)
        let step = 1.0 / Double(p.count)
        let turn = (Double(p.index) + (p.ring % 2 == 1 ? 0.5 : 0.0)) * step + 0.125 * (p.ring == 0 ? 1 : 0)
        return turn.truncatingRemainder(dividingBy: 1)
    }
}

/// The computers found on the network, by ID (NB1). A value type: the service feeds it and publishes the answer.
public struct SuperDropPeerBook: Equatable, Sendable {
    /// The most computers one map holds (rule book §5): anybody on the network can announce thousands of services, and a map of
    /// thousands would be a flood, not a map. The ones past it wait, unseen, until a place is free (the transport offers every
    /// computer again on each change).
    public static let maxPeers = 100

    public private(set) var peers: [SuperDropID: SuperDropPeer] = [:]
    /// The computer that is me: never in the book.
    public let me: SuperDropID

    public init(me: SuperDropID) { self.me = me }

    /// The peers in the order they appeared (their slots), for drawing and for the test state.
    public var ordered: [SuperDropPeer] { peers.values.sorted { $0.slot < $1.slot } }

    /// A computer announced (or announced again). Me is ignored. A known one keeps its slot; a changed name / system / model is an update.
    @discardableResult
    public mutating func upsert(_ hello: SuperDropHello) -> SuperDropPeerChange {
        guard hello.id != me else { return .unchanged }
        if var known = peers[hello.id] {
            guard known.hello != hello else { return .unchanged }
            known.hello = hello
            peers[hello.id] = known
            return .updated(hello.id)
        }
        guard peers.count < Self.maxPeers else { return .unchanged }
        let slot = SuperDropMapSlots.nextFree(taken: Set(peers.values.map(\.slot)))
        peers[hello.id] = SuperDropPeer(hello: hello, slot: slot)
        return .added(hello.id)
    }

    /// A computer's service went away.
    @discardableResult
    public mutating func remove(_ id: SuperDropID) -> SuperDropPeerChange {
        peers.removeValue(forKey: id) == nil ? .unchanged : .removed(id)
    }
}

/// The key is kept together with the hardware it was made on. A disk image / a cloned disk that starts on another machine has the same
/// key file but another hardware ID: that is a clone, and a clone must not share an ID with the original — so it makes a new key.
public enum SuperDropCloneRule {
    public enum Verdict: Equatable, Sendable {
        /// Nothing stored: make a key.
        case makeNew
        /// Same machine: keep.
        case keep
        /// Stored for other hardware: make a new key (the old one is left to its machine).
        case cloned
    }

    /// `storedHardware` is what was saved with the key (nil when there is no key); `currentHardware` the machine's own ID now
    /// (nil when it cannot be read: the key is kept — losing an ID for a read error would be worse than a shared one).
    public static func verdict(hasKey: Bool, storedHardware: String?, currentHardware: String?) -> Verdict {
        guard hasKey else { return .makeNew }
        guard let current = currentHardware, !current.isEmpty else { return .keep }
        guard let stored = storedHardware, !stored.isEmpty else { return .keep }
        return asciiLowercased(stored) == asciiLowercased(current) ? .keep : .cloned
    }
}

extension BrowserState {
    /// The Super Drop map in this pane goes away and the pane shows the folder it names as a list (what a navigation in a map that is
    /// alone in its tab does).
    public mutating func leaveSuperDrop(_ id: PaneID) {
        mutatePane(id) { pane in
            guard pane.isSuperDrop else { return }
            pane.viewMode = "list"
        }
    }
}
