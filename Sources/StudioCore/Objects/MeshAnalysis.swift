import Foundation

public struct MeshValidationReport: Sendable {
    public private(set) var nonfiniteVertices = 0
    public private(set) var invalidIndices = 0
    public private(set) var degenerateFaces = 0
    public private(set) var duplicateFaces = 0
    public private(set) var boundaryEdges = 0
    public private(set) var nonmanifoldEdges = 0
    public private(set) var nonmanifoldVertices = 0
    public private(set) var inconsistentEdges = 0
    public private(set) var components = 0
    public private(set) var intersectionPairs = 0
    public private(set) var intersectionTestComplete = false
    public private(set) var signedVolume: Double?

    public var cleanFaces: Bool {
        nonfiniteVertices + invalidIndices + degenerateFaces + duplicateFaces == 0
    }

    /// Only a geometric screen. Passing says nothing about the object, printer or material.
    public var passesScreen: Bool {
        cleanFaces && components == 1 && boundaryEdges == 0 && nonmanifoldEdges == 0 &&
        nonmanifoldVertices == 0 && inconsistentEdges == 0 && intersectionTestComplete &&
        intersectionPairs == 0 && (signedVolume ?? 0) > 0
    }

    private struct EdgeRecord {
        var corner: Int
        var count = 1
    }

    public init(mesh: TriangleMesh) throws {
        try mesh.checkBudget()
        try Task.checkCancellation()
        nonfiniteVertices = mesh.positions.lazy.filter { !finite3($0) }.count
        invalidIndices = mesh.indices.lazy.filter { Int($0) >= mesh.positions.count }.count
        invalidIndices += mesh.indices.count % 3

        var triangles = [Face](), seen = Set<Face>()
        var volume = 0.0
        let origin = Point3(ObjectBounds(mesh)?.center ?? .zero)
        for i in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i)
            guard mesh.valid(f) else { continue }
            let n = mesh.normal(f)
            guard squared3(n) > 1e-30 else { degenerateFaces += 1; continue }
            guard seen.insert(faceKey(f)).inserted else { duplicateFaces += 1; continue }
            triangles.append(f)
            volume += dot3(Point3(mesh.positions[Int(f.x)]) - origin, n) / 6
        }

        // Components join along edges. A separate union of corners tracks disjoint
        // fans incident to one vertex (the bow-tie case escaped by edge counts).
        var shells = DisjointSets(triangles.count)
        var fans = DisjointSets(triangles.count * 3)
        var edges = [UInt64: EdgeRecord]()
        var badVertices = Set<UInt32>()
        for (faceIndex, f) in triangles.enumerated() {
            if faceIndex % 1024 == 0 { try Task.checkCancellation() }
            for k in 0..<3 {
                let next = (k + 1) % 3
                let a = f[k], b = f[next], key = edgeKey(a,b)
                let first = faceIndex * 3 + k, second = faceIndex * 3 + next
                if var record = edges[key] {
                    let prior = record.corner, priorFace = prior / 3
                    let priorNext = priorFace * 3 + (prior % 3 + 1) % 3
                    let parallel = triangles[priorFace][prior % 3] == a
                    shells.join(faceIndex, priorFace)
                    fans.join(first, parallel ? prior : priorNext)
                    fans.join(second, parallel ? priorNext : prior)
                    if record.count == 1 && parallel { inconsistentEdges += 1 }
                    if record.count == 2 {
                        nonmanifoldEdges += 1
                        badVertices.insert(a)
                        badVertices.insert(b)
                    }
                    record.count += 1
                    edges[key] = record
                } else { edges[key] = EdgeRecord(corner: first) }
            }
        }
        boundaryEdges = edges.values.lazy.filter { $0.count == 1 }.count
        var fan = [Int](repeating: -1, count: mesh.positions.count)
        for (i, f) in triangles.enumerated() {
            for k in 0..<3 {
                let v = Int(f[k]), group = fans.root(i*3+k)
                if fan[v] != -1 && fan[v] != group { badVertices.insert(f[k]) }
                fan[v] = group
            }
        }
        nonmanifoldVertices = badVertices.count
        components = shells.groups
        if cleanFaces && components == 1 && boundaryEdges + nonmanifoldEdges + nonmanifoldVertices + inconsistentEdges == 0 {
            signedVolume = volume
        }
        let result = try intersectionCount(triangles, mesh.positions)
        intersectionPairs = result.count
        intersectionTestComplete = result.complete
    }
}

