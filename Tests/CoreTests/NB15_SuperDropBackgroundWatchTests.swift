import Foundation
import Testing

@testable import SuperExplorerCore

/// NB15 — the helper keeps watch while the app is closed: the one question, the duty cycle, the cache file and the age rule.
@Suite("NB15 · Super Drop ready in the background")
struct SuperDropBackgroundWatchTests {
    private func folder() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-nb15-core-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func id(_ n: UInt8) -> String { SuperDropID(bytes: [UInt8](repeating: n, count: 20))!.string }

    // MARK: one question, one switch

    @Test("The helper uses the radio only with BOTH switches on, the app closed and the Mac awake")
    func oneQuestion() {
        for b in [false, true] { for bt in [false, true] { for app in [false, true] { for asleep in [false, true] {
            let expected = b && bt && !app && !asleep
            #expect(SuperDropBackgroundWatch.usesRadio(backgroundSwitch: b, bluetoothSwitch: bt, appRunning: app, asleep: asleep) == expected)
        } } } }
    }

    // MARK: duty cycle

    @Test("2 s of listening in every 30 s, from the moment the helper took over; it advertises throughout")
    func dutyCycle() {
        let d = SuperDropBackgroundWatch.DutyCycle()
        #expect(d.burst == 2 && d.period == 30)
        #expect(abs(d.share - 2.0 / 30) < 1e-9)
        let first = d.plan(now: 1000, anchor: 1000)
        #expect(first.listen && first.advertise && first.nextChange == 1002)
        #expect(d.plan(now: 1001.9, anchor: 1000).listen)
        let rest = d.plan(now: 1002, anchor: 1000)
        #expect(!rest.listen && rest.advertise && rest.nextChange == 1030)
        #expect(!d.plan(now: 1029.9, anchor: 1000).listen)
        let second = d.plan(now: 1030, anchor: 1000)
        #expect(second.listen && second.nextChange == 1032)
        // over a long time the share is the burst's share
        var listening = 0
        for tenth in 0..<36_000 where d.plan(now: 1000 + Double(tenth) / 10, anchor: 1000).listen { listening += 1 }
        #expect(abs(Double(listening) / 36_000 - 2.0 / 30) < 0.001)
    }

    @Test("A time before the anchor counts as the start of the first burst; the seam shortens the cycle and nonsense is ignored")
    func dutySeam() {
        let d = SuperDropBackgroundWatch.DutyCycle()
        #expect(d.plan(now: 5, anchor: 10).listen)
        let seam = SuperDropBackgroundWatch.DutyCycle(seam: "200:1000")
        #expect(seam.burst == 0.2 && seam.period == 1)
        for bad in [nil, "", "x", "200", "2000:1000", "0:1000", "-5:10", "1:2:3", "100:9999999"] {
            #expect(SuperDropBackgroundWatch.DutyCycle(seam: bad) == d, "\(bad ?? "nil")")
        }
    }

    @Test("Going quiet is radio first, lock last")
    func handOverOrder() {
        #expect(SuperDropBackgroundWatch.goingQuiet == [.stopAdvertising, .stopScanning, .releaseLock])
        #expect(SuperDropBackgroundWatch.goingQuiet.last == .releaseLock)
    }

    // MARK: age rule

    @Test("Seen within a minute: drawn at once. Older: grey when trusted, gone when not")
    func ageRule() {
        let now = 2_000_000_000.0
        func entry(age: Double, trusted: Bool) -> SuperDropHelperCacheEntry {
            SuperDropHelperCacheEntry(id: id(1), name: "ANNA-MBP", os: "mac", source: .network, seen: now - age, trusted: trusted)
        }
        #expect(SuperDropHelperCache.drawing(of: entry(age: 0, trusted: false), now: now) == .live)
        #expect(SuperDropHelperCache.drawing(of: entry(age: 60, trusted: false), now: now) == .live)
        #expect(SuperDropHelperCache.drawing(of: entry(age: 60.5, trusted: false), now: now) == .gone)
        #expect(SuperDropHelperCache.drawing(of: entry(age: 61, trusted: true), now: now) == .grey)
        #expect(SuperDropHelperCache.drawing(of: entry(age: 86_400 * 9, trusted: true), now: now) == .grey)
    }

    // MARK: the file

