import Foundation

/// A tiny in-memory event log for debugging timing-dependent behaviour without the cost (and the changed timing) of
/// writing to stderr. `E2ETrace.note("…")` anywhere on the main actor; the driver's `state` answer carries the last
/// 200 lines under `app.trace`. Cheap enough to leave calls in while investigating, but remove them afterwards.
enum E2ETrace {
    private(set) static var lines: [String] = []

    static func note(_ text: @autoclosure () -> String) {
        guard AppServices.shared.environment.isE2E else { return }
        lines.append(String(format: "%.3f ", ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1000)) + text())
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
    }
}
