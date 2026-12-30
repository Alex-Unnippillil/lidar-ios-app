import Foundation

public enum STLAxis: String, CaseIterable, Sendable {
    case zUp = "Z up"
    case yUp = "Y up"

    public func transform(_ p: SIMD3<Float>) -> SIMD3<Float> {
        // A rotation, not a reflection. Winding remains unchanged.
        self == .zUp ? SIMD3(p.x, -p.z, p.y) : p
    }

    public func dimensions(_ size: SIMD3<Float>) -> SIMD3<Float> {
        self == .zUp ? SIMD3(size.x, size.z, size.y) : size
    }
}

public enum STLOrigin: String, CaseIterable, Sendable {
    case positive = "Minimum"
    case centered = "Center"
    case project = "Project"
}

public enum ObjectIO {
    /// A deterministic, explicitly synthetic 100 mm cube, +Y up, on the floor.
    public static var calibrationCube: TriangleMesh {
        let a: Float = 0.1
        return TriangleMesh(positions: [
            SIMD3(0,0,0), SIMD3(a,0,0), SIMD3(a,a,0), SIMD3(0,a,0),
            SIMD3(0,0,a), SIMD3(a,0,a), SIMD3(a,a,a), SIMD3(0,a,a)
        ], indices: [
            0,2,1, 0,3,2, 4,5,6, 4,6,7, 0,1,5, 0,5,4,
            3,7,6, 3,6,2, 0,4,7, 0,7,3, 1,2,6, 1,6,5
        ])
    }

    /// Binary STL convention: mm, Z-up unless the app's own header specifies Y-up.
    public static func readSTL(_ url: URL) throws -> TriangleMesh {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let byteCount = try file.seekToEnd()
        guard byteCount <= 84 + 300_000 * 50 else { throw ObjectError.limit }
        try file.seek(toOffset: 0)
        guard let header = try file.read(upToCount: 84), header.count == 84 else { throw ObjectError.malformed }
        let count = Int(header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) })
        guard count > 0 && count <= 300_000, byteCount == UInt64(84 + 50 * count) else { throw ObjectError.malformed }
        let isYUp = String(decoding: header.prefix(80), as: UTF8.self).hasPrefix("LiDAR Studio mm Y up")
        var ids = [SIMD3<Float>: UInt32]()
        var mesh = TriangleMesh(positions: [], indices: [])
        mesh.indices.reserveCapacity(count * 3)
        for first in stride(from: 0, to: count, by: 1024) {
            try Task.checkCancellation()
            let size = 50 * min(1024, count - first)
            guard let chunk = try file.read(upToCount: size), chunk.count == size else { throw ObjectError.malformed }
            try chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                func float(_ offset: Int) -> Float {
                    let bits = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    return Float(bitPattern: UInt32(littleEndian: bits))
                }
                for offset in stride(from: 0, to: size, by: 50) {
                    // Ignore untrusted facet normals. Derive them from winding on output.
                    for k in 1...3 {
                        let base = offset + 12*k
                        let p = SIMD3(float(base), float(base+4), float(base+8)) / Float(1000)
                        guard finite3(p), (0..<3).allSatisfy({ abs(p[$0]) <= 10_000 }) else { throw ObjectError.malformed }
                        let point = isYUp ? p : SIMD3(p.x, p.z, -p.y)
                        if let id = ids[point] {
                            mesh.indices.append(id)
                        } else {
                            let id = UInt32(mesh.positions.count)
                            ids[point] = id
                            mesh.positions.append(point)
                            mesh.indices.append(id)
                        }
                    }
                    let f = mesh.face(mesh.indices.count - 3)
                    guard squared3(mesh.normal(f)) > 1e-30 else { throw ObjectError.malformed }
                }
            }
        }
        return mesh
    }

    public static func writeSTL(_ mesh: TriangleMesh, to url: URL, axis: STLAxis = .zUp, origin: STLOrigin = .positive) throws {
        try mesh.checkBudget()
        try Task.checkCancellation()
        guard !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3),
              let bounds = ObjectBounds(mesh) else { throw ObjectError.noFaces }
        let folder = url.deletingLastPathComponent()
        #if os(iOS) || os(macOS)
        let values = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let space = values.volumeAvailableCapacityForImportantUsage,
           space < Int64(84 + 50 * (mesh.indices.count / 3) + 1_048_576) { throw ObjectError.lowSpace }
        #endif

        let offset: SIMD3<Float>
        switch origin {
        case .project: offset = .zero
        case .centered: offset = axis.transform(bounds.center)
        case .positive:
            offset = axis == .zUp ? SIMD3(bounds.low.x, -bounds.high.z, bounds.low.y) : bounds.low
        }
        func output(_ index: UInt32) -> SIMD3<Float> {
            (axis.transform(mesh.positions[Int(index)]) - offset) * Float(1000)
        }

        let temporary = folder.appendingPathComponent(UUID().uuidString + ".part")
        let manager = FileManager.default
        guard manager.createFile(atPath: temporary.path, contents: nil) else { throw ObjectError.lowSpace }
        defer { try? manager.removeItem(at: temporary) }
        let file = try FileHandle(forWritingTo: temporary)
        defer { try? file.close() }
        var buffer = Data("LiDAR Studio mm \(axis.rawValue) origin=\(origin.rawValue)".utf8)
        buffer.append(Data(repeating: 0, count: 80-buffer.count))
        func put(_ n: UInt32) {
            var little = n.littleEndian
            withUnsafeBytes(of: &little) { buffer.append(contentsOf: $0) }
        }
        func putPoint(_ p: SIMD3<Float>) {
            put(p.x.bitPattern)
            put(p.y.bitPattern)
            put(p.z.bitPattern)
        }
        put(UInt32(mesh.indices.count / 3))
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let f = mesh.face(i)
            guard mesh.valid(f) else { throw ObjectError.cannotExport }
            let a = output(f.x), b = output(f.y), c = output(f.z)
            let normal = cross3(Point3(b) - Point3(a), Point3(c) - Point3(a))
            let length = sqrt(squared3(normal))
            guard length.isFinite, length > 0 else { throw ObjectError.cannotExport }
            putPoint(SIMD3<Float>(normal / length))
            putPoint(a)
            putPoint(b)
            putPoint(c)
            buffer.append(contentsOf: [0,0])
            if buffer.count >= 51_200 {
                try file.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        try file.write(contentsOf: buffer)
        try file.close()
        try Task.checkCancellation()
        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: url)
        }
    }
}
