import Foundation

/// Single-layer OpenUSD package. All geometry is in project metres. External
/// assets stay private, represented by their explicitly named size envelopes.
public enum DesignUSDZ {
    public enum ExportError: Error, LocalizedError {
        case empty, invalid, limit
        public var errorDescription: String? {
            switch self {
            case .empty: return "There is no geometry to export."
            case .invalid: return "Some geometry has invalid dimensions. Check the room and furniture."
            case .limit: return "This design exceeds the supported export size."
            }
        }
    }

    public static func data(_ room: RoomDocument) throws -> Data {
        var layer = """
        #usda 1.0
        (
            defaultPrim = "Design"
            metersPerUnit = 1
            upAxis = "Y"
        )

        def Xform "Design"
        {

        """
        let blocks = room.designBlocks
        let outline = room.boundary
        guard !blocks.isEmpty || !outline.isEmpty else { throw ExportError.empty }
        guard blocks.count < 20_000, outline.count < 4_000 else { throw ExportError.limit }

        func tuple(_ p: SIMD3<Double>) -> String { "(\(p.x), \(p.y), \(p.z))" }
        func mesh(_ name: String, _ points: [SIMD3<Double>], _ indices: [UInt32], _ arity: Int, _ color: SIMD3<Double>) throws {
            guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw ExportError.invalid }
            let counts = Array(repeating: "\(arity)", count: indices.count / arity).joined(separator: ", ")
            let vertices = points.map(tuple).joined(separator: ", ")
            let faces = indices.map(String.init).joined(separator: ", ")
            layer += """
                def Mesh "\(name)"
                {
                    int[] faceVertexCounts = [\(counts)]
                    int[] faceVertexIndices = [\(faces)]
                    point3f[] points = [\(vertices)]
                    color3f[] primvars:displayColor = [\(tuple(color))]
                    uniform token subdivisionScheme = "none"
                    uniform bool doubleSided = true
                }

            """
        }

        if !outline.isEmpty {
            let coords = outline.map { SIMD3($0.x, room.elevation, $0.y) }
            let triangles = Footprint.triangles(outline)
            guard !triangles.isEmpty else { throw ExportError.invalid }
            try mesh("Floor", coords, triangles, 3, SIMD3(0.77, 0.67, 0.54))
        }
        let faces: [UInt32] = [0, 1, 2, 3, 7, 6, 5, 4, 0, 4, 5, 1, 1, 5, 6, 2, 2, 6, 7, 3, 3, 7, 4, 0]
        for (i, block) in blocks.enumerated() {
            try Task.checkCancellation()
            let a = PlanPoint(block.size.x / 2, 0).rotated(block.yaw)
            let b = PlanPoint(0, block.size.z / 2).rotated(block.yaw)
            let corners = [-a - b, a - b, a + b, -a + b]
            var points: [SIMD3<Double>] = []
            for y in [-block.size.y / 2, block.size.y / 2] {
                for q in corners {
                    points.append(block.origin + SIMD3(q.x, y, q.y))
                }
            }
            try mesh("Block_\(i)", points, faces, 4, block.color)
        }
        layer += "}\n"
        return package(Data(layer.utf8))
    }

    /// OpenUSD layout requires stored ZIP entries aligned at 64-byte offsets.
    /// https://openusd.org/release/spec_usdz.html
    private static func package(_ payload: Data) -> Data {
        var zip = Data()
        func put<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { zip.append(contentsOf: $0) }
        }
        func short(_ value: Int) { put(UInt16(value)) }

        let name = Data("Design.usda".utf8)
        let padding = 64 - 30 - name.count
        let table: [UInt32] = (0..<256).map { n in
            var entry = UInt32(n)
            for _ in 0..<8 { entry = (entry >> 1) ^ (entry & 1 == 1 ? 0xedb88320 : 0) }
            return entry
        }
        var crc = UInt32.max
        for byte in payload { crc = table[Int((crc ^ UInt32(byte)) & 255)] ^ (crc >> 8) }
        func fileHeader(extra: Int) {
            short(20)
            short(0)
            short(0)
            short(0)
            short(33)
            put(~crc)
            put(UInt32(payload.count))
            put(UInt32(payload.count))
            short(name.count)
            short(extra)
        }

        put(UInt32(0x04034b50))
        fileHeader(extra: padding)
        zip.append(name)
        short(0x1986)
        short(padding - 4)
        zip.append(Data(count: padding - 4))
        zip.append(payload)
        let central = zip.count
        put(UInt32(0x02014b50))
        short(20)
        fileHeader(extra: 0)
        short(0)
        short(0)
        short(0)
        put(UInt32(0))
        put(UInt32(0))
        zip.append(name)
        let directorySize = zip.count - central
        put(UInt32(0x06054b50))
        short(0)
        short(0)
        short(1)
        short(1)
        put(UInt32(directorySize))
        put(UInt32(central))
        short(0)
        return zip
    }
}
