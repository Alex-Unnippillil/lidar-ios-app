import Foundation

public extension SIMD2 where Scalar == Double {
    var metres: Double { hypot(x, y) }
    var unit: Self { self / Swift.max(metres, 1e-12) }
    var left: Self { Self(-y, x) }
    func dot(_ p: Self) -> Double { x * p.x + y * p.y }
    /// A positive yaw around project +Y maps +X to -Z.
    func rotated(_ yaw: Double) -> Self {
        self * cos(yaw) - left * sin(yaw)
    }
}

private func edges(_ points: [PlanPoint]) -> [(PlanPoint, PlanPoint)] {
    guard let first = points.first else { return [] }
    return Array(zip(points, points.dropFirst() + [first]))
}

private func projection(_ p: PlanPoint, _ a: PlanPoint, _ b: PlanPoint) -> PlanPoint {
    let line = b - a
    let t = (p - a).dot(line) / max(1e-16, line.dot(line))
    return a + line * max(0, min(t, 1))
}

func gap(_ a: PlanPoint, _ b: PlanPoint, _ c: PlanPoint, _ d: PlanPoint) -> Double {
    let e = b - a, f = d - c
    let det = e.left.dot(f)
    if abs(det) > 1e-12 {
        let t = (c - a).left.dot(f) / det
        let u = (c - a).left.dot(e) / det
        if (0...1).contains(t), (0...1).contains(u) { return 0 }
    }
    return min((a - projection(a, c, d)).metres, (b - projection(b, c, d)).metres,
               (c - projection(c, a, b)).metres, (d - projection(d, a, b)).metres)
}

public enum Footprint {
    public static func area(_ points: [PlanPoint]) -> Double {
        abs(edges(points).reduce(0.0) { $0 + $1.0.left.dot($1.1) }) / 2
    }

    public static func contains(_ p: PlanPoint, in points: [PlanPoint]) -> Bool {
        var inside = false
        for (a, b) in edges(points) {
            if (p - projection(p, a, b)).metres < 1e-7 { return true }
            if (a.y > p.y) != (b.y > p.y), p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y) {
                inside.toggle()
            }
        }
        return inside
    }

    public static func isSimple(_ points: [PlanPoint]) -> Bool {
        guard points.count >= 3, area(points) > 0.0001 else { return false }
        let sides = edges(points)
        for (i, (a, b)) in sides.enumerated() {
            if (a - b).metres < 0.001 { return false }
            for j in (i + 2)..<max(i + 2, sides.count) where !(i == 0 && j == sides.count - 1) {
                if gap(a, b, sides[j].0, sides[j].1) < 1e-7 { return false }
            }
        }
        return true
    }

    /// Joins only unambiguous wall chains. A gap, branch or interior partition leaves area unknown.
    public static func chain(_ walls: [Wall], tolerance: Double = 0.06) -> [PlanPoint] {
        var rest = walls
        guard let start = rest.popLast() else { return [] }
        var outline = [start.start]
        var point = start.end
        while !rest.isEmpty {
            let near = rest.indices.filter { rest[$0].distanceToCorner(point) <= tolerance }
            guard near.count == 1 else { return [] }
            let wall = rest.remove(at: near[0])
            let forward = (wall.start - point).metres < (wall.end - point).metres
            outline.append((point + (forward ? wall.start : wall.end)) / 2)
            point = forward ? wall.end : wall.start
        }
        guard (point - start.start).metres <= tolerance else { return [] }
        outline[0] = (point + start.start) / 2
        return isSimple(outline) ? outline : []
    }
}

public extension Wall {
    var length: Double { (end - start).metres }
    var direction: PlanPoint { (end - start).unit }
    func closest(to p: PlanPoint) -> PlanPoint { projection(p, start, end) }
    func distanceToCorner(_ p: PlanPoint) -> Double { min((start - p).metres, (end - p).metres) }
}

public extension Placement {
    var size: SIMD3<Double> { asset.dimensions * scale }
    var corners: [PlanPoint] {
        let u = PlanPoint(size.x / 2, 0).rotated(yaw)
        let v = PlanPoint(0, size.z / 2).rotated(yaw)
        return [center - u - v, center + u - v, center + u + v, center - u + v]
    }

    /// Envelope-to-envelope distance, including containment and crossing edges.
    func distance(to other: Placement) -> Double {
        let a = corners, b = other.corners
        if Footprint.contains(center, in: b) || Footprint.contains(other.center, in: a) { return 0 }
        var best = Double.infinity
        for (p, q) in edges(a) {
            for (r, s) in edges(b) { best = min(best, gap(p, q, r, s)) }
        }
        return best
    }

    func snapped(to wall: Wall) -> Placement {
        var result = self
        let n = wall.direction.left
        let sign = (center - wall.start).dot(n) < 0 ? -1.0 : 1.0
        let along = max(size.x / 2, min(wall.length - size.x / 2, (center - wall.start).dot(wall.direction)))
        result.center = wall.start + wall.direction * along + n * (sign * (size.z / 2 + RoomDocument.wallDepth / 2))
        result.yaw = -atan2(wall.direction.y, wall.direction.x) + (sign < 0 ? .pi : 0)
        return result
    }
}

