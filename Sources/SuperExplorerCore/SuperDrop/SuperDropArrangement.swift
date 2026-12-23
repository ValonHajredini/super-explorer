import Foundation

/// NB10 (rule book §17.2): where a person put a computer on the map. **A place in the room, not in pixels**: `angle` is the direction from this computer
/// in turns clockwise from the top (0…<1) and `distance` is counted in rings (1 = the first ring, 2 = the second, in between is in between), so a place
/// survives a resize of the window and a different number of rings.
public struct SuperDropPlacement: Codable, Equatable, Sendable {
    public var angle: Double
    public var distance: Double

    public init(angle: Double, distance: Double) {
        self.angle = angle
        self.distance = distance
    }
}

/// A point on the map in points, this computer at (0, 0), x to the right, y **down**.
public struct SuperDropPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The geometry and the rules of free places (rule book §17.2–§17.3). Pure: both apps run `samples/placements.json` through it.
/// `shrink` is how much smaller than its own size the first ring is drawn (NB1: 0.88…1, as the window allows); the ring step never shrinks.
public struct SuperDropArrangement: Equatable, Sendable {
    public static let minDistance = 0.5
    public static let maxDistance = 3.0
    /// The first ring's own radii and the step to the next ring (the numbers of NB1's map).
    public static let firstRadii = (x: 160.0, y: 140.0)
    public static let ringStep = (x: 140.0, y: 130.0)
    /// A computer is a block of 150 × 114 (its disc and its two lines of words) whose disc centre is the place: the block runs 38 above and 76 below it.
    public static let nodeSize = (width: 150.0, height: 114.0)
    public static let nodeCentreOffset = 19.0
    /// This computer's own block (disc 96 + its lines) around the middle: x ±75, y −48…129 (the words, and the line that says who can see this Mac, with room to spare).
    public static let meSize = (width: 150.0, height: 177.0)
    public static let meCentre = SuperDropPoint(x: 0, y: 40.5)
    /// Two blocks may overlap by this much (the NB1 ring itself puts neighbours that close): more is a collision.
    public static let tolerance = 20.0
    /// The search for a free place goes in steps of this many points, up to this far from where the computer was dropped.
    public static let searchStep = 10.0
    public static let searchReach = 700.0
    /// One step of the keyboard.
    public static let keyboardStep = 40.0

    public var shrink: Double

    public init(shrink: Double = 1) { self.shrink = min(1, max(0.1, shrink)) }

    public func radii(distance u: Double) -> (x: Double, y: Double) {
        (Self.firstRadii.x * shrink + Self.ringStep.x * (u - 1), Self.firstRadii.y * shrink + Self.ringStep.y * (u - 1))
    }

    public func point(of placement: SuperDropPlacement) -> SuperDropPoint {
        let turn = placement.angle * 2 * .pi
        let r = radii(distance: placement.distance)
        return SuperDropPoint(x: sin(turn) * r.x, y: -cos(turn) * r.y)
    }

    /// The place a point is at (no limits applied). The middle itself is angle 0, distance 0. Both numbers are rounded to 4 decimals.
    public func placement(at point: SuperDropPoint) -> SuperDropPlacement {
        guard point.x != 0 || point.y != 0 else { return SuperDropPlacement(angle: 0, distance: 0) }
        // the ring the point is on: f(u) = (x / rx)² + (y / ry)² − 1 falls as u grows; bisect between "inside the middle" and "far out"
        var low = -2.0
        var high = 12.0
        for _ in 0..<60 {
            let mid = (low + high) / 2
            let r = radii(distance: mid)
            if r.x <= 0 || r.y <= 0 { low = mid; continue }
            let f = (point.x / r.x) * (point.x / r.x) + (point.y / r.y) * (point.y / r.y) - 1
            if f > 0 { low = mid } else { high = mid }
        }
        let u = (low + high) / 2
        let r = radii(distance: u)
        var turn = atan2(point.x / max(r.x, 1e-9), -point.y / max(r.y, 1e-9)) / (2 * .pi)
        if turn < 0 { turn += 1 }
        return SuperDropPlacement(angle: Self.round4(turn.truncatingRemainder(dividingBy: 1)), distance: Self.round4(u))
    }

    /// A placement with the angle in 0…<1 and the distance inside the room that is drawn.
    public func clamped(_ placement: SuperDropPlacement) -> SuperDropPlacement {
        var angle = placement.angle.truncatingRemainder(dividingBy: 1)
        if angle < 0 { angle += 1 }
        if !angle.isFinite { angle = 0 }
        let distance = placement.distance.isFinite ? min(Self.maxDistance, max(Self.minDistance, placement.distance)) : 1
        return SuperDropPlacement(angle: Self.round4(angle), distance: Self.round4(distance))
    }