    @Test("A cache round-trips at 0600 in a 0700 folder, with everything it holds")
    func roundTrip() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let url = SuperDropHelperCache.url(userData: ud)
        let now = 2_000_000_000.0
        let entries = [
            SuperDropHelperCacheEntry(id: id(1), name: "ANNA-MBP", os: "mac", model: "MacBookPro18,3", colour: "teal", source: .bluetooth, seen: now - 5, road: "wifi", metres: 2.4, samples: 9, trusted: true),
            SuperDropHelperCacheEntry(id: id(2), name: "OFFICE-PC", os: "win", source: .network, seen: now - 20, road: "cable", trusted: false),
        ]
        try SuperDropHelperCache.write(SuperDropHelperCache(entries: entries), to: url, now: now)
        let read = SuperDropHelperCache.read(from: url, now: now)
        #expect(read.entries.count == 2)
        let anna = try #require(read.entries.first { $0.id == id(1) })
        #expect(anna.metres == 2.4 && anna.samples == 9 && anna.road == "wifi" && anna.colour == "teal" && anna.trusted && anna.source == .bluetooth)
        #expect(read.entries.first { $0.id == id(2) }?.metres == nil)
        let file = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        let dir = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int
        #expect(file == 0o600 && dir == 0o700)
    }

    @Test("The cache says why there is no Bluetooth: letters only, at most 24, and an older file without the field reads as nothing")
    func noBluetoothReason() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let url = SuperDropHelperCache.url(userData: ud)
        let now = 2_000_000_000.0
        try SuperDropHelperCache.write(SuperDropHelperCache(entries: [], noBluetooth: "usedUp"), to: url, now: now)
        #expect(SuperDropHelperCache.read(from: url, now: now).noBluetooth == "usedUp")
        try SuperDropHelperCache.write(SuperDropHelperCache(entries: [], noBluetooth: "x1 y2/z3 \n" + String(repeating: "a", count: 40)), to: url, now: now)
        let cleaned = try #require(SuperDropHelperCache.read(from: url, now: now).noBluetooth)
        #expect(cleaned.count <= 24 && cleaned.allSatisfy { $0.isLetter })
        let old = Data(#"{"version":1,"written":2000000000,"entries":[]}"#.utf8)
        try old.write(to: url)
        #expect(SuperDropHelperCache.read(from: url, now: now).noBluetooth == nil)
    }

    @Test("At most 64 entries (the most recently seen), at most 64 KiB, one per ID")
    func limits() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let url = SuperDropHelperCache.url(userData: ud)
        let now = 2_000_000_000.0
        var many: [SuperDropHelperCacheEntry] = []
        for n in 0..<200 {
            var bytes = [UInt8](repeating: 7, count: 20)
            bytes[0] = UInt8(n)
            bytes[1] = UInt8(n >> 4)
            let i = SuperDropID(bytes: bytes)!.string
            many.append(SuperDropHelperCacheEntry(id: i, name: String(repeating: "N", count: 500), os: "mac", source: .network, seen: now - Double(n), trusted: true))
        }
        many.append(many[0])  // the same ID twice
        try SuperDropHelperCache.write(SuperDropHelperCache(entries: many), to: url, now: now)
        let read = SuperDropHelperCache.read(from: url, now: now)
        #expect(read.entries.count == 64)
        #expect(Set(read.entries.map(\.id)).count == 64)
        #expect(read.entries.allSatisfy { $0.name.utf8.count <= 80 })
        #expect(read.entries.first?.seen == now, "the newest first")
        #expect(read.entries.map(\.seen).min()! >= now - 63, "the 64 most recently seen are kept")
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0
        #expect(size <= SuperDropHelperCache.maxBytes)
    }

    @Test("A damaged file, another version, an oversize file, a link and an empty file are all nothing; a bad entry costs only itself")
    func damaged() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let url = SuperDropHelperCache.url(userData: ud)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let now = 2_000_000_000.0
        #expect(SuperDropHelperCache.read(from: url, now: now).entries.isEmpty, "no file")
        for text in ["", "not json", "{", #"{"version":2,"written":1,"entries":[]}"#, #"{"entries":[]}"#, #"[1,2]"#] {
            try Data(text.utf8).write(to: url)
            #expect(SuperDropHelperCache.read(from: url, now: now).entries.isEmpty, "\(text)")
        }
        try Data(repeating: 0x20, count: SuperDropHelperCache.maxBytes + 5000).write(to: url)
        #expect(SuperDropHelperCache.read(from: url, now: now).entries.isEmpty, "oversize")
        // one bad entry, one good
        let good = #"{"id":"\#(id(3))","name":"A","os":"mac","source":"network","seen":\#(now - 1),"samples":0,"trusted":true}"#
        let text = #"{"version":1,"written":\#(now),"entries":[{"id":5},\#(good),{"id":"nope","name":"x","os":"mac","source":"network","seen":\#(now),"samples":0,"trusted":false}]}"#
        try Data(text.utf8).write(to: url)
        let read = SuperDropHelperCache.read(from: url, now: now)
        #expect(read.entries.map(\.id) == [id(3)])
        // a symbolic link is never followed
        let target = url.deletingLastPathComponent().appendingPathComponent("elsewhere.json")
        try FileManager.default.moveItem(at: url, to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        #expect(SuperDropHelperCache.read(from: url, now: now).entries.isEmpty)
    }

    @Test("A time in the far future, before 2000 or not a number is dropped; a distance that is not one is forgotten")
    func sanity() {
        let now = 2_000_000_000.0
        func e(_ n: UInt8, seen: Double, metres: Double? = nil) -> SuperDropHelperCacheEntry {
            SuperDropHelperCacheEntry(id: id(n), name: "x", os: "mac", source: .bluetooth, seen: seen, metres: metres, samples: 5, trusted: true)
        }
        let cache = SuperDropHelperCache(entries: [e(1, seen: now + 10 * 86_400), e(2, seen: 5), e(3, seen: .nan), e(4, seen: now - 1, metres: .infinity), e(5, seen: now - 1, metres: -3), e(6, seen: now - 1, metres: 3)])
        let normal = cache.normalized(now: now)
        #expect(Set(normal.entries.map(\.id)) == [id(4), id(5), id(6)])
        #expect(normal.entries.first { $0.id == id(4) }?.metres == nil && normal.entries.first { $0.id == id(4) }?.samples == 0)
        #expect(normal.entries.first { $0.id == id(5) }?.metres == nil)
        #expect(normal.entries.first { $0.id == id(6) }?.metres == 3)
    }

    @Test("The cache holds no key, no token and no hello bytes: the file's text has only the entry fields")
    func noSecrets() throws {
        let ud = try folder()
        defer { try? FileManager.default.removeItem(at: ud) }
        let url = SuperDropHelperCache.url(userData: ud)
        let now = 2_000_000_000.0
        try SuperDropHelperCache.write(SuperDropHelperCache(entries: [SuperDropHelperCacheEntry(id: id(1), name: "A", os: "mac", source: .bluetooth, seen: now, trusted: true)]), to: url, now: now)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(Set(object.keys) == ["version", "written", "entries"])
        let entry = try #require((object["entries"] as? [[String: Any]])?.first)
        #expect(Set(entry.keys).isSubset(of: ["id", "name", "os", "model", "colour", "source", "seen", "road", "metres", "samples", "trusted"]))
    }
}

