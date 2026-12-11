import Foundation
import QuartzCore

/// Records how evenly the frames of a scripted scroll came (e2e only; see `icon-view.bench-scroll`). A frame is "dropped" when
/// it came later than one and a half display intervals after the one before; a "hitch" is a gap of more than 50 ms (which a user sees at
/// any refresh rate).
final class ScrollBench {
    let speed: CGFloat
    var link: CADisplayLink?
    var timer: Timer?
    /// What drove the frames: the display (`"display"`) or, when the display never ticked, a 60 Hz timer (`"timer"`).
    var source = "display"
    private(set) var isRunning = true
    var frameCount: Int { intervals.count }
    private var last: CFTimeInterval?
    private var started: CFTimeInterval?
    private var intervals: [Double] = []
    private var nominal: Double = 1.0 / 60
    private var finishedAt: CFTimeInterval?

    init(speed: CGFloat) { self.speed = speed }

    /// Advance the scroll for the frame at `timestamp`; returns the new offset.
    func advance(to timestamp: CFTimeInterval, nominal: Double, from y: CGFloat, maxY: CGFloat) -> CGFloat {
        if started == nil { started = timestamp }
        if nominal > 0 { self.nominal = nominal }
        var next = y
        if let last {
            intervals.append(timestamp - last)
            next = y + speed * CGFloat(timestamp - last)
        }
        last = timestamp
        if next >= maxY {
            next = maxY
            isRunning = false
            finishedAt = timestamp
        }
        return next
    }

    var json: [String: Any] {
        guard !intervals.isEmpty else { return ["running": isRunning, "frames": 0] }
        let sorted = intervals.sorted()
        func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000 }
        let dropped = intervals.filter { $0 > nominal * 1.5 }.count
        let hitches = intervals.filter { $0 > 0.05 }.count
        let seconds = (finishedAt ?? last ?? 0) - (started ?? 0)
        return [
            "running": isRunning, "frames": intervals.count, "seconds": seconds, "nominalMs": nominal * 1000, "source": source,
            "droppedFrames": dropped, "hitches": hitches, "maxIntervalMs": (sorted.last ?? 0) * 1000, "p95Ms": percentile(0.95), "p50Ms": percentile(0.5),
            "speed": speed,
        ]
    }
}
