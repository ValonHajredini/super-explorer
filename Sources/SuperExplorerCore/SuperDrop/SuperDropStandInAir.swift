import Foundation

/// NB13 / NB15 (e2e only): the ONE implementation of the Bluetooth stand-in's "air" — a folder in which every process that advertises keeps `adv-<pid>.json`
/// (its advertisement, its place in the room, a heartbeat) and every process that listens reads the others' files with a strength from the room (the path-loss
/// model of §20.5 run forwards plus a seeded noise of 2.5 dB). The app's `SuperDropFolderRadio` and the login helper's `HelperFolderRadio` both use it, so the two
/// can never disagree about the format. Nothing here touches Bluetooth.
public enum SuperDropStandInAir {
    /// A beat older than this is a process that stopped advertising.
    public static let beatSeconds = 4.0

    public static func advertisementURL(directory: URL, pid: Int32) -> URL { directory.appendingPathComponent("adv-\(pid).json") }

    /// Write (or refresh the heartbeat of) this process's advertisement atomically.
    public static func write(advertisement: [UInt8], at: [Double]?, directory: URL, pid: Int32, now: Date = Date()) {
        let object: [String: Any] = ["adv": SuperDropSignal.hex(advertisement), "at": at ?? [], "t": now.timeIntervalSince1970, "pid": Int(pid)]
        if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: advertisementURL(directory: directory, pid: pid), options: .atomic) }
    }

    public static func remove(directory: URL, pid: Int32) {
        try? FileManager.default.removeItem(at: advertisementURL(directory: directory, pid: pid))
    }

    /// Every advertisement in the air whose heartbeat is fresh: the bytes and the pid that speaks. (A link request goes to one of these pids.)
    public static func live(directory: URL, now: Date = Date()) -> [(bytes: [UInt8], speaker: Int, at: [Double])] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var found: [(bytes: [UInt8], speaker: Int, at: [Double])] = []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.lastPathComponent.hasPrefix("adv-") {
            guard let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let text = object["adv"] as? String, let bytes = SuperDropSignal.bytes(hex: text), SuperDropSignal.isSignal(bytes),
                let there = object["at"] as? [Double], there.count == 2, let beat = object["t"] as? Double,
                now.timeIntervalSince1970 - beat < beatSeconds, let speaker = object["pid"] as? Int
            else { continue }
            found.append((bytes, speaker, there))
        }
        return found
    }

    /// Everything the listener at `mine` hears right now: the advertisement bytes and the strength, files in name order, never its own, never one with a stale beat.
    /// NB16: `range` (metres) is who hears whom — a speaker farther from the listener than that is not heard at all, so a test sets a chain A — B — C in which A does not hear C.
    /// `nil` = everybody hears everybody, as before.
    public static func heard(
        directory: URL, listener pid: Int32, at mine: [Double], step: UInt64, now: Date = Date(), range: Double? = nil
    ) -> [(bytes: [UInt8], rssi: Int)] {
        guard mine.count == 2 else { return [] }
        var heard: [(bytes: [UInt8], rssi: Int)] = []
        for air in live(directory: directory, now: now) where air.speaker != Int(pid) {
            let d = max(0.1, hypot(mine[0] - air.at[0], mine[1] - air.at[1]))
            if !isInRange(d, range) { continue }
            let rssi = SuperDropRanging.p1m - 10 * SuperDropRanging.exponent * log10(d) + noise(listener: Int(pid), speaker: air.speaker, step: step) * 2.5
            heard.append((air.bytes, Int(rssi.rounded())))
        }
        return heard
    }

    /// `true` when two places `distance` metres apart can hear each other under `range` (nil = always). The one rule for advertisements and for links.
    public static func isInRange(_ distance: Double, _ range: Double?) -> Bool { range.map { distance <= $0 } ?? true }

    /// `true` when the places `a` and `b` are in range of each other (a missing place is in range of nothing under a range, of everything without one).
    public static func inRange(_ a: [Double]?, _ b: [Double]?, range: Double?) -> Bool {
        guard let range else { return true }
        guard let a, let b, a.count == 2, b.count == 2 else { return false }
        return isInRange(hypot(a[0] - b[0], a[1] - b[1]), range)
    }

    /// A seeded, roughly normal number (the sum of four uniforms, scaled to a standard deviation of 1). Every uniform goes through SplitMix64's finalizer:
    /// a plain multiplicative generator keyed on the step gave numbers that drift slowly from one step to the next, which is not what a radio does.
    public static func noise(listener: Int, speaker: Int, step: UInt64) -> Double {
        func mix(_ value: UInt64) -> UInt64 {
            var z = value &+ 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
        let key = mix(UInt64(truncatingIfNeeded: listener) &* 0x100000001B3 ^ mix(UInt64(truncatingIfNeeded: speaker)))
        var sum = 0.0
        for k in 0..<4 {
            sum += Double(mix(key &+ step &* 4 &+ UInt64(k)) >> 11) / Double(1 << 53)
        }
        return (sum - 2) / (4.0 / 12.0).squareRoot()
    }
}
