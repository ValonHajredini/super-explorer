import Foundation

/// A point on the map in metres, `y` growing down (rule book §20.6).
public struct SuperDropMetrePoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
    public var length: Double { hypot(x, y) }
    public func distance(to other: SuperDropMetrePoint) -> Double { hypot(x - other.x, y - other.y) }
}

/// Two points of a layout (by index; the smaller first).
public struct SuperDropIndexPair: Hashable, Sendable {
    public let i: Int
    public let j: Int
    public init(_ a: Int, _ b: Int) {
        i = min(a, b)
        j = max(a, b)
    }
}

/// NB13 (rule book §20.6–§20.8): from distances to a map. Pure and deterministic; the constants are the rule book's and `signal.json` pins them.
public enum SuperDropLayout {
    public static let iterations = 100
    public static let weightFloor = 1.0
    public static let goldenAngle = 2.399963229728653
    public static let moveThreshold = 0.6
    public static let moveRelative = 0.2
    public static let ringBase = 0.5
    public static let ringPerMetre = 0.25
    public static let ringMax = 3.0

    /// Gauss–Jordan with partial pivoting; `nil` for a singular matrix.
    static func invert(_ a: [[Double]]) -> [[Double]]? {
        let n = a.count
        var m = (0..<n).map { i in a[i] + (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        for c in 0..<n {
            var p = c
            for r in c..<n where abs(m[r][c]) > abs(m[p][c]) { p = r }
            m.swapAt(c, p)
            let pivot = m[c][c]
            guard abs(pivot) > 1e-12 else { return nil }
            m[c] = m[c].map { $0 / pivot }
            for r in 0..<n where r != c && m[r][c] != 0 {
                let f = m[r][c]
                let row = m[c]
                m[r] = zip(m[r], row).map { $0 - f * $1 }
            }
        }
        return m.map { Array($0[n...]) }
    }

    /// §20.6: weighted SMACOF, point 0 (me) fixed at the origin, 100 iterations from the golden-angle start. `nil` when the pairs do not join every point to me.
    public static func smacof(count n: Int, deltas: [SuperDropIndexPair: Double], scales: [SuperDropIndexPair: Double] = [:]) -> [SuperDropMetrePoint]? {
        guard n >= 1 else { return nil }
        if n == 1 { return [SuperDropMetrePoint(x: 0, y: 0)] }
        var w: [SuperDropIndexPair: Double] = [:]
        for (key, d) in deltas { w[key] = (scales[key] ?? 1.0) / pow(max(d, weightFloor), 2) }
        func weight(_ i: Int, _ j: Int) -> Double? { w[SuperDropIndexPair(i, j)] }
        func delta(_ i: Int, _ j: Int) -> Double? { deltas[SuperDropIndexPair(i, j)] }
        var pts = [SuperDropMetrePoint(x: 0, y: 0)]
        for k in 1..<n {
            let r = max(delta(0, k) ?? 1.0, 0.5)
            let a = Double(k) * goldenAngle
            pts.append(SuperDropMetrePoint(x: r * cos(a), y: r * sin(a)))
        }
        let m = n - 1
        var v = Array(repeating: Array(repeating: 0.0, count: m), count: m)
        for i in 1..<n {
            for j in 0..<n where j != i {
                let wij = weight(i, j) ?? 0
                v[i - 1][i - 1] += wij
                if j >= 1 { v[i - 1][j - 1] -= wij }
            }
        }
        guard let vinv = invert(v) else { return nil }
        for _ in 0..<iterations {
            var bz = Array(repeating: (0.0, 0.0), count: n)
            for i in 1..<n {
                var sx = 0.0
                var sy = 0.0
                for j in 0..<n {
                    guard j != i, let wij = weight(i, j), let dij = delta(i, j) else { continue }
                    let dx = pts[i].x - pts[j].x
                    let dy = pts[i].y - pts[j].y
                    let dist = hypot(dx, dy)
                    if dist <= 1e-9 { continue }
                    let b = wij * dij / dist
                    sx += b * dx
                    sy += b * dy
                }
                bz[i] = (sx, sy)
            }
            var next = [SuperDropMetrePoint(x: 0, y: 0)]
            for i in 1..<n {
                var x = 0.0
                var y = 0.0
                for j in 1..<n {
                    x += vinv[i - 1][j - 1] * bz[j].0
                    y += vinv[i - 1][j - 1] * bz[j].1
                }
                next.append(SuperDropMetrePoint(x: x, y: y))
            }
            pts = next
        }
        return pts
    }

    /// The points reachable from point 0 through known pairs, ascending.
    public static func connected(count n: Int, pairs: [SuperDropIndexPair]) -> [Int] {
        var seen: Set<Int> = [0]
        var todo = [0]
        while let a = todo.popLast() {
            for p in pairs {
                for (x, y) in [(p.i, p.j), (p.j, p.i)] where x == a && !seen.contains(y) && y < n {
                    seen.insert(y)
                    todo.append(y)
                }
            }
        }
        return seen.sorted()
    }

    // MARK: Procrustes (§20.7)

    /// `p' = k · R(theta) · (x, ±y)`.
    public struct Transform: Equatable, Sendable {
        public var reflect: Bool
        public var theta: Double
        public var scale: Double
        public static let identity = Transform(reflect: false, theta: 0, scale: 1)
        public init(reflect: Bool, theta: Double, scale: Double) {
            self.reflect = reflect
            self.theta = theta
            self.scale = scale
        }

        public func apply(_ p: SuperDropMetrePoint) -> SuperDropMetrePoint {
            let x = p.x
            let y = reflect ? -p.y : p.y
            let c = cos(theta)
            let s = sin(theta)
            return SuperDropMetrePoint(x: scale * (c * x - s * y), y: scale * (s * x + c * y))
        }
    }

    public static func fit(source: [SuperDropMetrePoint], target: [SuperDropMetrePoint], fitScale: Bool, allowReflection: Bool) -> Transform {
        let ss = source.reduce(0.0) { $0 + $1.x * $1.x + $1.y * $1.y }
        guard !source.isEmpty, ss > 1e-12, source.count == target.count else { return .identity }
        let tt = target.reduce(0.0) { $0 + $1.x * $1.x + $1.y * $1.y }
        func one(_ pts: [SuperDropMetrePoint]) -> (Double, Double, Double) {
            var a = 0.0
            var b = 0.0
            for (s, t) in zip(pts, target) {
                a += t.x * s.x + t.y * s.y
                b += s.x * t.y - s.y * t.x
            }
            let theta = atan2(b, a)
            let mm = hypot(a, b)
            let k = fitScale ? mm / ss : 1.0
            return (theta, k, tt - 2 * k * mm + k * k * ss)
        }
        let (t0, k0, r0) = one(source)
        if allowReflection {
            let (t1, k1, r1) = one(source.map { SuperDropMetrePoint(x: $0.x, y: -$0.y) })
            if r1 < r0 - 1e-9 { return Transform(reflect: true, theta: t1, scale: k1) }
        }
        return Transform(reflect: false, theta: t0, scale: k0)
    }

    public static func unit(_ p: SuperDropMetrePoint) -> SuperDropMetrePoint? {
        let n = p.length
        return n > 1e-12 ? SuperDropMetrePoint(x: p.x / n, y: p.y / n) : nil
    }

    /// The direction on the map (y down) of an angle in turns clockwise from the top.
    public static func direction(turns: Double) -> SuperDropMetrePoint {
        SuperDropMetrePoint(x: sin(2 * .pi * turns), y: -cos(2 * .pi * turns))
    }

    // MARK: the map (§20.8)

    /// (angle in turns clockwise from the top, 0…1; distance in rings).
    public static func place(of p: SuperDropMetrePoint) -> (angle: Double, distance: Double) {
        var a = atan2(p.x, -p.y) / (2 * .pi)
        a -= a.rounded(.down)
        return (a, min(ringMax, max(ringBase, ringBase + p.length * ringPerMetre)))
    }

    /// A node moves only when it is further than `limit` metres from where it is shown; a new one is placed.
    public static func threshold<ID: Hashable>(shown: [ID: SuperDropMetrePoint], new: [ID: SuperDropMetrePoint], limit: Double = moveThreshold) -> [ID: SuperDropMetrePoint] {
        var out: [ID: SuperDropMetrePoint] = [:]
        for (id, p) in new {
            if let s = shown[id], p.distance(to: s) <= max(limit, moveRelative * s.length) { out[id] = s } else { out[id] = p }
        }
        return out
    }

    // MARK: everything together

    /// What the app asks for: the layout of the computers that are joined to me through known distances, turned to fit what is already shown
    /// (`shown`, metres, reflection allowed) or, with no earlier layout, the person's anchors (`anchors`: id → angle in turns, reflection only with two or more).
    /// `ids` are the other computers, `me` is the centre. Computers with no known path to me are left out of the answer.
    public static func arrange<ID: Hashable & Comparable>(me: ID, ids: [ID], pairs: [SuperDropPairKeyOf<ID>: Double], shown: [ID: SuperDropMetrePoint],
                                                           anchors: [ID: Double], edgeScales: [SuperDropPairKeyOf<ID>: Double] = [:]) -> [ID: SuperDropMetrePoint] {
        let all = [me] + ids.sorted().filter { $0 != me }
        var index: [ID: Int] = [:]
        for (i, id) in all.enumerated() { index[id] = i }
        var deltas: [SuperDropIndexPair: Double] = [:]
        for (key, d) in pairs { if let i = index[key.a], let j = index[key.b] { deltas[SuperDropIndexPair(i, j)] = d } }
        // NB16 §23.10: a distance that came through other computers counts less (the weight is multiplied by the factor; absent = 1).
        var scales: [SuperDropIndexPair: Double] = [:]
        for (key, f) in edgeScales { if let i = index[key.a], let j = index[key.b] { scales[SuperDropIndexPair(i, j)] = f } }
        let reach = connected(count: all.count, pairs: Array(deltas.keys))
        guard reach.count >= 2 else { return [:] }
        var map: [Int: Int] = [:]
        for (new, old) in reach.enumerated() { map[old] = new }
        var sub: [SuperDropIndexPair: Double] = [:]
        var subScales: [SuperDropIndexPair: Double] = [:]
        for (key, d) in deltas { if let a = map[key.i], let b = map[key.j] { sub[SuperDropIndexPair(a, b)] = d; if let f = scales[key] { subScales[SuperDropIndexPair(a, b)] = f } } }
        guard let raw = smacof(count: reach.count, deltas: sub, scales: subScales) else { return [:] }
        var points: [ID: SuperDropMetrePoint] = [:]
        for (new, old) in reach.enumerated() where old != 0 { points[all[old]] = raw[new] }
        // turn to what is shown
        let common = points.keys.filter { shown[$0] != nil }.sorted()
        if common.count >= 1 {
            let t = fit(source: common.map { points[$0]! }, target: common.map { shown[$0]! }, fitScale: false, allowReflection: true)
            return points.mapValues { t.apply($0) }
        }
        let anchored = anchors.keys.filter { points[$0] != nil }.sorted()
        if !anchored.isEmpty {
            let src = anchored.compactMap { id in unit(points[id]!) }
            if src.count == anchored.count {
                let t = fit(source: src, target: anchored.map { direction(turns: anchors[$0]!) }, fitScale: false, allowReflection: anchored.count >= 2)
                return points.mapValues { t.apply($0) }
            }
        }
        return points
    }
}

/// A pair of computers of any ID type.
public struct SuperDropPairKeyOf<ID: Hashable & Comparable>: Hashable {
    public let a: ID
    public let b: ID
    public init(_ x: ID, _ y: ID) {
        a = min(x, y)
        b = max(x, y)
    }
}
