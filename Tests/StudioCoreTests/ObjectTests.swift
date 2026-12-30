import Foundation
import XCTest
@testable import StudioCore

final class ObjectTests: XCTestCase {
    private let cube = ObjectIO.calibrationCube
    private func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stl") }

    func testClosedTranslatedAndReflected() throws {
        let original = try MeshValidationReport(mesh: cube)
        XCTAssertTrue(original.passesScreen)
        XCTAssertEqual(try XCTUnwrap(original.signedVolume), 0.001, accuracy: 1e-9)
        var rotated = cube
        rotated.positions = cube.positions.map { SIMD3(-$0.z + 3, $0.y + 4, $0.x - 7) }
        XCTAssertTrue(try MeshValidationReport(mesh: rotated).passesScreen)
        XCTAssertEqual(try XCTUnwrap(MeshValidationReport(mesh: rotated).signedVolume), 0.001, accuracy: 1e-8)
        var reflected = rotated
        reflected.positions = rotated.positions.map { SIMD3(-$0.x, $0.y, $0.z) }
        let report = try MeshValidationReport(mesh: reflected)
        XCTAssertFalse(report.passesScreen)
        XCTAssertLessThan(try XCTUnwrap(report.signedVolume), 0)
        XCTAssertTrue(try MeshValidationReport(mesh: MeshPreparation.flipWinding(reflected)).passesScreen)
    }

