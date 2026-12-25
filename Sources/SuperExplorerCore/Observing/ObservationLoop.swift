import Foundation
import Observation
import os

/// Re-runs `body` whenever an `@Observable` property it read changes — the bridge from the model to AppKit views.
/// Keep the loop in a property of the owner and capture the owner weakly in `body`; it stops when the owner goes.
///
/// `body` must not change what it reads: it would run for ever. (Nor may two loops change what the other one reads. `LoopFuse` slows such a
/// pair down after a while; `runs(at:)` is how a test sees that nothing runs while nothing happens.)
@MainActor
public final class ObservationLoop {
    private let body: @MainActor () -> Void
    private let place: Place
    private var cancelled = false

    public init(file: StaticString = #fileID, line: UInt = #line, _ body: @escaping @MainActor () -> Void) {
        self.body = body
        place = Place.at("\(file):\(line)")
        run()
    }

    public func cancel() { cancelled = true }

    private func run() {
        guard !cancelled else { return }
        let start = ProcessInfo.processInfo.systemUptime
        withObservationTracking {
            body()
        } onChange: { [weak self] in
            // onChange fires before the new value is stored: read it on the next main-actor turn
            Task { @MainActor [weak self] in self?.runAgain() }
        }
        place.ran(from: start, to: ProcessInfo.processInfo.systemUptime)
    }

    private func runAgain() {
        let wait = place.fuse.wait(at: ProcessInfo.processInfo.systemUptime)
        guard wait > 0 else { return run() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.run()
        }
    }

    // MARK: how much they run

    /// The loops made at one place in the code, all together.
    @MainActor
    final class Place {
        private(set) static var all: [String: Place] = [:]
        static func at(_ name: String) -> Place {
            if let place = all[name] { return place }
            let place = Place(name)
            all[name] = place
            return place
        }

        let name: String
        private(set) var runs = 0
        var fuse = LoopFuse()

        private init(_ name: String) { self.name = name }

        func ran(from start: Double, to end: Double) {
            runs += 1
            guard fuse.ran(from: start, to: end) else { return }
            let name = name, pause = fuse.pause
            Logger(subsystem: "app.superexplorer.SuperExplorer", category: "updates")
                .fault("\(name, privacy: .public) is updated without end: slowed down to one update in \(pause, privacy: .public) s")
        }
    }

    /// How often the loops of each place have run since the app started ("SuperExplorer/ListViewController.swift:178" → 12).
    public static var runs: [String: Int] { Place.all.mapValues(\.runs) }
    /// The places that are being slowed down now.
    public static var slowed: [String] { Place.all.values.filter(\.fuse.isSlowing).map(\.name).sorted() }
}
