import Foundation
import Network
import Synchronization

/// The kind of road a line runs on (NB8, rule book §15.1): what the person is told on the map and what the sender prefers. **It comes from the system's own word for the
/// interface** (`NWInterface.InterfaceType`: the browse result's interfaces, the connected line's path), never from a guess on an address.
public enum SuperDropRoadKind: Int, Sendable, Comparable, CaseIterable {
    /// Wired Ethernet, also a USB or Thunderbolt Ethernet adapter (the system calls all of them `wiredEthernet`).
    case cable = 0
    case wifi = 1
    /// Anything else the system names (loopback, a bridge, a VPN, cellular): it is used when it is all there is, and never shown as Cable or Wi-Fi.
    case other = 2

    /// Cable before Wi-Fi before the rest: a smaller number is the better road (§15.1).
    public static func < (a: SuperDropRoadKind, b: SuperDropRoadKind) -> Bool { a.rawValue < b.rawValue }

    public init(_ type: NWInterface.InterfaceType) {
        switch type {
        case .wiredEthernet: self = .cable
        case .wifi: self = .wifi
        default: self = .other
        }
    }

    /// The word the map shows; `nil` for `other` (nothing is shown when the road cannot be told).
    public var word: String? {
        switch self {
        case .cable: String(localized: "Cable")
        case .wifi: String(localized: "Wi-Fi")
        case .other: nil
        }
    }

    /// The SF Symbol beside the word.
    public var symbol: String? {
        switch self {
        case .cable: "cable.connector"
        case .wifi: "wifi"
        case .other: nil
        }
    }

    /// The token the e2e seam and the test state use.
    public var token: String {
        switch self {
        case .cable: "cable"
        case .wifi: "wifi"
        case .other: "other"
        }
    }

    public init?(token: String) {
        switch token {
        case "cable": self = .cable
        case "wifi": self = .wifi
        case "other": self = .other
        default: return nil
        }
    }
}

/// One road to a computer: a kind and (for a real connection) the interface it is. `name` is only for the log and for `requiredInterface`.
public struct SuperDropRoad: Sendable, Equatable, Hashable {
    public var kind: SuperDropRoadKind
    public var name: String

    public init(kind: SuperDropRoadKind, name: String = "") {
        self.kind = kind
        self.name = name
    }

    public init(_ interface: NWInterface) {
        self.init(kind: SuperDropRoadKind(interface.type), name: interface.name)
    }
}

public enum SuperDropRoads {
    /// The roads to try, best first (§15.1): cable, then Wi-Fi, then the rest; a kind appears once per interface, ties keep the order the system gave.
    public static func ordered(_ roads: [SuperDropRoad]) -> [SuperDropRoad] {
        var seen = Set<SuperDropRoad>()
        let unique = roads.filter { seen.insert($0).inserted }
        return unique.enumerated().sorted { ($0.element.kind, $0.offset) < ($1.element.kind, $1.offset) }.map(\.element)
    }

    /// The best kind among the roads (what the map shows): `nil` when there is none.
    public static func best(_ roads: [SuperDropRoad]) -> SuperDropRoadKind? { roads.map(\.kind).min() }

    /// What the map shows for a computer: "Cable" when a cable is among its roads (even with Wi-Fi up too), "Wi-Fi" when that is the best, `nil` for anything else.
    public static func shown(_ roads: [SuperDropRoad]) -> SuperDropRoadKind? {
        guard let best = best(roads), best != .other else { return nil }
        return best
    }

    /// "12 MB/s over Cable": the row's speed line with the road (nothing is added when the road cannot be told).
    public static func line(speed: String, road: SuperDropRoadKind?) -> String {
        guard let word = road?.word else { return speed }
        return String(localized: "\(speed) over \(word)")
    }
}

/// A way to reach a computer: the kind of road, the interface to hold the connection to (`requiredInterface`; `nil` = let the system choose) and where to connect (NB8, §15.1).
public struct SuperDropRoadEndpoint: Sendable, Equatable {
    public var kind: SuperDropRoadKind
    public var interface: NWInterface?
    public var endpoint: NWEndpoint

    public init(kind: SuperDropRoadKind, interface: NWInterface? = nil, endpoint: NWEndpoint) {
        self.kind = kind
        self.interface = interface
        self.endpoint = endpoint
    }
}

/// Which road to start the first line on (NB8, §15.1): the roads are tried best first; one that has not connected within `timeout` seconds is dropped without a word.
/// Only used when the computer was seen on more than one road — with one there is nothing to choose and nothing extra is connected.
public enum SuperDropRoadProbe {
    /// A bare TCP connect over `road` (held to its interface), true when it is ready within `timeout`. The listener sees a connection that closes before the handshake and does nothing with it.
    public static func connects(_ road: SuperDropRoadEndpoint, timeout: Double) async -> Bool {
        let parameters = NWParameters.tcp
        if let interface = road.interface { parameters.requiredInterface = interface }
        let connection = NWConnection(to: road.endpoint, using: parameters)
        let queue = DispatchQueue(label: "app.superexplorer.superdrop.road-probe")
        let box = Mutex<CheckedContinuation<Bool, Never>?>(nil)
        @Sendable func finish(_ ok: Bool) {
            let continuation = box.withLock { c -> CheckedContinuation<Bool, Never>? in
                defer { c = nil }
                return c
            }
            connection.cancel()
            continuation?.resume(returning: ok)
        }
        return await withCheckedContinuation { continuation in
            box.withLock { $0 = continuation }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + timeout) { finish(false) }
            connection.start(queue: queue)
        }
    }

    /// The first road, in the order given (best first), that connects; `nil` when none does (the caller then goes on the best one and lets the transfer's own rules decide).
    public static func firstThatConnects(_ roads: [SuperDropRoadEndpoint], timeout: Double = 2) async -> SuperDropRoadEndpoint? {
        guard roads.count > 1 else { return roads.first }
        for road in roads where await connects(road, timeout: timeout) { return road }
        return nil
    }
}
