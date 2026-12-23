import Foundation

/// A computer on the map (NB1): what its hello said, plus the slot the map gave it.
public struct SuperDropPeer: Equatable, Sendable, Identifiable {
    public var hello: SuperDropHello
    /// The place on the map (`SuperDropMapSlots`), kept for the session.
    public var slot: Int
    /// NB10 (§17.3): where the person put it by hand, or `nil` (it sits at its slot).
    public var placement: SuperDropPlacement?
    /// NB10 (§17.5): `nil` = it announces now. A date = a computer the person trusts that stopped announcing: it stays on the map, grey, "last seen" then.
    public var lastSeen: Date?
    /// NB13 (§20.8): where the layout from Bluetooth distances puts it (nobody placed it by hand), or `nil` (it sits at its slot).
    public var layoutPlace: SuperDropPlacement?
    /// NB13 (§20.9.3): heard by Bluetooth, trusted, and not on this network's map: drawn dotted, "On another network", nothing can be sent.
    public var anotherNetwork = false
    /// NB16 (§23.9): a computer this one does not hear itself, passed on by another: the relay's name text (empty = "another computer") and the steps. `nil` = not that.
    public var reachedThrough: String?
    public var steps = 0
    /// The place the map draws it at, by what decides: the person's hand, else the layout, else `nil` (its slot).
    public var shownPlace: SuperDropPlacement? { placement ?? layoutPlace }
    public var id: SuperDropID { hello.id }
    /// Grey (§17.5): a trusted computer that is not announcing. NB16: one that another computer passes on is not grey while it is passed on (it keeps its `lastSeen` for when that ends).
    public var isOffline: Bool { lastSeen != nil && reachedThrough == nil }
    public init(hello: SuperDropHello, slot: Int, placement: SuperDropPlacement? = nil, lastSeen: Date? = nil) {
        self.hello = hello
        self.slot = slot
        self.placement = placement
        self.lastSeen = lastSeen
    }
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

    /// The angle of a slot, in turns clockwise from the top (0…1), **spread out**: the first computers sit on opposite sides of me and each
    /// next one goes into the biggest gap, so two computers are right and left of me, never next to each other (rule book §5).
    /// Inside a ring the places are `count` equal steps; the order they are given out in is the bit-reversal of the place number
    /// (van der Corput) over the places that exist — ring 0: right, left, below, above, then the four diagonals (lower right, upper left,
    /// lower left, upper right). The rings after the first are turned half a step so places of two rings never lie on one line from me.
    public static func angle(of slot: Int) -> Double {
        let p = position(of: slot)
        let step = 1.0 / Double(p.count)
        let place = Double(spreadPlace(index: p.index, count: p.count))
        let turn = (place + (p.ring % 2 == 1 ? 0.5 : 0.0)) * step + 0.25
        return turn.truncatingRemainder(dividingBy: 1)
    }

