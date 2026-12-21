import Foundation

/// A pair of computers, in no order (the smaller ID text first).
public struct SuperDropPairKey: Hashable, Sendable, Comparable {
    public let a: String
    public let b: String
    public init(_ x: String, _ y: String) {
        a = min(x, y)
        b = max(x, y)
    }
    public static func < (l: SuperDropPairKey, r: SuperDropPairKey) -> Bool { (l.a, l.b) < (r.a, r.b) }
}

/// NB13 (rule book §20.5): from the strength of a signal to a distance in metres. Pure; the constants are the rule book's.
public enum SuperDropRanging {
    public static let p1m = -59.0
    public static let exponent = 2.3
    public static let minDistance = 0.1
    public static let maxDistance = 40.0
    public static let minRSSI = -100
    public static let maxRSSI = -20
    public static let medianWindow = 15
    public static let medianMinimum = 5
    public static let kalmanP0 = 4.0
    public static let kalmanQ = 0.02
    public static let kalmanR = 1.0
    public static let minPairSamples = medianMinimum

    /// §20.5.1: `nil` for a strength outside −100…−20 dBm (no sample).
    public static func pathLoss(rssi: Int) -> Double? {
        guard (minRSSI...maxRSSI).contains(rssi) else { return nil }
        return min(maxDistance, max(minDistance, pow(10, (p1m - Double(rssi)) / (10 * exponent))))
    }

    public static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        let n = s.count
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// The filter of ONE direction of ONE pair: running median over the last 15 distances, then a 1-D Kalman filter over the medians.
    public struct PairFilter: Sendable, Equatable {
        public private(set) var window: [Double] = []
        public private(set) var x: Double?
        public private(set) var p: Double = 0
        public private(set) var samples = 0
        public init() {}

        public struct Step: Equatable, Sendable {
            public var distance: Double?
            public var median: Double?
            public var filtered: Double?
        }

        @discardableResult public mutating func add(rssi: Int) -> Step {
            guard let d = SuperDropRanging.pathLoss(rssi: rssi) else { return Step() }
            samples += 1
            window.append(d)
            if window.count > SuperDropRanging.medianWindow { window.removeFirst() }
            guard window.count >= SuperDropRanging.medianMinimum else { return Step(distance: d, median: nil, filtered: nil) }
            let m = SuperDropRanging.median(window)
            if let current = x {
                p += SuperDropRanging.kalmanQ
                let k = p / (p + SuperDropRanging.kalmanR)
                x = current + k * (m - current)
                p = (1 - k) * p
            } else {
                x = m
                p = SuperDropRanging.kalmanP0
            }
            return Step(distance: d, median: m, filtered: x)
        }

        /// The filtered distance, once the pair is *known* (§20.5.4).
        public var known: Double? { samples >= SuperDropRanging.minPairSamples ? x : nil }
    }

    /// §20.5.4: both directions of a pair, weighted by their sample counts.
    public static func combine(_ directed: [(from: String, to: String, distance: Double, samples: Int)]) -> [SuperDropPairKey: Double] {
        var sums: [SuperDropPairKey: (Double, Int)] = [:]
        for item in directed {
            let key = SuperDropPairKey(item.from, item.to)
            let old = sums[key] ?? (0, 0)
            sums[key] = (old.0 + item.distance * Double(item.samples), old.1 + item.samples)
        }
        return sums.mapValues { $0.0 / Double($0.1) }
    }
}

/// The filters of everything this computer hears: (speaker → pair filter) for its own listening, and the distances other computers told it (`near`).
/// Pure; the app feeds it samples and asks for the pairs.
public struct SuperDropRangeBook: Sendable {
    /// What I measured: one filter per speaker.
    public private(set) var heard: [String: SuperDropRanging.PairFilter] = [:]
    /// What others told me: `(from, to)` → (metres, samples), the newest from each computer.
    public private(set) var told: [SuperDropPairKey: [String: (Double, Int)]] = [:]
    public init() {}

    public mutating func add(speaker: String, rssi: Int) {
        var f = heard[speaker] ?? SuperDropRanging.PairFilter()
        f.add(rssi: rssi)
        heard[speaker] = f
    }

    /// §20.4.3: a `near` entry from `from` about `to` (replaces the one before from the same computer).
    public mutating func tell(from: String, to: String, metres: Double, samples: Int) {
        guard from != to else { return }
        told[SuperDropPairKey(from, to), default: [:]][from] = (metres, samples)
    }

    public mutating func forget(speaker: String) {
        heard[speaker] = nil
        for key in told.keys where key.a == speaker || key.b == speaker { told[key] = nil }
    }

    /// The distances between all pairs known now; `me` is this computer's ID text.
    public func pairs(me: String) -> [SuperDropPairKey: Double] {
        var directed: [(from: String, to: String, distance: Double, samples: Int)] = []
        for (speaker, filter) in heard { if let d = filter.known { directed.append((me, speaker, d, filter.samples)) } }
        for (key, byTeller) in told { for (teller, value) in byTeller { directed.append((teller, teller == key.a ? key.b : key.a, value.0, value.1)) } }
        return SuperDropRanging.combine(directed)
    }
}
