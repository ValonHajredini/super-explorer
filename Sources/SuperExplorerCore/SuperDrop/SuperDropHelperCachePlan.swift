import Foundation

// NB15 (rule book §22.5): what the app does with the helper's cache. Pure; the app only applies the answer to the map.
//
// * A computer the helper saw within a minute is drawn at once (`live`, "fromHelper" in the test state) until the app's OWN discovery has answered; then the
//   discovery confirms it (it is announcing: the ordinary path draws it) or greys it (it is not: `grey`, with the helper's time as "last seen").
// * An older one the person still trusts is `grey` from the start.
// * A computer nobody trusts now (stopped being trusted or blocked since the helper wrote the file), this Mac itself and a damaged ID are never drawn.
// * Nothing is ever sent to a cached computer: the map's send path waits for a live, TLS-checked endpoint (§22.5).

public struct SuperDropCachePlan: Equatable, Sendable {
    /// Drawn now as if the network had just said so; no endpoint.
    public var live: [SuperDropHelperCacheEntry] = []
    /// Drawn grey with "last seen" = the entry's `seen`.
    public var grey: [SuperDropHelperCacheEntry] = []

    public init(live: [SuperDropHelperCacheEntry] = [], grey: [SuperDropHelperCacheEntry] = []) {
        self.live = live
        self.grey = grey
    }

    public static func make(
        cache: SuperDropHelperCache, me: String, isTrusted: (String) -> Bool, isBlocked: (String) -> Bool, now: Double, discoveryConfirmed: Bool
    ) -> SuperDropCachePlan {
        var plan = SuperDropCachePlan()
        for entry in cache.entries where entry.id != me && SuperDropID.parse(entry.id) != nil {
            guard isTrusted(entry.id), !isBlocked(entry.id) else { continue }
            switch SuperDropHelperCache.drawing(of: entry, now: now) {
            case .live: if discoveryConfirmed { plan.grey.append(entry) } else { plan.live.append(entry) }
            case .grey: plan.grey.append(entry)
            case .gone: continue
            }
        }
        return plan
    }
}