private struct DisjointSets {
    private var parent: [Int]
    private var size: [Int]
    var groups: Int

    init(_ count: Int) {
        parent = Array(0..<count)
        size = [Int](repeating: 1, count: count)
        groups = count
    }

    mutating func root(_ id: Int) -> Int {
        var current = id
        while parent[current] != current {
            parent[current] = parent[parent[current]]
            current = parent[current]
        }
        return current
    }

    mutating func join(_ a: Int, _ b: Int) {
        var x = root(a), y = root(b)
        guard x != y else { return }
        if size[x] < size[y] { swap(&x, &y) }
        parent[y] = x
        size[x] += size[y]
        groups -= 1
    }
}

extension MeshPreparation {
    /// Keep the largest edge-connected component by area, never by sample density.
    /// This explicit, undoable operation can also remove intended separate parts.
    public static func largestPiece(_ mesh: TriangleMesh) throws -> TriangleMesh {
        try mesh.checkBudget()
        guard !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3) else { throw ObjectError.noFaces }
        let count = mesh.indices.count / 3
        var sets = DisjointSets(count)
        var edges = [UInt64: Int]()
        for i in 0..<count {
            if i % 1024 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i * 3)
            guard mesh.valid(f) else { throw ObjectError.cannotExport }
            for k in 0..<3 {
                let key = edgeKey(f[k], f[(k+1)%3])
                if let prior = edges[key] { sets.join(prior, i) } else { edges[key] = i }
            }
        }
        var areas = [Double](repeating: 0, count: count)
        for i in 0..<count {
            areas[sets.root(i)] += sqrt(squared3(mesh.normal(mesh.face(i*3)))) * 0.5
        }
        guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else {
            throw ObjectError.noFaces
        }
        var ids = [UInt32]()
        for i in 0..<count where sets.root(i) == best {
            ids.append(contentsOf: mesh.indices[(i*3)..<(i*3+3)])
        }
        return compact(positions: mesh.positions, indices: ids)
    }

    /// Propagate relative orientation, changing the fewest triangles per component.
    /// Deliberately leave the choice of inward/outward orientation to the operator.
    public static func alignWinding(_ mesh: TriangleMesh) throws -> TriangleMesh {
        try mesh.checkBudget()
        guard !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3) else { throw ObjectError.noFaces }
        let count = mesh.indices.count / 3
        var adjacent = [SIMD3<Int32>](repeating: .zero, count: count)
        var edges = [UInt64: Int]()
        for i in 0..<count {
            if i % 1024 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i*3)
            guard mesh.valid(f), squared3(mesh.normal(f)) > 1e-30 else { throw ObjectError.cannotExport }
            for k in 0..<3 {
                let key = edgeKey(f[k], f[(k+1)%3])
                if let prior = edges[key] {
                    guard prior >= 0 else { throw ObjectError.ambiguous }
                    let sign: Int32 = mesh.indices[prior] == f[k] ? -1 : 1
                    adjacent[i][k] = sign * Int32(prior/3 + 1)
                    adjacent[prior/3][prior%3] = sign * Int32(i + 1)
                    edges[key] = -1
                } else { edges[key] = i*3+k }
            }
        }
        var output = mesh
        var parity = [Int](repeating: 0, count: count)
        for seed in 0..<count where parity[seed] == 0 {
            var queue = [seed], current = 0, balance = 1
            parity[seed] = 1
            while current < queue.count {
                if current % 1024 == 0 { try Task.checkCancellation() }
                let i = queue[current]
                current += 1
                for k in 0..<3 where adjacent[i][k] != 0 {
                    let entry = Int(adjacent[i][k])
                    let other = abs(entry) - 1
                    let expected = parity[i] * (entry < 0 ? -1 : 1)
                    if parity[other] == 0 {
                        parity[other] = expected
                        balance += expected
                        queue.append(other)
                    } else if parity[other] != expected { throw ObjectError.ambiguous }
                }
            }
            for i in queue where parity[i] == (balance < 0 ? 1 : -1) {
                output.indices.swapAt(i*3+1, i*3+2)
            }
        }
        return output
    }
}

