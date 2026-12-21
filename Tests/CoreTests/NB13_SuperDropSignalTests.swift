import Foundation
import Testing

@testable import SuperExplorerCore

/// NB13 (rule book §20): the token, the distance pipeline, the layout and the map rules, against `docs/superdrop/samples/signal.json` — made by an independent
/// Python script, the same vectors the Windows app runs.
private enum Sample {
    static let folder: URL = {
        var url = URL(fileURLWithPath: #filePath)
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("docs/superdrop/samples")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        fatalError("docs/superdrop/samples not found above \(#filePath)")
    }()

    // read-only after loading; Swift Testing runs suites in parallel
    nonisolated(unsafe) static let signal: [String: Any] = {
        let data = try! Data(contentsOf: folder.appendingPathComponent("signal.json"))
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }()

    static func list(_ name: String) -> [[String: Any]] { signal[name] as! [[String: Any]] }
    static func hex(_ text: String) -> [UInt8] { SuperDropSignal.bytes(hex: text)! }
    static func point(_ any: Any) -> SuperDropMetrePoint {
        let a = any as! [Double]
        return SuperDropMetrePoint(x: a[0], y: a[1])
    }
    static func points(_ any: Any) -> [SuperDropMetrePoint] { (any as! [[Double]]).map(point) }
    static let layoutTolerance = (signal["tolerance"] as! [String: Double])["layout"]!
    static let distanceTolerance = (signal["tolerance"] as! [String: Double])["distance"]!
}

private func near(_ a: SuperDropMetrePoint, _ b: SuperDropMetrePoint, _ tolerance: Double = Sample.layoutTolerance) -> Bool {
    abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

private func number(_ any: Any?) -> Double? { (any as? NSNumber)?.doubleValue }

/// What a room's series give: filtered pairs, their combination and the weighted layout (as `make_signal.py` does).
private func runRoom(count: Int, series: [String: [Int]]) -> (filtered: [String: (Double, Int)], deltas: [SuperDropIndexPair: Double], layout: [SuperDropMetrePoint]) {
    var filtered: [String: (Double, Int)] = [:]
    var directed: [(from: String, to: String, distance: Double, samples: Int)] = []
    for (key, values) in series {
        var f = SuperDropRanging.PairFilter()
        var last: Double?
        for v in values { if let x = f.add(rssi: v).filtered { last = x } }
        if let last, f.samples >= SuperDropRanging.minPairSamples {
            filtered[key] = (last, f.samples)
            let parts = key.split(separator: ">").map(String.init)
            directed.append((parts[0], parts[1], last, f.samples))
        }
    }
    var deltas: [SuperDropIndexPair: Double] = [:]
    for (pair, d) in SuperDropRanging.combine(directed) { deltas[SuperDropIndexPair(Int(pair.a)!, Int(pair.b)!)] = d }
    return (filtered, deltas, SuperDropLayout.smacof(count: count, deltas: deltas) ?? [])
}

private func meanError(_ layout: [SuperDropMetrePoint], _ truth: [SuperDropMetrePoint]) -> Double {
    let errors = (1..<truth.count).map { layout[$0].distance(to: truth[$0]) }
    return errors.reduce(0, +) / Double(errors.count)
}

@Suite("NB13 · the signal and the layout (rule book §20)")
struct NB13_SuperDropSignalTests {
    @Test func constantsAreTheSamplesConstants() {
        let c = Sample.signal["constants"] as! [String: Any]
        #expect(number(c["epochSeconds"]) == SuperDropSignal.epochSeconds)
        #expect(c["magic"] as? String == SuperDropSignal.hex(SuperDropSignal.magic))
        #expect(number(c["p1m"]) == SuperDropRanging.p1m)
        #expect(number(c["n"]) == SuperDropRanging.exponent)
        #expect(number(c["medianWindow"]) == Double(SuperDropRanging.medianWindow))
        #expect(number(c["kalmanP0"]) == SuperDropRanging.kalmanP0)
        #expect(number(c["kalmanQ"]) == SuperDropRanging.kalmanQ)
        #expect(number(c["kalmanR"]) == SuperDropRanging.kalmanR)
        #expect(number(c["smacofIterations"]) == Double(SuperDropLayout.iterations))
        #expect(number(c["goldenAngle"]) == SuperDropLayout.goldenAngle)
        #expect(number(c["moveThreshold"]) == SuperDropLayout.moveThreshold)
        #expect(number(c["moveRelative"]) == SuperDropLayout.moveRelative)
        #expect(number(c["minPairSamples"]) == Double(SuperDropRanging.minPairSamples))
        #expect(number(c["ringBase"]) == SuperDropLayout.ringBase)
        #expect(number(c["ringPerMetre"]) == SuperDropLayout.ringPerMetre)
        #expect(number(c["ringMax"]) == SuperDropLayout.ringMax)
    }

    // MARK: tokens

    @Test func epochsAtTheEdges() {
        for row in Sample.list("epochs") {
            let unix = number(row["unix"])!
            #expect(SuperDropSignal.epoch(of: unix) == UInt64(number(row["epoch"])!), "unix \(unix)")
        }
    }

    @Test func tokensMatchTheVectors() {
        for row in Sample.list("tokens") {
            let key = Data(Sample.hex(row["key"] as! String))
            let epoch = UInt64(number(row["epoch"])!)
            #expect(SuperDropSignal.hex(SuperDropSignal.token(key: key, epoch: epoch)) == row["token"] as? String, "\(row["name"]!)")
            #expect(SuperDropSignal.hex(SuperDropSignal.advertisement(key: key, epoch: epoch)) == row["adv"] as? String, "\(row["name"]!)")
        }
    }

    @Test func resolvingMatchesTheVectors() {
        for row in Sample.list("matching") {
            var held: [String: Data] = [:]
            for (id, key) in row["held"] as! [String: String] { held[id] = Data(Sample.hex(key)) }
            let got = SuperDropSignal.resolve(held: held, unix: number(row["unix"])!, heard: Sample.hex(row["heard"] as! String))
            #expect(got == row["resolves"] as? String, "\(row["name"]!)")
        }
    }

    @Test func aTokenChangesEveryEpochAndAStrangerCannotLinkTwo() {
        let key = SuperDropSignal.makeKey()
        let a = SuperDropSignal.advertisement(key: key, epoch: 100)
        let b = SuperDropSignal.advertisement(key: key, epoch: 101)
        #expect(a != b)
        #expect(Array(a.prefix(4)) == SuperDropSignal.magic && Array(b.prefix(4)) == SuperDropSignal.magic)
        // nothing but the magic is shared
        #expect(Array(a.dropFirst(4)) != Array(b.dropFirst(4)))
        // somebody who holds another key resolves neither
        let other = ["OTHER": SuperDropSignal.makeKey()]
        #expect(SuperDropSignal.resolve(held: other, unix: 100 * 900, heard: a) == nil)
        #expect(SuperDropSignal.resolve(held: other, unix: 101 * 900, heard: b) == nil)
        // somebody who holds the key resolves both, across the edge
        let mine = ["ME": key]
        #expect(SuperDropSignal.resolve(held: mine, unix: 100 * 900 + 899, heard: a) == "ME")
        #expect(SuperDropSignal.resolve(held: mine, unix: 101 * 900, heard: a) == "ME")
        #expect(SuperDropSignal.resolve(held: mine, unix: 102 * 900, heard: a) == nil)  // two epochs later: no
    }

    @Test func toldTokensMustMatchExactly() {
        let key = SuperDropSignal.makeKey()
        let now = SuperDropSignal.epoch(of: 1_800_000_000)
        let heard = SuperDropSignal.advertisement(key: key, epoch: now)
        let told = [SuperDropSignal.advertisedTokenHex(key: key, epoch: now), SuperDropSignal.advertisedTokenHex(key: key, epoch: now + 1)]
        #expect(SuperDropSignal.resolve(told: ["X": told], heard: heard) == "X")
        #expect(SuperDropSignal.resolve(told: ["X": [told[1]]], heard: heard) == nil)
        #expect(SuperDropSignal.resolve(told: ["X": told], heard: SuperDropSignal.advertisement(key: key, epoch: now + 2)) == nil)
    }

    // MARK: the pipeline

    @Test func pathLoss() {
        for row in Sample.list("pathloss") {
            let rssi = Int(number(row["rssi"])!)
            let got = SuperDropRanging.pathLoss(rssi: rssi)
            if let want = number(row["distance"]) {
                #expect(abs((got ?? -1) - want) <= Sample.distanceTolerance, "rssi \(rssi)")
            } else {
                #expect(got == nil, "rssi \(rssi)")
            }
        }
    }

    @Test func medianAndKalman() {
        for row in Sample.list("filter") {
            var f = SuperDropRanging.PairFilter()
            let rssi = (row["rssi"] as! [NSNumber]).map(\.intValue)
            let rows = row["rows"] as! [[Any]]
            #expect(rssi.count == rows.count)
            for (v, want) in zip(rssi, rows) {
                let step = f.add(rssi: v)
                for (got, expected) in [(step.distance, want[0]), (step.median, want[1]), (step.filtered, want[2])] {
                    if let e = number(expected) { #expect(abs((got ?? -99) - e) <= Sample.distanceTolerance, "\(row["name"]!)") } else { #expect(got == nil, "\(row["name"]!)") }
                }
            }
            #expect(f.samples == Int(number(row["samples"])!))
        }
    }

    // MARK: the layout

    @Test func procrustesMatchesTheVectors() {
        for row in Sample.list("procrustes") {
            let source = Sample.points(row["source"]!)
            let target = Sample.points(row["target"]!)
            let t = SuperDropLayout.fit(source: source, target: target, fitScale: row["fitScale"] as! Bool, allowReflection: row["allowReflection"] as! Bool)
            #expect(t.reflect == row["reflect"] as! Bool, "\(row["name"]!)")
            #expect(abs(t.theta - number(row["theta"])!) < 1e-6, "\(row["name"]!)")
            #expect(abs(t.scale - number(row["scale"])!) < 1e-6, "\(row["name"]!)")
            for (p, want) in zip(source, Sample.points(row["result"]!)) { #expect(near(t.apply(p), want), "\(row["name"]!)") }
        }
    }

    @Test func aMirroredLayoutIsMirroredBack() {
        let source = [SuperDropMetrePoint(x: 1, y: 0), SuperDropMetrePoint(x: 0, y: 2), SuperDropMetrePoint(x: -1.5, y: -1)]
        let mirrored = source.map { SuperDropMetrePoint(x: $0.x, y: -$0.y) }
        let t = SuperDropLayout.fit(source: source, target: mirrored, fitScale: false, allowReflection: true)
        #expect(t.reflect)
        let none = SuperDropLayout.fit(source: source, target: mirrored, fitScale: false, allowReflection: false)
        #expect(!none.reflect)
        #expect(t.scale == 1 && none.scale == 1)  // never stretched
    }

    @Test func anchorsTurnTheLayout() {
        for row in Sample.list("anchors") {
            let layout = (row["layout"] as! [String: [Double]]).mapValues { SuperDropMetrePoint(x: $0[0], y: $0[1]) }
            let placed = row["placed"] as! [String: Double]
            let ids = placed.keys.sorted()
            let src = ids.map { SuperDropLayout.unit(layout[$0]!)! }
            let t = SuperDropLayout.fit(source: src, target: ids.map { SuperDropLayout.direction(turns: placed[$0]!) }, fitScale: false, allowReflection: ids.count >= 2)
            #expect(t.reflect == row["reflect"] as! Bool, "\(row["name"]!)")
            for (id, want) in row["result"] as! [String: [Double]] {
                #expect(near(t.apply(layout[id]!), SuperDropMetrePoint(x: want[0], y: want[1])), "\(row["name"]!) \(id)")
            }
        }
    }

    @Test func thresholdAndPlaces() {
        for row in Sample.list("threshold") {
            func read(_ key: String) -> [String: SuperDropMetrePoint] { (row[key] as! [String: [Double]]).mapValues { SuperDropMetrePoint(x: $0[0], y: $0[1]) } }
            let got = SuperDropLayout.threshold(shown: read("shown"), new: read("new"))
            let want = read("result")
            #expect(Set(got.keys) == Set(want.keys), "\(row["name"]!)")
            for (k, p) in want { #expect(near(got[k]!, p, 1e-9), "\(row["name"]!)") }
        }
        for row in Sample.list("places") {
            let p = SuperDropLayout.place(of: SuperDropMetrePoint(x: number(row["x"])!, y: number(row["y"])!))
            #expect(abs(p.angle - number(row["angle"])!) < 1e-9, "\(row)")
            #expect(abs(p.distance - number(row["distance"])!) < 1e-9, "\(row)")
        }
    }

    @Test func connectedPoints() {
        for row in Sample.list("connected") {
            let pairs = (row["pairs"] as! [[Int]]).map { SuperDropIndexPair($0[0], $0[1]) }
            #expect(SuperDropLayout.connected(count: Int(number(row["count"])!), pairs: pairs) == row["reachable"] as! [Int], "\(row["name"]!)")
        }
    }

    @Test func roomsMeanError() {
        var report: [String] = []
        for room in Sample.list("rooms") {
            let count = Int(number(room["count"])!)
            var series: [String: [Int]] = [:]
            for (k, v) in room["series"] as! [String: [NSNumber]] { series[k] = v.map(\.intValue) }
            let got = runRoom(count: count, series: series)
            // the pairs and the layout are the sample's
            for row in room["deltas"] as! [[Double]] {
                let d = got.deltas[SuperDropIndexPair(Int(row[0]), Int(row[1]))]
                #expect(abs((d ?? -1) - row[2]) <= Sample.distanceTolerance, "\(room["name"]!) delta \(row)")
            }
            let want = Sample.points(room["layout"]!)
            #expect(got.layout.count == want.count)
            for (p, q) in zip(got.layout, want) { #expect(near(p, q), "\(room["name"]!)") }
            let truth = Sample.points(room["truth"]!)
            let t = SuperDropLayout.fit(source: Array(got.layout.dropFirst()), target: Array(truth.dropFirst()), fitScale: false, allowReflection: true)
            let aligned = got.layout.map { t.apply($0) }
            for (p, q) in zip(aligned, Sample.points(room["alignedToTruth"]!)) { #expect(near(p, q), "\(room["name"]!) aligned") }
            let error = meanError(aligned, truth)
            #expect(abs(error - number(room["meanError"])!) < 1e-3)
            let name = room["name"] as! String
            report.append(String(format: "%@ %.2f m", name, error))
            if room["withinTarget"] as! Bool { #expect(error < 1.5, "\(name) mean error \(error) m") }
        }
        print("NB13 mean error:", report.joined(separator: "; "))
    }

    @Test func aStillRoomDoesNotTremble() {
        let sequence = Sample.signal["sequence"] as! [String: Any]
        let room = Sample.list("rooms").first { $0["name"] as? String == sequence["room"] as? String }!
        let count = Int(number(room["count"])!)
        var full: [String: [Int]] = [:]
        for (k, v) in room["series"] as! [String: [NSNumber]] { full[k] = v.map(\.intValue) }
        var shown: [Int: SuperDropMetrePoint] = [:]
        var steps = 0
        var moved = 0
        for step in sequence["steps"] as! [[String: Any]] {
            let cut = Int(number(step["cut"])!)
            var cutSeries: [String: [Int]] = [:]
            for (k, v) in full { cutSeries[k] = Array(v.prefix(Int(Double(v.count) * Double(cut) / 120.0))) }
            let got = runRoom(count: count, series: cutSeries)
            let ids = Array(1..<count)
            var aligned: [Int: SuperDropMetrePoint] = [:]
            var t = SuperDropLayout.Transform.identity
            if !shown.isEmpty {
                let common = ids.filter { shown[$0] != nil }
                t = SuperDropLayout.fit(source: common.map { got.layout[$0] }, target: common.map { shown[$0]! }, fitScale: false, allowReflection: true)
            }
            for i in ids { aligned[i] = t.apply(got.layout[i]) }
            let before = shown
            shown = SuperDropLayout.threshold(shown: shown, new: aligned)
            for (i, p) in (step["shown"] as! [String: [Double]]) { #expect(near(shown[Int(i)!]!, SuperDropMetrePoint(x: p[0], y: p[1])), "step \(cut) node \(i)") }
            // no node moves unless the new layout is further than the threshold from where it was shown
            for i in ids {
                if let b = before[i], shown[i] != b { moved += 1; #expect(aligned[i]!.distance(to: b) > max(SuperDropLayout.moveThreshold, SuperDropLayout.moveRelative * b.length)) }
            }
            steps += 1
        }
        #expect(steps == 7)
        print("NB13 still room: \(steps) layouts, \(moved) node moves past \(SuperDropLayout.moveThreshold) m")
    }

    @Test func arrangeKeepsWhatIsShownAndTurnsToAnchors() {
        // four computers on a square with me in the middle of one side; the pairs are the true distances
        let truth: [String: SuperDropMetrePoint] = ["B": .init(x: 4, y: 0), "C": .init(x: 4, y: 4), "D": .init(x: 0, y: 4)]
        var pairs: [SuperDropPairKeyOf<String>: Double] = [:]
        let all = ["A": SuperDropMetrePoint(x: 0, y: 0)].merging(truth) { a, _ in a }
        for a in all.keys { for b in all.keys where a < b { pairs[SuperDropPairKeyOf(a, b)] = all[a]!.distance(to: all[b]!) } }
        let anchors: [String: Double] = ["B": 0.25, "D": 0.5]  // B to the right, D below
        let out = SuperDropLayout.arrange(me: "A", ids: ["B", "C", "D"], pairs: pairs, shown: [:], anchors: anchors)
        #expect(out.count == 3)
        let b = SuperDropLayout.place(of: out["B"]!).angle
        let d = SuperDropLayout.place(of: out["D"]!).angle
        #expect(abs(b - 0.25) < 0.01)
        #expect(abs(d - 0.5) < 0.01)
        // a second run keeps what is shown (no turning back to the anchors)
        let again = SuperDropLayout.arrange(me: "A", ids: ["B", "C", "D"], pairs: pairs, shown: out, anchors: [:])
        for id in ["B", "C", "D"] { #expect(near(again[id]!, out[id]!, 1e-3)) }
        // nearer computers sit closer
        #expect(out["B"]!.length < out["C"]!.length)
        // a computer with no way to me is left out
        let island = SuperDropLayout.arrange(me: "A", ids: ["B", "X"], pairs: [SuperDropPairKeyOf("A", "B"): 3], shown: [:], anchors: [:])
        #expect(island["X"] == nil && island["B"] != nil)
    }

    // MARK: near and the hello

    @Test func nearMessagesAreTakenOnlyAsSaid() {
        for row in Sample.list("near") {
            let data = try! JSONSerialization.data(withJSONObject: row["message"]!)
            let result = SuperDropMessages.decode(data)
            let valid: Bool
            if case .success(.near) = result { valid = true } else { valid = false }
            #expect(valid == row["valid"] as! Bool, "\(row["name"]!)")
        }
    }

    @Test func nearRoundTripsAndHelloMembers() throws {
        let entries = [SuperDropNearEntry(id: "NGF6UY64-ISRUIZR7-6FBJV2QQ-QQW7E63L", metres: 3.2, samples: 41)]
        let data = SuperDropMessages.encode(.near(epoch: 2_000_000, entries: entries))
        guard case .success(.near(let epoch, let back)) = SuperDropMessages.decode(data) else { Issue.record("near did not decode"); return }
        #expect(epoch == 2_000_000 && back == entries)

        let key = SuperDropSignal.makeKey()
        let signal = SuperDropHelloSignal(signalLine: true, key: key, epoch: 7, tokens: [SuperDropSignal.advertisedTokenHex(key: key, epoch: 7), SuperDropSignal.advertisedTokenHex(key: key, epoch: 8)])
        let hello = SuperDropMessages.encode(.hello(versions: [1], name: "Mac", os: "mac"), signal: signal)
        #expect(SuperDropMessages.helloSignal(hello) == signal)
        // a hello with none says nothing; bad members are ignored, never an error
        #expect(SuperDropMessages.helloSignal(SuperDropMessages.encode(.hello(versions: [1], name: "Mac", os: "mac"))).isEmpty)
        let bad = Data(#"{"t":"hello","v":[1],"name":"x","os":"mac","sk":"ABC","be":3,"bt":["zz","yy"],"sig":2}"#.utf8)
        #expect(SuperDropMessages.helloSignal(bad).isEmpty)
        if case .failure = SuperDropMessages.decode(bad) { Issue.record("a hello with odd Bluetooth members must still be a hello") }
    }

    // MARK: the key store

    @Test func theSignalKeyStore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb13-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("superdrop/signal.json")
        let store = SuperDropSignalStore(url: url)
        #expect(store.ownIfAny() == nil)
        let first = store.own()
        #expect(first.count == 32)
        #expect(store.own() == first)
        #expect(SuperDropSignalStore(url: url).own() == first)  // kept across runs
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        let second = store.rotateOwn()
        #expect(second != first && store.own() == second)
        store.setHeld(id: "A", key: first)
        store.setHeld(id: "B", key: second)
        #expect(store.held().count == 2)
        store.forget(id: "A")
        #expect(store.held().keys.sorted() == ["B"])
        store.keepOnly([])
        #expect(store.held().isEmpty)
        // a damaged file reads as nothing, and is never used as a key
        try Data("not json".utf8).write(to: url)
        #expect(store.held().isEmpty)
        #expect(SuperDropSignalKeys.parse("nope") == nil)
    }

    @Test func tokensAreComparedWithoutStoppingAtTheFirstDifference() {
        let a = SuperDropSignal.advertisement(key: Data(repeating: 7, count: 32), epoch: 5)
        var last = a
        last[last.count - 1] ^= 1
        var first = a
        first[0] ^= 1
        #expect(SuperDropSignal.equalInConstantTime(a, a))
        #expect(!SuperDropSignal.equalInConstantTime(a, last))
        #expect(!SuperDropSignal.equalInConstantTime(a, first))
        #expect(!SuperDropSignal.equalInConstantTime(a, Array(a.dropLast())))
    }

    @Test func theSignalFolderIsTheOwnersAloneEvenIfItAlreadyExisted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("se-nb13-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let store = SuperDropSignalStore(url: dir.appendingPathComponent("signal.json"))
        _ = store.own()
        let folderMode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        let fileMode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("signal.json").path)[.posixPermissions] as? Int
        #expect(folderMode == 0o700)
        #expect(fileMode == 0o600)
    }
}
