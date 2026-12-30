import Foundation

/// Camera timestamps are monotonic within a session, but their epoch is unrelated to Date.
/// Time a stalled frame relative to its first observation, without assuming a shared origin.
public struct FrameClock: Sendable {
    private var latest: TimeInterval?
    private var observedAt: TimeInterval = 0

    public init() {}

    public mutating func isCurrent(_ timestamp: TimeInterval,
                                   now: TimeInterval = Date.timeIntervalSinceReferenceDate) -> Bool {
        guard timestamp.isFinite, now.isFinite else { return false }
        if let latest, timestamp < latest { return false }
        if timestamp != latest {
            latest = timestamp
            observedAt = now
        }
        return (0..<0.5).contains(now - observedAt)
    }
}

public enum CaptureIssue: LocalizedError {
    case buffers, budget, empty, registration

    public var errorDescription: String? {
        switch self {
        case .buffers: return "Unsupported or damaged geometry. Restart the scan."
        case .budget: return "Scan too large. Start again and stay close to the object."
        case .empty: return "No complete triangles in the box. Increase its size or scan from another angle."
        case .registration: return "These points don’t match the wall. Mark both floor corners again in the indicated order."
        }
    }
}

/// Reads only while the provider guarantees buffer lifetime. The returned arrays own their storage.
public enum MeshBufferReader {
    public static func vertices(_ bytes: UnsafeRawBufferPointer, offset: Int, count: Int,
                                stride: Int) throws -> [SIMD3<Float>] {
        guard count > 0, count <= 1_000_000, stride >= 12, offset >= 0,
              offset <= bytes.count - 12, count - 1 <= (bytes.count - 12 - offset) / stride
        else { throw CaptureIssue.buffers }
        var positions = [SIMD3<Float>]()
        positions.reserveCapacity(count)
        for index in 0..<count {
            let start = offset + index * stride
            let point = SIMD3(
                bytes.loadUnaligned(fromByteOffset: start, as: Float.self),
                bytes.loadUnaligned(fromByteOffset: start + 4, as: Float.self),
                bytes.loadUnaligned(fromByteOffset: start + 8, as: Float.self))
            guard point.x.isFinite, point.y.isFinite, point.z.isFinite else { throw CaptureIssue.buffers }
            positions.append(point)
        }
        return positions
    }

    public static func triangles(_ bytes: UnsafeRawBufferPointer, count: Int,
                                 indexBytes: Int, vertexCount: Int) throws -> [UInt32] {
        guard [2, 4].contains(indexBytes), count > 0, count <= 300_000,
              count <= bytes.count / (3 * indexBytes) else { throw CaptureIssue.buffers }
        var indices = [UInt32]()
        indices.reserveCapacity(count * 3)
        for i in 0..<(count * 3) {
            let index = indexBytes == 2
                ? UInt32(bytes.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self))
                : bytes.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
            guard index < vertexCount else { throw CaptureIssue.buffers }
            indices.append(index)
        }
        return indices
    }
}

public struct CaptureTransform: Sendable {
    let x, y, z, origin: SIMD3<Float>
    public init(_ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, _ origin: SIMD3<Float>) {
        self.x = x
        self.y = y
        self.z = z
        self.origin = origin
    }

    public func map(_ p: SIMD3<Float>) -> SIMD3<Float> {
        x * p.x + y * p.y + z * p.z + origin
    }

    var reflected: Bool {
        let cross = SIMD3(x.y * y.z - x.z * y.y, x.z * y.x - x.x * y.z, x.x * y.y - x.y * y.x)
        return (cross * z).sum() < 0
    }
}

public struct MeshSnapshot: Sendable {
    public let id: UUID
    public let revision: UInt64
    public let timestamp: TimeInterval
    public let localToProject: CaptureTransform
    public let mesh: TriangleMesh

    public init(id: UUID, revision: UInt64, timestamp: TimeInterval,
                localToProject: CaptureTransform, mesh: TriangleMesh) {
        self.id = id
        self.revision = revision
        self.timestamp = timestamp
        self.localToProject = localToProject
        self.mesh = mesh
    }
}

/// Called by one serial AR delegate queue. Never retain a frame, anchor, or Metal buffer here.
public struct LatestMesh: Sendable {
    private var byID = [UUID: MeshSnapshot]()
    private var indexCount = 0
    private var vertexCount = 0
    public var triangleCount: Int { indexCount / 3 }

    public init() {}