@Suite("NB15 · what the app draws from the helper's cache")
struct NB15_CachePlanTests {
    static let a = SuperDropID(bytes: [UInt8](repeating: 1, count: 20))!.string
    static let b = SuperDropID(bytes: [UInt8](repeating: 2, count: 20))!.string
    static let c = SuperDropID(bytes: [UInt8](repeating: 3, count: 20))!.string
    static let me = SuperDropID(bytes: [UInt8](repeating: 4, count: 20))!.string

    func entry(_ id: String, seen: Double, trusted: Bool = true) -> SuperDropHelperCacheEntry {
        SuperDropHelperCacheEntry(id: id, name: "N", os: "mac", source: .network, seen: seen, trusted: trusted)
    }

    @Test("seen within a minute is drawn at once, an older trusted one grey, the confirmed one grey, the untrusted and the blocked none")
    func rules() {
        let now = 10_000.0
        let cache = SuperDropHelperCache(written: now, entries: [entry(Self.a, seen: now - 10), entry(Self.b, seen: now - 300), entry(Self.c, seen: now - 5), entry(Self.me, seen: now)])
        let plan = SuperDropCachePlan.make(cache: cache, me: Self.me, isTrusted: { $0 != Self.c }, isBlocked: { _ in false }, now: now, discoveryConfirmed: false)
        #expect(plan.live.map(\.id) == [Self.a])
        #expect(plan.grey.map(\.id) == [Self.b])
        let confirmed = SuperDropCachePlan.make(cache: cache, me: Self.me, isTrusted: { $0 != Self.c }, isBlocked: { _ in false }, now: now, discoveryConfirmed: true)
        #expect(confirmed.live.isEmpty)
        #expect(Set(confirmed.grey.map(\.id)) == [Self.a, Self.b])
        let blocked = SuperDropCachePlan.make(cache: cache, me: Self.me, isTrusted: { _ in true }, isBlocked: { $0 == Self.a }, now: now, discoveryConfirmed: false)
        #expect(!blocked.live.contains { $0.id == Self.a })
        // the minute passes while discovery is still silent: the entry goes grey, never stays "live"
        let later = SuperDropCachePlan.make(cache: cache, me: Self.me, isTrusted: { _ in true }, isBlocked: { _ in false }, now: now + 120, discoveryConfirmed: false)
        #expect(later.live.isEmpty)
    }
}
