import Foundation

/// LSM1 followed by vertex count, index count, packed Float32 xyz and UInt32 indices.
/// Little endian throughout. Never persist Swift SIMD padding or the ABI's array layout.
enum MeshFile {
    static let vertices = 1_000_000
    static let indices = 900_000
    static let maximumBytes = 12 + vertices * 12 + indices * 4

    static func encode(_ mesh: TriangleMesh) throws -> Data {
        guard (3...vertices).contains(mesh.positions.count),
              (3...indices).contains(mesh.indices.count), mesh.indices.count % 3 == 0 else {
            throw ProjectError.meshLimit
        }
        var data = Data(capacity: 12 + mesh.positions.count * 12 + mesh.indices.count * 4)
        func append(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append(0x314d534c)
        append(UInt32(mesh.positions.count))
        append(UInt32(mesh.indices.count))
        for (i, p) in mesh.positions.enumerated() {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw ProjectError.damaged }
            append(p.x.bitPattern)
            append(p.y.bitPattern)
            append(p.z.bitPattern)
        }
        for index in mesh.indices {
            guard index < mesh.positions.count else { throw ProjectError.damaged }
            append(index)
        }
        return data
    }

    static func decode(_ data: Data) throws -> TriangleMesh {
        guard data.count >= 12 else { throw ProjectError.damaged }
        return try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            var offset = 0
            func next() -> UInt32 {
                defer { offset += 4 }
                return UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            guard next() == 0x314d534c else { throw ProjectError.damaged }
            let n = Int(next()), m = Int(next())
            guard (3...vertices).contains(n), (3...indices).contains(m), m % 3 == 0,
                  data.count == 12 + 12 * n + 4 * m else { throw ProjectError.damaged }
            var positions: [SIMD3<Float>] = []
            var indices: [UInt32] = []
            positions.reserveCapacity(n)
            indices.reserveCapacity(m)
            for i in 0..<n {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let p = SIMD3(Float(bitPattern: next()), Float(bitPattern: next()), Float(bitPattern: next()))
                guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { throw ProjectError.damaged }
                positions.append(p)
            }
            for _ in 0..<m {
                let index = next()
                guard index < n else { throw ProjectError.damaged }
                indices.append(index)
            }
            return TriangleMesh(positions: positions, indices: indices)
        }
    }
}
