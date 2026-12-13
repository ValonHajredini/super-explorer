import Darwin
import Foundation

/// The thumbnail service has no UI of its own; this feature only reports what it did to the test driver
/// (`state.features.thumbnails`) so an e2e can assert "the tile got its thumbnail" and a benchmark can read the numbers.
final class ThumbnailsFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.testState.add(
            TestStateContribution(id: "thumbnails") {
                let s = ThumbnailService.shared.stats
                return [
                    "requests": s.requests, "cacheHits": s.cacheHits, "generated": s.generated, "noThumbnail": s.noThumbnail,
                    "cancelled": s.cancelled, "maxConcurrent": ThumbnailService.maxConcurrent, "peakInFlight": s.peakInFlight,
                    "averageGenerationMs": s.generated > 0 ? s.totalGenerationMilliseconds / Double(s.generated) : 0,
                    "cacheLimitMB": ThumbnailService.cacheByteLimit / (1024 * 1024), "residentMB": ProcessMemory.footprintMB,
                ] as [String: Any]
            })
    }
}

/// What the app's memory really costs right now (`phys_footprint`, the number Activity Monitor shows), so a test can see that
/// scrolling through thousands of pictures does not grow it without bound.
nonisolated enum ProcessMemory {
    /// The same figure in bytes; `nil` when the kernel does not answer.
    static var footprintBytes: Int64? {
        let megabytes = footprintMB
        return megabytes < 0 ? nil : Int64(megabytes * 1024 * 1024)
    }
    static var footprintMB: Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / (1024 * 1024) : -1
    }
}