    static func round4(_ value: Double) -> Double { (value * 10000).rounded() / 10000 }

    // MARK: collisions

    /// Does a computer drawn at `point` collide with this computer's own block or with a computer at one of `others`?
    public func collides(_ point: SuperDropPoint, others: [SuperDropPoint]) -> Bool {
        // no tolerance against this computer's own block: its words (name, system, who can see it) are never drawn over
        let w = (Self.nodeSize.width + Self.meSize.width) / 2
        let h = (Self.nodeSize.height + Self.meSize.height) / 2
        if abs(point.x - Self.meCentre.x) < w, abs(point.y + Self.nodeCentreOffset - Self.meCentre.y) < h { return true }
        return others.contains { Self.blocksCollide(point, $0) }
    }

    /// Two computers' blocks overlap by more than the tolerance in both directions.
    public static func blocksCollide(_ a: SuperDropPoint, _ b: SuperDropPoint) -> Bool {
        abs(a.x - b.x) < nodeSize.width - tolerance && abs(a.y - b.y) < nodeSize.height - tolerance
    }

    /// Where a computer dropped at `wanted` ends up (rule book §17.3): the place itself when it is free (inside the room, clear of this computer and of
    /// every point in `others`), else **the free place nearest to it**: candidates lie on a grid of `searchStep` points round the drop point, nearest first
    /// (ties: smaller y, then smaller x), each turned back into a place and checked again; nothing free within `searchReach` leaves the computer where it was
    /// asked to be, clamped.
    public func settle(_ wanted: SuperDropPlacement, others: [SuperDropPoint]) -> SuperDropPlacement {
        let first = clamped(wanted)
        let origin = point(of: first)
        if !collides(origin, others: others) { return first }
        let reach = Int(Self.searchReach / Self.searchStep)
        var offsets: [(dx: Int, dy: Int)] = []
        for dy in -reach...reach { for dx in -reach...reach where dx != 0 || dy != 0 { offsets.append((dx, dy)) } }
        offsets.sort { a, b in
            let da = a.dx * a.dx + a.dy * a.dy
            let db = b.dx * b.dx + b.dy * b.dy
            if da != db { return da < db }
            if a.dy != b.dy { return a.dy < b.dy }
            return a.dx < b.dx
        }
        for offset in offsets {
            let candidate = SuperDropPoint(x: origin.x + Double(offset.dx) * Self.searchStep, y: origin.y + Double(offset.dy) * Self.searchStep)
            let place = placement(at: candidate)
            guard place.distance >= Self.minDistance, place.distance <= Self.maxDistance else { continue }
            let rounded = clamped(place)
            if !collides(point(of: rounded), others: others) { return rounded }
        }
        return first
    }

    /// One step of the keyboard: the place `Self.keyboardStep` points from where the computer is now in a direction (dx, dy ∈ −1…1 on the screen), then settled.
    public func moved(_ placement: SuperDropPlacement, dx: Double, dy: Double, others: [SuperDropPoint]) -> SuperDropPlacement {
        let here = point(of: placement)
        let target = SuperDropPoint(x: here.x + dx * Self.keyboardStep, y: here.y + dy * Self.keyboardStep)
        return settle(self.placement(at: target), others: others)
    }

    /// The step toward this computer (`closer`) or away from it, along the line from the middle.
    public func steppedAlongRay(_ placement: SuperDropPlacement, closer: Bool, others: [SuperDropPoint]) -> SuperDropPlacement {
        let here = point(of: placement)
        let length = max(1, (here.x * here.x + here.y * here.y).squareRoot())
        let sign = closer ? -1.0 : 1.0
        return moved(placement, dx: sign * here.x / length, dy: sign * here.y / length, others: others)
    }

    // MARK: automatic places (§5) next to hand-placed ones

    /// The point of an automatic slot (§5): its ring is distance ring + 1.
    public func point(ofSlot slot: Int) -> SuperDropPoint {
        let ring = SuperDropMapSlots.position(of: slot).ring
        return point(of: SuperDropPlacement(angle: SuperDropMapSlots.angle(of: slot), distance: Double(ring + 1)))
    }

    /// The lowest slot that is not `taken` and **not too close to a hand-placed computer** (rule book §17.4): a slot whose block would collide with one of
    /// `placed` is skipped, and stays free for the next computer. A slot nobody takes is never given up for good: the check is made again at every call.
    public func nextFreeSlot(taken: Set<Int>, placed: [SuperDropPoint]) -> Int {
        var slot = 0
        while true {
            if !taken.contains(slot), !placed.contains(where: { Self.blocksCollide(point(ofSlot: slot), $0) }) { return slot }
            slot += 1
        }
    }
}
