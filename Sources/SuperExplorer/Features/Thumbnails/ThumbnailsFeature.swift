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
                ] as [String: Any]
            })
    }
}
