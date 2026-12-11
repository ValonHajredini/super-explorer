import AppKit

/// E2E only: how long the main thread stayed busy without going back to wait for events — what a user sees as a frozen frame
/// (Core Animation commits a frame when the run loop is about to wait, so a stretch that never waits shows nothing new).
/// A run-loop observer notes when the main run loop wakes up and when it is about to sleep again; `longestMs` is the longest
/// stretch since the last `reset()`, `overFrame` how many stretches took longer than one 60 Hz frame. The test driver's own
/// answers run on the main thread too, so they are part of what is measured (a light `state` costs well under a frame).
enum MainThreadStalls {
    private nonisolated(unsafe) static var observer: CFRunLoopObserver?
    private nonisolated(unsafe) static var wokeAt: CFAbsoluteTime = 0
    private(set) nonisolated(unsafe) static var longestMs: Double = 0
    private(set) nonisolated(unsafe) static var overFrame = 0
    static let frameMs = 1000.0 / 60

    static func start() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        // runs on the main thread only (it is added to the main run loop), in every mode — also inside event-tracking loops
        let created = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { _, activity in
            let now = CFAbsoluteTimeGetCurrent()
            if activity == .afterWaiting {
                wokeAt = now
            } else if wokeAt > 0 {
                let ms = (now - wokeAt) * 1000
                if ms > longestMs { longestMs = ms }
                if ms > frameMs { overFrame += 1 }
                wokeAt = 0
            }
        }
        observer = created
        CFRunLoopAddObserver(CFRunLoopGetMain(), created, .commonModes)
    }

    static func reset() {
        longestMs = 0
        overFrame = 0
    }
}
