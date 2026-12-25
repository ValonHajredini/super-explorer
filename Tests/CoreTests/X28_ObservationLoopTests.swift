import Foundation
import Observation
import Testing

@testable import SuperExplorerCore

/// X28 — views that follow the model (`ObservationLoop`), and the fuse that slows down updates that would never end (`LoopFuse`).
@Suite("X28 · Views that follow the model")
@MainActor
struct ObservationLoopTests {
    @Observable final class Model {
        var name = "a"
        var other = 0
    }

    /// Let everything that is waiting for the main actor run.
    static func settle() async { for _ in 0..<20 { await Task.yield() } }

    @Test("the body runs at once and again for each change of what it read — once for several changes in one go")
    func follows() async {
        let model = Model()
        var seen: [String] = []
        let loop = ObservationLoop { seen.append(model.name) }
        #expect(seen == ["a"])
        model.name = "b"
        model.name = "c"
        await Self.settle()
        #expect(seen == ["a", "c"])
        model.other = 1  // not read
        await Self.settle()
        #expect(seen == ["a", "c"])
        loop.cancel()
        model.name = "d"
        await Self.settle()
        #expect(seen == ["a", "c"], "it was cancelled")
    }

    @Test("a loop whose owner is gone does not run again")
    func ends() async {
        let model = Model()
        var runs = 0
        var loop: ObservationLoop? = ObservationLoop {
            _ = model.name
            runs += 1
        }
        #expect(loop != nil && runs == 1)
        loop = nil
        model.name = "b"
        await Self.settle()
        #expect(runs == 1)
    }

    @Test("how often the loops of one place in the code ran is counted together")
    func counts() async {
        let model = Model()
        let loops = (0..<3).map { _ in ObservationLoop(file: "Tests/Counted.swift", line: 7) { _ = model.name } }
        #expect(ObservationLoop.runs["Tests/Counted.swift:7"] == 3)
        model.name = "b"
        await Self.settle()
        #expect(ObservationLoop.runs["Tests/Counted.swift:7"] == 6)
        #expect(!ObservationLoop.slowed.contains("Tests/Counted.swift:7"))
        _ = loops
    }
}

@Suite("X28 · The fuse for updates that never end")
struct LoopFuseTests {
    /// Plays updates of `cost` seconds against the fuse: each is asked for `rest` seconds after the one before it ended. Answers
    /// the share of the time they took in the last `window` seconds, and when the fuse acted.
    static func play(_ fuse: inout LoopFuse, from start: Double = 0, seconds: Double, cost: Double, rest: Double, window: Double = 60) -> (share: Double, acted: Double?) {
        var now = start, spent = 0.0
        var acted: Double?
        while now < start + seconds {
            now += fuse.wait(at: now)
            let end = now + cost
            if fuse.ran(from: now, to: end) { acted = acted ?? end }
            if end > start + seconds - window { spent += cost }
            now = end + rest
        }
        return (spent / window, acted)
    }

    @Test("updates that take half the main thread and never end are slowed after two minutes, to a few percent")
    func neverEnding() throws {
        var fuse = LoopFuse()
        // the launcher bars: 9 ms each, one right after the other
        let (share, acted) = Self.play(&fuse, seconds: 600, cost: 0.009, rest: 0.009)
        let at = try #require(acted)
        #expect(at >= 120 && at < 135, "it acted after \(at) s")
        #expect(share < 0.035 && share > 0.02, "\(share * 100) % is left to them")
        #expect(fuse.isSlowing)
        #expect(abs(fuse.pause - 0.3) < 0.01)
    }

    @Test("several views asking at once wait one after the other")
    func queue() {
        var fuse = LoopFuse()
        _ = Self.play(&fuse, seconds: 140, cost: 0.01, rest: 0)
        #expect(fuse.isSlowing)
        let now = 140.2
        let waits = (0..<4).map { _ in fuse.wait(at: now) }
        for (a, b) in zip(waits, waits.dropFirst()) { #expect(abs(b - a - fuse.pause) < 0.001) }
    }

    @Test("a minute and a half of heavy use, however often, is left alone — so is anything light, however long")
    func ordinaryUse() {
        var fuse = LoopFuse()
        // an arrow key held in a huge folder, a break, and again
        for round in 0..<5 {
            let start = Double(round) * 120
            let (_, acted) = Self.play(&fuse, from: start, seconds: 90, cost: 0.06, rest: 0.03)
            #expect(acted == nil && !fuse.isSlowing)
            _ = Self.play(&fuse, from: start + 90, seconds: 29, cost: 0.0001, rest: 1)
        }
        // the ring of a long copy in thirteen tabs
        var light = LoopFuse()
        let (_, acted) = Self.play(&light, seconds: 3600, cost: 0.0002, rest: 0.0096)
        #expect(acted == nil && !light.isSlowing)
    }

    @Test("it lets go once updates are asked for more slowly, and would act again")
    func letsGo() {
        var fuse = LoopFuse()
        _ = Self.play(&fuse, seconds: 200, cost: 0.01, rest: 0)
        #expect(fuse.isSlowing)
        // the next one is asked for a moment later: over
        #expect(fuse.wait(at: 205) == 0)
        #expect(!fuse.isSlowing)
        let (share, acted) = Self.play(&fuse, from: 205, seconds: 400, cost: 0.01, rest: 0)
        #expect(acted != nil && share < 0.035)
    }
}
