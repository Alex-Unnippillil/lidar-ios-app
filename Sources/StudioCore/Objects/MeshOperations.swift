import Foundation

public enum ObjectError: LocalizedError {
    case noFaces, malformed, limit, emptyCrop, invalidTolerance, cannotExport, lowSpace, ambiguous
    public var errorDescription: String? {
        switch self {
        case .noFaces: return "There are no usable faces. Try another scan or file."
        case .malformed: return "Check the file. Import requires a complete binary STL in millimetres with finite, nondegenerate triangles."
        case .limit: return "Use a smaller scan. The editor supports up to 300,000 triangles and 1 million vertices."
        case .emptyCrop: return "The selection removes all faces. Widen the crop or decrease the clearance."
        case .invalidTolerance: return "Enter a positive value within the displayed range."
        case .cannotExport: return "Invalid geometry. Try cleanup and review the topology before exporting."
        case .lowSpace: return "Free some device storage and try exporting again."
        case .ambiguous: return "Cannot orient this surface consistently. Clean duplicate faces or rescan the junctions."
        }
    }
}

typealias Point3 = SIMD3<Double>
typealias Face = SIMD3<UInt32>

func cross3(_ a: Point3, _ b: Point3) -> Point3 {
    Point3(a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x)
}

func dot3(_ a: Point3, _ b: Point3) -> Double {
    a.x*b.x + a.y*b.y + a.z*b.z
}

func squared3(_ a: Point3) -> Double { dot3(a, a) }

func finite3(_ p: SIMD3<Float>) -> Bool {
    p.x.isFinite && p.y.isFinite && p.z.isFinite
}

func faceKey(_ f: Face) -> Face {
    let a = min(f.x, f.y, f.z), c = max(f.x, f.y, f.z)
    return Face(a, f.x ^ f.y ^ f.z ^ a ^ c, c)
}

func edgeKey(_ a: UInt32, _ b: UInt32) -> UInt64 {
    (UInt64(min(a,b)) << 32) | UInt64(max(a,b))
}

extension TriangleMesh {
    func checkBudget() throws {
        guard indices.count <= 900_000 && positions.count <= 1_000_000 else { throw ObjectError.limit }
    }

    func face(_ offset: Int) -> Face {
        Face(indices[offset], indices[offset+1], indices[offset+2])
    }

    func valid(_ f: Face) -> Bool {
        for k in 0..<3 {
            guard Int(f[k]) < positions.count, finite3(positions[Int(f[k])]) else { return false }
        }
        return true
    }

    func normal(_ f: Face) -> Point3 {
        let a = Point3(positions[Int(f.x)])
        return cross3(Point3(positions[Int(f.y)]) - a, Point3(positions[Int(f.z)]) - a)
    }
}

public struct ObjectBounds: Sendable, Equatable {
    public var low: SIMD3<Float>
    public var high: SIMD3<Float>
    public var size: SIMD3<Float> { high - low }
    public var center: SIMD3<Float> { low + size * 0.5 }

    public init(low: SIMD3<Float>, high: SIMD3<Float>) {
        self.low = low
        self.high = high
    }

    public init?(_ mesh: TriangleMesh) {
        var lo = SIMD3<Float>(repeating: .infinity)
        var hi = -lo
        for index in mesh.indices where Int(index) < mesh.positions.count {
            let p = mesh.positions[Int(index)]
            guard finite3(p) else { continue }
            for k in 0..<3 {
                lo[k] = min(lo[k], p[k])
                hi[k] = max(hi[k], p[k])
            }
        }
        guard finite3(hi - lo) else { return nil }
        self.init(low: lo, high: hi)
    }

    public func contains(_ p: SIMD3<Float>) -> Bool {
        (0..<3).allSatisfy { low[$0] <= p[$0] && p[$0] <= high[$0] }
    }
}

public struct MeshChange: Sendable {
    public let mesh: TriangleMesh
    /// Maximum displacement of surviving vertices. Never an estimate of surface error.
    public let maxDisplacement: Double
}