    /// Which of the `count` equally spaced places of a ring (0 = the place at its start, counted round the ring) the `index`-th computer of
    /// that ring takes: the `index`-th number of 0, 4, 2, 6, 1, 5, 3, 7 … (bit-reversal, skipping what is `count` or more).
    public static func spreadPlace(index: Int, count: Int) -> Int {
        var width = 1
        while (1 << width) < count { width += 1 }
        var found = 0
        for k in 0..<(1 << width) {
            var reversed = 0
            for bit in 0..<width where k & (1 << bit) != 0 { reversed |= 1 << (width - 1 - bit) }
            guard reversed < count else { continue }
            if found == index { return reversed }
            found += 1
        }
        return index % max(count, 1)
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
    /// NB10 (§17.3): the places the person chose, by ID. The service sets them from the arrangement store; a computer that appears takes its place at once.
    public var placements: [SuperDropID: SuperDropPlacement] = [:] {
        didSet { applyPlacements() }
    }

    public init(me: SuperDropID) { self.me = me }

    /// The peers in the order they appeared (their slots), for drawing and for the test state.
    public var ordered: [SuperDropPeer] { peers.values.sorted { ($0.slot, $0.id.string) < ($1.slot, $1.id.string) } }

    /// The slots computers sit at by themselves (a hand-placed computer gives its slot up).
    private func takenSlots(excluding id: SuperDropID? = nil) -> Set<Int> {
        Set(peers.values.filter { $0.placement == nil && $0.id != id }.map(\.slot))
    }

    /// The points of the hand-placed computers (§17.4: the slots near them are skipped).
    public func placedPoints(excluding id: SuperDropID? = nil, arrangement: SuperDropArrangement = SuperDropArrangement()) -> [SuperDropPoint] {
        peers.values.compactMap { $0.placement != nil && $0.id != id ? arrangement.point(of: $0.placement!) : nil }
    }

    private func freeSlot(excluding id: SuperDropID? = nil) -> Int {
        SuperDropArrangement().nextFreeSlot(taken: takenSlots(excluding: id), placed: placedPoints(excluding: id))
    }

    private mutating func applyPlacements() {
        for id in Array(peers.keys).sorted(by: { $0.string < $1.string }) {
            let wanted = placements[id]
            guard peers[id]?.placement != wanted else { continue }
            peers[id]?.placement = wanted
            if wanted == nil {
                let slot = freeSlot(excluding: id)
                peers[id]?.slot = slot
            }
        }
    }

    /// A computer announced (or announced again). Me is ignored. A known one keeps its slot; a changed name / system / model is an update, and so is
    /// coming back after being grey (§17.5).
    @discardableResult
    public mutating func upsert(_ hello: SuperDropHello) -> SuperDropPeerChange {
        guard hello.id != me else { return .unchanged }
        if var known = peers[hello.id] {
            guard known.hello != hello || known.lastSeen != nil else { return .unchanged }
            known.hello = hello
            known.lastSeen = nil
            peers[hello.id] = known
            return .updated(hello.id)
        }
        guard peers.count < Self.maxPeers else { return .unchanged }
        peers[hello.id] = SuperDropPeer(hello: hello, slot: freeSlot(), placement: placements[hello.id])
        return .added(hello.id)
    }

    /// NB13: the places the layout gives (by ID); a computer with none, or one the person placed by hand, keeps what it had. Returns whether anything changed.
    @discardableResult
    public mutating func setLayoutPlaces(_ places: [SuperDropID: SuperDropPlacement]) -> Bool {
        var changed = false
        for id in Array(peers.keys) where peers[id]?.layoutPlace != places[id] {
            peers[id]?.layoutPlace = places[id]
            changed = true
        }
        return changed
    }

    /// NB13: the computers heard by Bluetooth that are not on the network map are drawn "On another network".
    @discardableResult
    public mutating func setAnotherNetwork(_ ids: Set<SuperDropID>) -> Bool {
        var changed = false
        for id in Array(peers.keys) {
            let now = ids.contains(id) && peers[id]?.isOffline == true
            if peers[id]?.anotherNetwork != now {
                peers[id]?.anotherNetwork = now
                changed = true
            }
        }
        return changed
    }

    /// NB16: which grey (trusted, not announcing) computers are reached through another, and how (their relay's name, steps). Returns true when something changed.
    @discardableResult
    public mutating func setReachedThrough(_ via: [SuperDropID: (relay: String, steps: Int)]) -> Bool {
        var changed = false
        for id in Array(peers.keys) {
            let now = peers[id]?.lastSeen != nil ? via[id] : nil
            if peers[id]?.reachedThrough != now?.relay || peers[id]?.steps != (now?.steps ?? 0) {
                peers[id]?.reachedThrough = now?.relay
                peers[id]?.steps = now?.steps ?? 0
                changed = true
            }
        }
        return changed
    }

    /// A trusted computer that is not announcing now (§17.5): it is on the map, grey, with the time it was last seen. A known one just becomes grey.
    @discardableResult
    public mutating func markOffline(_ hello: SuperDropHello, lastSeen: Date) -> SuperDropPeerChange {
        guard hello.id != me else { return .unchanged }
        if var known = peers[hello.id] {
            guard known.lastSeen != lastSeen else { return .unchanged }
            known.lastSeen = lastSeen
            peers[hello.id] = known
            return .updated(hello.id)
        }
        guard peers.count < Self.maxPeers else { return .unchanged }
        peers[hello.id] = SuperDropPeer(hello: hello, slot: freeSlot(), placement: placements[hello.id], lastSeen: lastSeen)
        return .added(hello.id)
    }

    /// A computer's service went away.
    @discardableResult
    public mutating func remove(_ id: SuperDropID) -> SuperDropPeerChange {
        peers.removeValue(forKey: id) == nil ? .unchanged : .removed(id)
    }

    /// Reset Arrangement (§17.3): nobody is hand-placed any more. Those who were take the lowest free slots, in the order of their old slots.
    public mutating func resetPlacements() {
        let placed = peers.values.filter { $0.placement != nil }.sorted { ($0.slot, $0.id.string) < ($1.slot, $1.id.string) }.map(\.id)
        placements = [:]
        for id in placed { peers[id]?.placement = nil }
        for id in placed {
            let slot = freeSlot(excluding: id)
            peers[id]?.slot = slot
        }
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

/// Which store keeps this computer's key (rule book §3.1, Mac notes). The Keychain only for a build signed with a **Team ID** (the
/// Developer ID release): its identity is stable across updates, so the key stays readable without a question. A build with no Team ID
/// (every `make app` / `make run` is ad hoc signed, and each rebuild is a different program to the Keychain) would raise a Keychain
/// access question after every rebuild, so it keeps the key in a file of the app's own user-data folder (mode 0600 in a 0700 folder).
/// A test never touches the Keychain at all.
public enum SuperDropKeyStoreChoice: String, Equatable, Sendable {
    case keychain
    case file

    public static func choose(isE2E: Bool, teamID: String?) -> SuperDropKeyStoreChoice {
        if isE2E { return .file }
        guard let teamID, !teamID.isEmpty else { return .file }
        return .keychain
    }
}
