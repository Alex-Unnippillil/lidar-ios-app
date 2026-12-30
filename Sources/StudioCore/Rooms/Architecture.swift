import Foundation

public extension RoomDocument {
    static var example: RoomDocument {
        let outline: [PlanPoint] = [.zero, .init(5.2, 0), .init(5.2, 3.1),
                                    .init(3.2, 3.1), .init(3.2, 4.5), .init(0, 4.5)]
        let sides = outline.indices.map {
            Wall(start: outline[$0], end: outline[($0 + 1) % outline.count], height: 2.6, confidence: "example")
        }
        let entry = Opening(kind: .door, wallID: sides[4].id, center: PlanPoint(1, 4.5),
                            width: 0.9, height: 2.1, sill: 0, confidence: "example")
        let window = Opening(kind: .window, wallID: sides[0].id, center: PlanPoint(2.6, 0),
                             width: 1.8, height: 1.3, sill: 0.85, confidence: "example")
        let sofa = Placement(asset: FurnitureAsset.catalog[0], center: PlanPoint(2.6, 0.65))
        let table = Placement(asset: FurnitureAsset.catalog[1], center: PlanPoint(2.6, 2.2))
        return RoomDocument(name: "Example lounge", walls: sides, openings: [entry, window],
                            floor: outline, placements: [sofa, table])
    }

    /// Subdivide at each aperture edge, then emit only the filled vertical intervals.
    /// Overlapping cuts are merged. No door swing or glazing is inferred.
    func wallBlocks(for wall: Wall) -> [PlanBlock] {
        let cuts = openings.filter { $0.wallID == wall.id }.map { op -> (Double, Double, Double, Double) in
            let station = (op.center - wall.start).dot(wall.direction)
            return (max(0, station - op.width / 2), min(wall.length, station + op.width / 2),
                    max(0, op.sill), min(wall.height, op.sill + op.height))
        }.filter { $0.0 < $0.1 && $0.2 < $0.3 }
        let stations = Set([0, wall.length] + cuts.flatMap { [$0.0, $0.1] }).sorted()
        let yaw = -atan2(wall.direction.y, wall.direction.x)
        var blocks: [PlanBlock] = []
        for (left, right) in zip(stations, stations.dropFirst()) {
            let mid = (left + right) / 2
            let center = wall.start + wall.direction * mid
            func fill(_ lower: Double, _ upper: Double) {
                guard upper - lower > 0.0001, right - left > 0.0001 else { return }
                blocks.append(PlanBlock(origin: .init(center.x, elevation + (lower + upper) / 2, center.y),
                                        size: .init(right - left, upper - lower, Self.wallDepth),
                                        yaw: yaw, color: .init(0.82, 0.86, 0.86)))
            }
            var bottom = 0.0
            for cut in cuts.filter({ $0.0 <= mid && mid < $0.1 }).sorted(by: { $0.2 < $1.2 }) {
                fill(bottom, cut.2)
                bottom = max(bottom, cut.3)
            }
            fill(bottom, wall.height)
        }
        return blocks
    }

    var designBlocks: [PlanBlock] {
        var result = walls.flatMap { wallBlocks(for: $0) }
        for item in placements {
            for part in item.asset.parts {
                let center = item.center + PlanPoint(part.origin.x, part.origin.z).rotated(item.yaw) * item.scale
                let y = elevation + part.origin.y * item.scale
                result.append(PlanBlock(origin: .init(center.x, y, center.y), size: part.size * item.scale,
                                        yaw: item.yaw, color: part.color))
            }
        }
        return result
    }
}

public struct PlanBlock: Sendable {
    public let origin: SIMD3<Double>
    public let size: SIMD3<Double>
    public let yaw: Double
    public let color: SIMD3<Double>
}