public struct PlanClearance: Sendable {
    public var nearestWall: Double?
    public var nearestItem: Double?
    public var outside: Bool?
    public var overlaps: Bool
}

public enum PlanEditError: String, Error, LocalizedError {
    case wall = "Use a wall between 10 cm and 100 m."
    case opening = "This edit leaves an opening outside its wall. Choose another length."
    case crossing = "This edit collapses or crosses the floor boundary. Try another length."
    public var errorDescription: String? { rawValue }
}

public extension RoomDocument {
    static let wallDepth: Double = 0.1
    var boundary: [PlanPoint] { floor.isEmpty ? Footprint.chain(walls) : floor }
    var perimeter: Double? {
        let outline = boundary
        return outline.isEmpty ? nil : edges(outline).reduce(0) { $0 + ($1.1 - $1.0).metres }
    }
    var area: Double? { boundary.isEmpty ? nil : Footprint.area(boundary) }
    var planBounds: (min: PlanPoint, max: PlanPoint) {
        let points = walls.flatMap { [$0.start, $0.end] } + floor + openings.map(\.center)
        guard let initial = points.first else { return (PlanPoint(-1, -1), PlanPoint(1, 1)) }
        var lo = initial, hi = initial
        for p in points {
            lo = PlanPoint(min(lo.x, p.x), min(lo.y, p.y))
            hi = PlanPoint(max(hi.x, p.x), max(hi.y, p.y))
        }
        return (lo, hi)
    }
    var planCenter: PlanPoint { (planBounds.min + planBounds.max) / 2 }
    var insertionPoint: PlanPoint {
        let outline = boundary, bounds = planBounds
        if outline.isEmpty || Footprint.contains(planCenter, in: outline) { return planCenter }
        for i in 1..<10 {
            for j in 1..<10 {
                let p = bounds.min + (bounds.max - bounds.min) * PlanPoint(Double(i), Double(j)) / 10
                if Footprint.contains(p, in: outline) { return p }
            }
        }
        return outline[0]
    }

    func resolvingOpenings() -> RoomDocument {
        var copy = self
        for (i, opening) in openings.enumerated() {
            if walls.contains(where: { $0.id == opening.wallID }) { continue }
            let candidates = walls.filter {
                ($0.closest(to: opening.center) - opening.center).metres < 0.12 &&
                $0.distanceToCorner(opening.center) >= opening.width / 2 - 0.04
            }
            copy.openings[i].wallID = candidates.count == 1 ? candidates[0].id : nil
        }
        if !floor.isEmpty && !Footprint.isSimple(floor) { copy.floor = [] }
        return copy
    }

    func clearance(for placement: Placement) -> PlanClearance {
        let corners = placement.corners, outline = boundary
        let wallGap = walls.map { wall -> Double in
            if Footprint.contains(wall.start, in: corners) { return 0 }
            let distance = edges(corners).map { gap($0, $1, wall.start, wall.end) }.min() ?? 0
            return max(0, distance - Self.wallDepth / 2)
        }.min()
        let itemGap = placements.filter { $0.id != placement.id }.map { $0.distance(to: placement) }.min()
        let outside = outline.isEmpty ? nil : !corners.allSatisfy { Footprint.contains($0, in: outline) }
        return PlanClearance(nearestWall: wallGap, nearestItem: itemGap, outside: outside,
                             overlaps: (wallGap ?? 1) < 1e-7 || (itemGap ?? 1) < 1e-7)
    }

    /// Fix start and move end, incident endpoints and floor corners. Parent openings
    /// retain fractional station, width, height and sill unless the edit would clip them.
    func editingWall(_ id: UUID, length: Double, orthogonal: Bool) throws -> RoomDocument {
        guard let wall = walls.first(where: { $0.id == id }), (0.1...100).contains(length) else {
            throw PlanEditError.wall
        }
        var unit = wall.direction
        if orthogonal {
            unit = abs(unit.x) >= abs(unit.y) ? PlanPoint(unit.x < 0 ? -1 : 1, 0) : PlanPoint(0, unit.y < 0 ? -1 : 1)
        }
        let destination = wall.start + unit * length
        var result = self
        func moved(_ p: PlanPoint) -> PlanPoint { (p - wall.end).metres < 0.06 ? destination : p }
        for (i, before) in walls.enumerated() {
            var after = before
            after.start = moved(before.start)
            after.end = moved(before.end)
            guard before != after else { continue }
            guard after.length >= 0.1 else { throw PlanEditError.crossing }
            after.edited = true
            result.walls[i] = after
            for (j, op) in openings.enumerated() where op.wallID == before.id {
                let t = (op.center - before.start).dot(before.direction) / before.length
                guard min(t, 1 - t) * after.length >= op.width / 2 - 0.001 else { throw PlanEditError.opening }
                result.openings[j].center = after.start + after.direction * (after.length * t)
            }
        }
        if !floor.isEmpty {
            let updated = floor.map(moved)
            result.floor = updated == floor ? Footprint.chain(result.walls) : updated
        }
        if !boundary.isEmpty && !Footprint.isSimple(result.boundary) { throw PlanEditError.crossing }
        return result
    }
}