private struct FaceBox {
    var f: Face
    var lo: SIMD3<Float>
    var hi: SIMD3<Float>

    init(_ face: Face, _ points: [SIMD3<Float>]) {
        f = face
        let a = points[Int(face.x)], b = points[Int(face.y)], c = points[Int(face.z)]
        lo = a
        hi = a
        for k in 0..<3 {
            lo[k] = min(a[k], b[k], c[k])
            hi[k] = max(a[k], b[k], c[k])
        }
    }

    func overlaps(_ other: FaceBox) -> Bool {
        for k in 0..<3 where lo[k] > other.hi[k] || hi[k] < other.lo[k] { return false }
        return true
    }
}

/// Sweep then separating-axis tests. Stop pathological quadratic work and surface
/// partial results. A complete pass is still a floating-point screen, not a proof.
private func intersectionCount(_ faces: [Face], _ points: [SIMD3<Float>]) throws -> (count: Int, complete: Bool) {
    var boxes = faces.map { FaceBox($0, points) }
    boxes.sort { $0.lo.x < $1.lo.x }
    var count = 0, pairs = 0, candidates = 0
    for i in boxes.indices {
        if i % 256 == 0 { try Task.checkCancellation() }
        let a = boxes[i]
        for j in (i+1)..<boxes.count {
            let b = boxes[j]
            if b.lo.x > a.hi.x { break }
            pairs += 1
            if pairs > 6_000_000 { return (count, false) }
            guard a.overlaps(b) else { continue }
            candidates += 1
            if candidates > 500_000 { return (count, false) }
            if intersects(a.f, b.f, points) { count += 1 }
        }
    }
    return (count, true)
}

private func intersects(_ a: Face, _ b: Face, _ points: [SIMD3<Float>]) -> Bool {
    let origin = Point3(points[Int(a.x)])
    var p = (0..<3).map { Point3(points[Int(a[$0])]) - origin }
    var q = (0..<3).map { Point3(points[Int(b[$0])]) - origin }
    // Shared boundaries are expected. Pull both interiors in by one millionth
    // to avoid counting the shared vertex/edge while retaining actual overlaps.
    if (0..<3).contains(where: { a[$0] == b.x || a[$0] == b.y || a[$0] == b.z }) {
        let cp = (p[0]+p[1]+p[2])/3
        let cq = (q[0]+q[1]+q[2])/3
        for i in 0..<3 {
            p[i] += (cp - p[i]) * 1e-6
            q[i] += (cq - q[i]) * 1e-6
        }
    }

    func separated(_ axis: Point3) -> Bool {
        let length = sqrt(squared3(axis))
        guard length > 1e-25 else { return false }
        let u = axis / length
        let x = dot3(u,p[0]), y = dot3(u,p[1]), z = dot3(u,p[2])
        let r = dot3(u,q[0]), s = dot3(u,q[1]), t = dot3(u,q[2])
        return max(x,y,z) + 1e-12 < min(r,s,t) || max(r,s,t) + 1e-12 < min(x,y,z)
    }

    let ep = [p[1]-p[0], p[2]-p[1], p[0]-p[2]]
    let eq = [q[1]-q[0], q[2]-q[1], q[0]-q[2]]
    let np = cross3(ep[0],ep[1]), nq = cross3(eq[0],eq[1])
    if separated(np) || separated(nq) { return false }
    // Additional axes in each face plane cover coplanar triangles.
    for e in ep {
        if separated(cross3(np,e)) { return false }
        for f in eq where separated(cross3(e,f)) { return false }
    }
    for f in eq where separated(cross3(nq,f)) { return false }
    return true
}