    func testIndependentLittleEndianNormalsAndSize() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        try ObjectIO.writeSTL(cube, to: url)
        let bytes = [UInt8](try Data(contentsOf: url))
        XCTAssertEqual(bytes.count, 684)
        XCTAssertEqual(Array(bytes[80..<84]), [12,0,0,0])
        // Construct integers byte by byte, independent of ObjectIO's decoder.
        func read(_ offset: Int) -> Float {
            var n: UInt32 = 0
            for i in 0..<4 { n |= UInt32(bytes[offset+i]) << UInt32(i*8) }
            return Float(bitPattern: n)
        }
        var extents = Set<Float>()
        for base in stride(from: 84, to: bytes.count, by: 50) {
            let normal = SIMD3(read(base), read(base+4), read(base+8))
            let first = SIMD3(read(base+12), read(base+16), read(base+20))
            let fromCenter = first - SIMD3<Float>(repeating: 50)
            let dot = normal * fromCenter
            XCTAssertEqual(dot.x + dot.y + dot.z, 50)
            for i in 3..<12 { extents.insert(read(base + i*4)) }
            XCTAssertEqual(Array(bytes[(base+48)..<(base+50)]), [0,0])
        }
        XCTAssertEqual(extents, [0,100])
    }

    func testAxisOriginAndScaleRoundTrip() throws {
        var mesh = cube
        mesh.positions = mesh.positions.map { SIMD3($0.x * 2, $0.y * 3, $0.z * 4) + SIMD3(2,4,6) }
        for axis in STLAxis.allCases {
            for origin in STLOrigin.allCases {
                let url = file()
                defer { try? FileManager.default.removeItem(at: url) }
                try ObjectIO.writeSTL(mesh, to: url, axis: axis, origin: origin)
                let again = try ObjectIO.readSTL(url)
                let b = try XCTUnwrap(ObjectBounds(again))
                XCTAssertTrue(try MeshValidationReport(mesh: again).passesScreen)
                XCTAssertEqual(b.size.x, 0.2, accuracy: 1e-6)
                XCTAssertEqual(b.size.y, 0.3, accuracy: 1e-6)
                XCTAssertEqual(b.size.z, 0.4, accuracy: 1e-6)
                if origin == .centered { XCTAssertEqual(b.center.y, 0, accuracy: 1e-6) }
                if origin == .project { XCTAssertEqual(b.low, SIMD3(2,4,6)) }
                if origin == .positive { XCTAssertEqual(b.low.y, 0) }
            }
        }
        XCTAssertEqual(try XCTUnwrap(ObjectBounds(MeshPreparation.scale(cube, by: 2))).size.x, 0.2)
    }

    func testMalformedAndTruncatedSTL() throws {
        let url = file()
        defer { try? FileManager.default.removeItem(at: url) }
        try ObjectIO.writeSTL(cube, to: url)
        let contents = try Data(contentsOf: url)
        try contents.dropLast().write(to: url)
        XCTAssertThrowsError(try ObjectIO.readSTL(url))
        var bytes = contents
        bytes.replaceSubrange(96..<100, with: [0,0,128,127]) // +infinity
        try bytes.write(to: url)
        XCTAssertThrowsError(try ObjectIO.readSTL(url))
        var invalid = cube
        invalid.indices[0] = 900
        XCTAssertThrowsError(try ObjectIO.writeSTL(invalid, to: url))
        XCTAssertEqual(try Data(contentsOf: url), bytes, "Never replace the old file after a failed export")
    }

    func testSafeRepairKeepsIntentionalOpening() throws {
        var open = cube
        open.indices.removeLast(6)
        open.positions.append(SIMD3(.nan, 0, 0))
        open.indices += [0,1,2, 2,2,2, 0,5,8, 0,1,99]
        let report = try MeshValidationReport(mesh: open)
        XCTAssertEqual(report.nonfiniteVertices, 1)
        XCTAssertEqual(report.invalidIndices, 1)
        XCTAssertEqual(report.degenerateFaces, 1)
        XCTAssertEqual(report.duplicateFaces, 1)
        let repaired = try MeshPreparation.clean(open).mesh
        let checked = try MeshValidationReport(mesh: repaired)
        XCTAssertEqual(checked.boundaryEdges, 4)
        XCTAssertEqual(repaired.indices.count, 30)
        XCTAssertTrue(checked.cleanFaces)
        XCTAssertFalse(checked.passesScreen)
        XCTAssertNil(checked.signedVolume)
    }

    func testWeldingAcrossVoxelBoundaryAndPinnedCreases() throws {
        var seam = cube
        seam.positions.append(SIMD3(0.09999, 0, 0))
        seam.indices[2] = 8
        let cleaned = try MeshPreparation.clean(seam, weldMetres: 0.001)
        XCTAssertLessThanOrEqual(cleaned.maxDisplacement, 0.001)
        XCTAssertGreaterThan(cleaned.maxDisplacement, 0)
        XCTAssertTrue(try MeshValidationReport(mesh: cleaned.mesh).passesScreen)
        XCTAssertEqual(try MeshPreparation.smooth(cube, limitMetres: 0.0002).mesh, cube)
        var selection = try XCTUnwrap(ObjectBounds(cube))
        selection.low.y = 0.01
        let cut = try MeshPreparation.crop(cube, to: selection)
        XCTAssertEqual(cut.indices.count, 6)
        XCTAssertEqual(try MeshValidationReport(mesh: cut).boundaryEdges, 4)
        selection.low.y = 2
        XCTAssertThrowsError(try MeshPreparation.crop(cube, to: selection))
    }

    func testNonManifoldFansAndOrientation() throws {
        var bow = cube
        bow.positions += [SIMD3(-1,0,0), SIMD3(0,-1,0)]
        bow.indices += [0,8,9]
        XCTAssertEqual(try MeshValidationReport(mesh: bow).nonmanifoldVertices, 1)
        bow.indices += [0,1,9]
        XCTAssertEqual(try MeshValidationReport(mesh: bow).nonmanifoldEdges, 1)
        XCTAssertThrowsError(try MeshPreparation.alignWinding(bow))
        var wrong = cube
        wrong.indices.swapAt(1,2)
        XCTAssertEqual(try MeshValidationReport(mesh: wrong).inconsistentEdges, 3)
        XCTAssertEqual(try MeshPreparation.alignWinding(wrong), cube)
    }

    func testShellsAndIntersections() throws {
        var pair = cube
        pair.positions += cube.positions.map { $0 + SIMD3(2,2,2) }
        pair.indices += cube.indices.map { $0 + 8 }
        let separated = try MeshValidationReport(mesh: pair)
        XCTAssertEqual(separated.components, 2)
        XCTAssertEqual(separated.intersectionPairs, 0)
        XCTAssertFalse(separated.passesScreen)
        pair.positions[8] = SIMD3(1,1,1)
        let isolated = try MeshPreparation.largestPiece(pair)
        XCTAssertEqual(isolated.indices.count, 36)
        XCTAssertGreaterThan(try XCTUnwrap(ObjectBounds(isolated)).low.x, 0.5)
        pair.positions = cube.positions + cube.positions.map { $0 + SIMD3(0.05,0.05,0.05) }
        XCTAssertGreaterThan(try MeshValidationReport(mesh: pair).intersectionPairs, 0)
        let coplanar = TriangleMesh(positions: [SIMD3(0,0,0), SIMD3(2,0,0), SIMD3(1,2,0),
                                                SIMD3(0,1,0), SIMD3(2,1,0), SIMD3(1,-1,0)],
                                    indices: [0,1,2, 3,4,5])
        XCTAssertEqual(try MeshValidationReport(mesh: coplanar).intersectionPairs, 1)
    }
}
