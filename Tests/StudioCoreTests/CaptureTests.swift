import Foundation
import XCTest
@testable import StudioCore

final class CaptureTests: XCTestCase {
    let transform = CaptureTransform([1, 0, 0], [0, 1, 0], [0, 0, 1], [1, 2, 3])

    func testRejectsStaleAndOutOfOrderFrames() {
        var clock = FrameClock()
        XCTAssertTrue(clock.isCurrent(77, now: 1))
        XCTAssertFalse(clock.isCurrent(76, now: 1.1))
        XCTAssertTrue(clock.isCurrent(77, now: 1.2))
        XCTAssertFalse(clock.isCurrent(77, now: 1.6))
        XCTAssertTrue(clock.isCurrent(78, now: 1.7))
        XCTAssertFalse(clock.isCurrent(.nan, now: 1.8))
    }

    func testOffsetStrideAndBounds() throws {
        let floats: [Float] = [9, 1, 2, 3, 9, 4, 5, 6]
        try floats.withUnsafeBytes { bytes in
            let points = try MeshBufferReader.vertices(bytes, offset: 4, count: 2, stride: 16)
            XCTAssertEqual(points, [[1, 2, 3], [4, 5, 6]])
            XCTAssertThrowsError(try MeshBufferReader.vertices(bytes, offset: 5, count: 2, stride: 16))
            XCTAssertThrowsError(try MeshBufferReader.vertices(bytes, offset: 4, count: 2, stride: Int.max))
            XCTAssertThrowsError(try MeshBufferReader.vertices(bytes, offset: 0, count: 1, stride: 8))
        }
    }

    func testUnalignedFloatDataAndNonfiniteRejection() throws {
        var data = Data([0xFF])
        [Float(1), Float(2), Float(3), .nan, Float(5), Float(6)].withUnsafeBytes { data.append(contentsOf: $0) }
        try data.withUnsafeBytes { bytes in
            let point = try MeshBufferReader.vertices(bytes, offset: 1, count: 1, stride: 12)
            XCTAssertEqual(point, [[1, 2, 3]])
            XCTAssertThrowsError(try MeshBufferReader.vertices(bytes, offset: 1, count: 2, stride: 12))
        }
    }

    func testBothIndexWidthsAndCorruption() throws {
        try [UInt16(2), 1, 0].withUnsafeBytes { bytes in
            XCTAssertEqual(try MeshBufferReader.triangles(bytes, count: 1, indexBytes: 2, vertexCount: 3), [2, 1, 0])
            XCTAssertThrowsError(try MeshBufferReader.triangles(bytes, count: 1, indexBytes: 4, vertexCount: 3))
        }
        try [UInt32(0), 1, 2].withUnsafeBytes { bytes in
            XCTAssertEqual(try MeshBufferReader.triangles(bytes, count: 1, indexBytes: 4, vertexCount: 3), [0, 1, 2])
            XCTAssertThrowsError(try MeshBufferReader.triangles(bytes, count: 1, indexBytes: 4, vertexCount: 2))
        }
    }

    func testReplacementRemovalAndCrop() throws {
        let id = UUID()
        let face = TriangleMesh(positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2])
        let reflected = CaptureTransform([-1, 0, 0], [0, 1, 0], [0, 0, 1], [5, 2, 3])
        var cache = LatestMesh()
        let first = MeshSnapshot(id: id, revision: 1, timestamp: 0, localToProject: transform, mesh: face)
        try cache.update(first)
        XCTAssertEqual(try cache.merged().positions[0], [1, 2, 3])
        try cache.update(MeshSnapshot(id: id, revision: 2, timestamp: 1, localToProject: reflected, mesh: face))
        try cache.update(first)
        XCTAssertEqual(cache.triangleCount, 1)
        XCTAssertEqual(try cache.merged().positions[1], [4, 2, 3])
        XCTAssertEqual(try cache.merged().indices, [0, 2, 1])
        XCTAssertThrowsError(try cache.merged(center: [5, 2, 3], radius: 0.5))
        XCTAssertThrowsError(try cache.merged(supportHeight: 2))
        cache.remove(id)
        XCTAssertEqual(cache.triangleCount, 0)
        XCTAssertThrowsError(try cache.merged())
    }

    func testOverBudgetUpdateDoesNotDiscardLastGoodSnapshot() throws {
        let id = UUID()
        var cache = LatestMesh()
        let face = TriangleMesh(positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0]], indices: [0, 1, 2])
        let large = TriangleMesh(positions: face.positions, indices: [UInt32](repeating: 0, count: 900_003))
        try cache.update(.init(id: id, revision: 1, timestamp: 1, localToProject: transform, mesh: face))
        XCTAssertThrowsError(try cache.update(.init(id: id, revision: 2, timestamp: 2,
                                                   localToProject: transform, mesh: large)))
        XCTAssertEqual(try cache.merged().indices, [0, 1, 2])
    }

    func testDepthWithDifferentImageSizeAndConfidence() {
        func projected(_ depth: Float, _ quality: UInt8) -> SIMD3<Float>? {
            DepthProjection.unproject(pixel: [2, 1], depth: depth, confidence: quality, mapSize: [4, 4],
                                      imageSize: [16, 16], focal: [8, 8], principal: [8, 8], camera: transform)
        }
        XCTAssertEqual(projected(2, 1), [1.5, 2.5, 1])
        XCTAssertNil(projected(2, 0))
        XCTAssertNil(projected(.nan, 2))
        XCTAssertNil(projected(-1, 2))
    }

    func testTwoPointRegistrationPreservesScale() throws {
        let r = try FloorRegistration(start: [1, 2], end: [3, 2], elevation: 1,
                                      observedStart: [5, 2, 3], observedEnd: [5, 2, 5])
        XCTAssertEqual(r.yaw, -.pi / 2, accuracy: 1e-8)
        XCTAssertEqual(r.offset.x, 7, accuracy: 1e-8)
        XCTAssertEqual(r.offset.y, 1, accuracy: 1e-8)
        XCTAssertEqual(r.offset.z, 2, accuracy: 1e-8)
        XCTAssertThrowsError(try FloorRegistration(start: [1, 2], end: [3, 2], elevation: 1,
                                                    observedStart: [5, 2, 3], observedEnd: [5, 2, 4]))
    }
}