public extension FurnitureAsset {
    static var catalog: [FurnitureAsset] {
        [
            FurnitureAsset(id: "sofa", name: "Sofa", dimensions: .init(2.1, 0.82, 0.9), license: "CC0", verified: true),
            FurnitureAsset(id: "coffee", name: "Coffee table", dimensions: .init(1.1, 0.4, 0.65), license: "CC0", verified: true),
            FurnitureAsset(id: "chair", name: "Chair", dimensions: .init(0.48, 0.86, 0.52), license: "CC0", verified: true),
            FurnitureAsset(id: "desk", name: "Desk", dimensions: .init(1.4, 0.75, 0.7), license: "CC0", verified: true),
            FurnitureAsset(id: "bed", name: "Double bed", dimensions: .init(1.52, 0.98, 2.1), license: "CC0", verified: true),
            FurnitureAsset(id: "cabinet", name: "Sideboard", dimensions: .init(1.65, 0.9, 0.42), license: "CC0", verified: true)
        ]
    }

    /// Original measured-envelope primitives. The origin is centered on the base.
    var parts: [PlanBlock] {
        let w = dimensions.x, h = dimensions.y, d = dimensions.z
        let oak = SIMD3(0.64, 0.41, 0.22), linen = SIMD3(0.74, 0.77, 0.76)
        let teal = SIMD3(0.09, 0.41, 0.42), ink = SIMD3(0.12, 0.18, 0.22)
        var parts: [PlanBlock] = []
        func box(_ x: Double, _ y: Double, _ z: Double, _ dx: Double, _ dy: Double, _ dz: Double, _ color: SIMD3<Double>) {
            parts.append(PlanBlock(origin: .init(x, y, z), size: .init(dx, dy, dz), yaw: 0, color: color))
        }
        func legs(_ height: Double) {
            for sx in [-1.0, 1.0] {
                for sz in [-1.0, 1.0] {
                    box(sx * (w / 2 - 0.05), height / 2, sz * (d / 2 - 0.05), 0.05, height, 0.05, ink)
                }
            }
        }
        switch id {
        case "chair", "sofa":
            let chair = id == "chair"
            let t = chair ? 0.05 : 0.32
            legs(0.45 - t)
            box(0, 0.45 - t / 2, 0, w, t, d, teal)
            box(0, (h + 0.45) / 2, -d * 0.4, w, h - 0.45, d * 0.2, teal)
            if !chair {
                for x in [-1.0, 1.0] { box(x * (w / 2 - 0.08), 0.55, d * 0.1, 0.16, 0.2, d * 0.8, teal) }
            }
        case "desk", "coffee":
            legs(h - 0.06)
            box(0, h - 0.03, 0, w, 0.06, d, oak)
        case "bed":
            box(0, 0.16, 0, w, 0.32, d, oak)
            box(0, (h + 0.32) / 2, -d / 2 + 0.05, w, h - 0.32, 0.1, oak)
            box(0, 0.44, 0.05, w, 0.24, d - 0.1, linen)
        case "cabinet":
            legs(0.12)
            box(0, (h + 0.12) / 2, 0, w, h - 0.12, d, oak)
        default:
            box(0, h / 2, 0, w, h, d, ink)
        }
        return parts
    }
}

public extension Footprint {
    /// Ear clipping for a simple polygon in XZ. Clockwise winding in plan gives upward normals.
    static func triangles(_ points: [PlanPoint]) -> [UInt32] {
        guard isSimple(points) else { return [] }
        let area = points.indices.reduce(0.0) { $0 + points[$1].left.dot(points[($1 + 1) % points.count]) }
        var order = Array(points.indices)
        if area > 0 { order.reverse() }
        var triangles: [UInt32] = []
        while order.count > 2 {
            var removed = false
            for i in order.indices {
                let a = order[(i + order.count - 1) % order.count], b = order[i], c = order[(i + 1) % order.count]
                let turn = (points[b] - points[a]).left.dot(points[c] - points[a])
                if abs(turn) < 1e-12 {
                    order.remove(at: i)
                    removed = true
                    break
                }
                if turn > 0 { continue }
                let candidate = [points[a], points[b], points[c]]
                if order.contains(where: { $0 != a && $0 != b && $0 != c && contains(points[$0], in: candidate) }) { continue }
                triangles += [UInt32(a), UInt32(b), UInt32(c)]
                order.remove(at: i)
                removed = true
                break
            }
            if !removed { return [] }
        }
        return triangles
    }
}