/// Editing is explicit. No implicit filling, inferred underside, component deletion or smoothing.
public enum MeshPreparation {
    /// Keep whole triangles only. The crop is intentionally open at every new boundary.
    public static func crop(_ mesh: TriangleMesh, to box: ObjectBounds) throws -> TriangleMesh {
        try mesh.checkBudget()
        var retained = [UInt32]()
        for i in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i)
            guard mesh.valid(f) else { throw ObjectError.cannotExport }
            if (0..<3).allSatisfy({ box.contains(mesh.positions[Int(f[$0])]) }) {
                retained.append(contentsOf: [f.x, f.y, f.z])
            }
        }
        guard !retained.isEmpty else { throw ObjectError.emptyCrop }
        return compact(positions: mesh.positions, indices: retained)
    }

    static func compact(positions: [SIMD3<Float>], indices: [UInt32]) -> TriangleMesh {
        var points = [SIMD3<Float>](), ids = [UInt32]()
        var remap = [UInt32](repeating: .max, count: positions.count)
        for index in indices {
            let old = Int(index)
            if remap[old] == .max {
                remap[old] = UInt32(points.count)
                points.append(positions[old])
            }
            ids.append(remap[old])
        }
        return TriangleMesh(positions: points, indices: ids)
    }

    /// Greedy nearest representative within a metric radius. Search adjacent cells to
    /// avoid splitting seams on voxel boundaries. Never chain displacements.
    public static func clean(_ mesh: TriangleMesh, weldMetres radius: Double = 0) throws -> MeshChange {
        try mesh.checkBudget()
        guard radius == 0 || (0.000001...0.01).contains(radius) else { throw ObjectError.invalidTolerance }
        var remap = [UInt32](repeating: .max, count: mesh.positions.count)
        var exact = [SIMD3<Float>: UInt32]()
        var cells = [SIMD3<Int32>: [UInt32]]()
        var shift = 0.0
        var points = [SIMD3<Float>]()
        var ids = [UInt32]()
        var faces = Set<Face>()

        func index(for vertex: UInt32) throws -> UInt32 {
            if remap[Int(vertex)] != .max { return remap[Int(vertex)] }
            let p = mesh.positions[Int(vertex)]
            var selected = UInt32(points.count)
            if radius == 0 {
                if let prior = exact[p] { selected = prior } else { exact[p] = selected }
            } else {
                let q = Point3(p) / radius
                guard (0..<3).allSatisfy({ abs(q[$0]) < 2_000_000_000 }) else { throw ObjectError.invalidTolerance }
                let cell = SIMD3<Int32>(Int32(floor(q.x)), Int32(floor(q.y)), Int32(floor(q.z)))
                var best = radius * radius
                for dx in Int32(-1)...1 {
                    for dy in Int32(-1)...1 {
                        for dz in Int32(-1)...1 {
                            guard let nearby = cells[cell &+ SIMD3(dx, dy, dz)] else { continue }
                            for id in nearby {
                                let d = squared3(Point3(p) - Point3(points[Int(id)]))
                                if d < best || (d == best && id < selected) { best = d; selected = id }
                            }
                        }
                    }
                }
                if selected == UInt32(points.count) {
                    cells[cell, default: []].append(selected)
                } else { shift = max(shift, sqrt(best)) }
            }
            if selected == UInt32(points.count) { points.append(p) }
            remap[Int(vertex)] = selected
            return selected
        }

        for i in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i)
            guard mesh.valid(f), squared3(mesh.normal(f)) > 1e-30 else { continue }
            let g = try Face(index(for: f.x), index(for: f.y), index(for: f.z))
            let a = Point3(points[Int(g.x)]), b = Point3(points[Int(g.y)]), c = Point3(points[Int(g.z)])
            guard squared3(cross3(b-a, c-a)) > 1e-30, faces.insert(faceKey(g)).inserted else { continue }
            ids.append(contentsOf: [g.x,g.y,g.z])
        }
        guard !ids.isEmpty else { throw ObjectError.noFaces }
        return MeshChange(mesh: compact(positions: points, indices: ids), maxDisplacement: shift)
    }

    /// Single damped Laplacian pass. Pin every rim, junction, and crease above 30 degrees.
    public static func smooth(_ mesh: TriangleMesh, limitMetres: Double) throws -> MeshChange {
        try mesh.checkBudget()
        guard (0.000001...0.005).contains(limitMetres) else { throw ObjectError.invalidTolerance }
        guard mesh.indices.count.isMultiple(of: 3) else { throw ObjectError.cannotExport }
        var edgeNormals = [UInt64: Point3]()
        var pinned = Set<UInt32>()
        var sums = [Point3](repeating: .zero, count: mesh.positions.count)
        var counts = [Int](repeating: 0, count: mesh.positions.count)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i)
            guard mesh.valid(f) else { throw ObjectError.cannotExport }
            let n = mesh.normal(f)
            guard squared3(n) > 1e-30 else { throw ObjectError.cannotExport }
            let unit = n / sqrt(squared3(n))
            for k in 0..<3 {
                let a = f[k], b = f[(k+1)%3], key = edgeKey(a, b)
                if let other = edgeNormals[key] {
                    if dot3(unit, other) < 0.8660254 { pinned.insert(a); pinned.insert(b) }
                    edgeNormals[key] = .zero
                } else { edgeNormals[key] = unit }
                sums[Int(a)] += Point3(mesh.positions[Int(b)])
                counts[Int(a)] += 1
                sums[Int(b)] += Point3(mesh.positions[Int(a)])
                counts[Int(b)] += 1
            }
        }
        for (key, normal) in edgeNormals where normal != .zero {
            pinned.insert(UInt32(key >> 32))
            pinned.insert(UInt32(truncatingIfNeeded: key))
        }
        var result = mesh
        var shift = 0.0
        for i in mesh.positions.indices where counts[i] > 0 && !pinned.contains(UInt32(i)) {
            let p = Point3(mesh.positions[i])
            let delta = (sums[i] / Double(counts[i]) - p) * 0.25
            let distance = sqrt(squared3(delta))
            guard distance > 0 else { continue }
            result.positions[i] = SIMD3<Float>(p + delta * min(1, limitMetres / distance))
            shift = max(shift, sqrt(squared3(Point3(result.positions[i]) - p)))
        }
        return MeshChange(mesh: result, maxDisplacement: shift)
    }

    public static func scale(_ mesh: TriangleMesh, by factor: Float) throws -> TriangleMesh {
        try mesh.checkBudget()
        guard (0.01...100).contains(factor), let bounds = ObjectBounds(mesh) else { throw ObjectError.invalidTolerance }
        var result = mesh
        for i in mesh.positions.indices {
            let p = (mesh.positions[i] - bounds.center) * factor + bounds.center
            guard finite3(p) else { throw ObjectError.cannotExport }
            result.positions[i] = p
        }
        return result
    }

    public static func flipWinding(_ mesh: TriangleMesh) throws -> TriangleMesh {
        try mesh.checkBudget()
        guard mesh.indices.count.isMultiple(of: 3) else { throw ObjectError.cannotExport }
        var result = mesh
        for i in stride(from: 0, to: result.indices.count, by: 3) { result.indices.swapAt(i+1, i+2) }
        return result
    }
}