    public mutating func update(_ part: MeshSnapshot) throws {
        let old = byID[part.id]
        if let old, old.revision >= part.revision { return }
        let vertices = vertexCount + part.mesh.positions.count - (old?.mesh.positions.count ?? 0)
        let indices = indexCount + part.mesh.indices.count - (old?.mesh.indices.count ?? 0)
        guard vertices <= 1_000_000, indices <= 900_000 else { throw CaptureIssue.budget }
        guard part.mesh.indices.count.isMultiple(of: 3) else { throw CaptureIssue.buffers }
        vertexCount = vertices
        indexCount = indices
        byID[part.id] = part
    }

    public mutating func remove(_ id: UUID) {
        guard let old = byID.removeValue(forKey: id) else { return }
        indexCount -= old.mesh.indices.count
        vertexCount -= old.mesh.positions.count
    }

    /// Keep whole faces only. No synthetic caps or hidden repairs at the crop boundary.
    public func merged(center: SIMD3<Float>? = nil, radius: Float = .infinity,
                       supportHeight: Float? = nil) throws -> TriangleMesh {
        var positions = [SIMD3<Float>]()
        var indices = [UInt32]()
        for part in byID.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let transform = part.localToProject
            let world = part.mesh.positions.map(transform.map)
            let reflected = transform.reflected
            var remap = [UInt32](repeating: .max, count: world.count)
            let faces = part.mesh.indices
            for i in stride(from: 0, to: faces.count, by: 3) {
                if i.isMultiple(of: 3072) { try Task.checkCancellation() }
                var keep = true
                for j in i..<(i + 3) {
                    let index = Int(faces[j])
                    guard world.indices.contains(index) else { throw CaptureIssue.buffers }
                    let p = world[index]
                    guard p.x.isFinite && p.y.isFinite && p.z.isFinite else { throw CaptureIssue.buffers }
                    if let c = center, max(abs(p.x - c.x), abs(p.y - c.y), abs(p.z - c.z)) > radius { keep = false }
                    if let height = supportHeight, p.y <= height { keep = false }
                }
                if !keep { continue }
                for j in i..<(i + 3) {
                    let k = Int(faces[j])
                    if remap[k] == .max {
                        remap[k] = UInt32(positions.count)
                        positions.append(world[k])
                    }
                    indices.append(remap[k])
                }
                if reflected {
                    let end = indices.count - 1
                    indices.swapAt(end - 1, end)
                }
            }
        }
        guard !indices.isEmpty else { throw CaptureIssue.empty }
        return TriangleMesh(positions: positions, indices: indices)
    }
}

public enum DepthProjection {
    /// Pixel centres and intrinsics are in native sensor orientation. The camera looks down -Z.
    public static func unproject(pixel: SIMD2<Float>, depth: Float, confidence: UInt8,
                                 mapSize: SIMD2<Float>, imageSize: SIMD2<Float>,
                                 focal: SIMD2<Float>, principal: SIMD2<Float>,
                                 camera: CaptureTransform) -> SIMD3<Float>? {
        guard (1...2).contains(confidence), depth.isFinite, depth > 0,
              pixel.x >= 0, pixel.y >= 0, pixel.x < mapSize.x, pixel.y < mapSize.y,
              focal.x > 0, focal.y > 0, imageSize.x > 0, imageSize.y > 0 else { return nil }
        let sensor = (pixel + SIMD2<Float>(repeating: 0.5)) * (imageSize / mapSize)
        let p = (sensor - principal) / focal * depth
        let world = camera.map([p.x, -p.y, -depth])
        return world.x.isFinite && world.y.isFinite && world.z.isFinite ? world : nil
    }
}

/// A rigid registration keeps catalogue sizes fixed. The tolerance rejects a mismatched wall,
/// and does not establish sensor accuracy.
public struct FloorRegistration: Sendable {
    public let yaw: Double
    public let offset: SIMD3<Double>

    public init(start: SIMD2<Double>, end: SIMD2<Double>, elevation: Double,
                observedStart a: SIMD3<Double>, observedEnd b: SIMD3<Double>) throws {
        let source = end - start
        let target = SIMD2(b.x - a.x, b.z - a.z)
        let length = hypot(source.x, source.y)
        guard length.isFinite, length >= 0.4, abs(length - hypot(target.x, target.y)) < max(0.08, length * 0.05),
              abs(a.y - b.y) < 0.08, elevation.isFinite else { throw CaptureIssue.registration }
        let angle = atan2(source.y, source.x) - atan2(target.y, target.x)
        yaw = angle
        offset = SIMD3(a.x - cos(angle) * start.x - sin(angle) * start.y, a.y - elevation,
                       a.z + sin(angle) * start.x - cos(angle) * start.y)
    }
}
