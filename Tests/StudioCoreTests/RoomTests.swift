import XCTest
import Foundation
@testable import StudioCore

final class RoomTests: XCTestCase {
    func testConcaveFootprintAndTriangulation() throws {
        let room = RoomDocument.example
        XCTAssertEqual(try XCTUnwrap(room.area), 20.6, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(room.perimeter), 19.4, accuracy: 1e-8)
        XCTAssertFalse(Footprint.contains([4, 4], in: room.boundary))
        XCTAssertTrue(Footprint.contains([2, 4], in: room.boundary))
        for outline in [room.floor, Array(room.floor.reversed())] {
            let indices = Footprint.triangles(outline)
            XCTAssertEqual(indices.count, 12)
            var area = 0.0
            for i in stride(from: 0, to: indices.count, by: 3) {
                let a = outline[Int(indices[i])]
                let b = outline[Int(indices[i + 1])]
                let c = outline[Int(indices[i + 2])]
                let y = (c - a).left.dot(b - a)
                XCTAssertGreaterThan(y, 0)
                area += y / 2
            }
            XCTAssertEqual(area, 20.6, accuracy: 1e-8)
        }
    }

    func testUnorderedWallTopologyRejectsGapBranchAndFold() {
        let room = RoomDocument.example
        var walls = room.walls
        walls.swapAt(0, 4)
        let a = walls[3].start
        walls[3].start = walls[3].end
        walls[3].end = a
        XCTAssertEqual(Footprint.area(Footprint.chain(walls)), 20.6, accuracy: 1e-8)
        XCTAssertTrue(Footprint.chain(Array(walls.dropLast())).isEmpty)
        XCTAssertTrue(Footprint.chain(walls + [walls[0]]).isEmpty)
        XCTAssertFalse(Footprint.isSimple([[0, 0], [5, 3], [0, 3], [3, 0]]))
    }

    func testEditPropagationAndSurfaceAtElevation() throws {
        var room = RoomDocument.example
        room.elevation = 6.5
        let revised = try room.editingWall(room.walls[0].id, length: 6, orthogonal: false)
        XCTAssertEqual(revised.floor[1], PlanPoint(6, 0))
        XCTAssertEqual(revised.walls[1].start, revised.walls[0].end)
        XCTAssertEqual(revised.openings[1].center, PlanPoint(3, 0))
        XCTAssertEqual(revised.openings[1].width, 1.8)
        XCTAssertNotEqual(revised.area, room.area)
        XCTAssertEqual(room.openings[1].center, PlanPoint(2.6, 0))
        XCTAssertTrue(revised.walls[1].edited)
        let blocks = revised.wallBlocks(for: revised.walls[0])
        let solid = blocks.reduce(0) { $0 + $1.size.x * $1.size.y }
        XCTAssertEqual(solid, 6 * 2.6 - 1.8 * 1.3, accuracy: 1e-8)
        XCTAssertGreaterThanOrEqual(blocks.map { $0.origin.y - $0.size.y / 2 }.min()!, room.elevation - 1e-7)
        XCTAssertThrowsError(try room.editingWall(room.walls[0].id, length: 1, orthogonal: false))
    }

    func testFallbackLeavesAmbiguousOpeningUnresolved() {
        var room = RoomDocument.example
        let id = room.openings[0].wallID
        room.openings[0].wallID = nil
        XCTAssertEqual(room.resolvingOpenings().openings[0].wallID, id)
        let wall = room.walls[4]
        room.walls.append(Wall(start: wall.start, end: wall.end, height: 3))
        XCTAssertNil(room.resolvingOpenings().openings[0].wallID)
    }

    func testRotatedClearanceTouchOverlapSnapAndPlacementRoundTrip() throws {
        let asset = FurnitureAsset(id: "fixture", name: "Beam", dimensions: [2, 1, 0.2], license: "fixture")
        let a = Placement(asset: asset, center: [2, 2], yaw: .pi / 4)
        var b = Placement(asset: asset, center: a.center + PlanPoint(0, 0.35).rotated(a.yaw), yaw: a.yaw)
        // The world-axis bounding boxes overlap despite the 15 cm actual clearance.
        XCTAssertEqual(a.distance(to: b), 0.15, accuracy: 1e-8)
        b.scale = 2
        XCTAssertEqual(a.distance(to: b), 0.05, accuracy: 1e-8)
        b.yaw = -.pi / 4
        XCTAssertEqual(a.distance(to: b), 0)
        var room = RoomDocument.example
        room.placements = [a, b]
        XCTAssertTrue(room.clearance(for: a).overlaps)
        let aligned = a.snapped(to: room.walls[0])
        XCTAssertEqual(try XCTUnwrap(room.clearance(for: aligned).nearestWall), 0, accuracy: 1e-8)
        XCTAssertEqual(try JSONDecoder().decode(RoomDocument.self, from: JSONEncoder().encode(room)), room)
    }

    func testCatalogPartBoundsMatchCanonicalSizesAndContactPlane() {
        for asset in FurnitureAsset.catalog {
            for axis in 0...2 {
                let min = asset.parts.map { $0.origin[axis] - $0.size[axis] / 2 }.min()!
                let max = asset.parts.map { $0.origin[axis] + $0.size[axis] / 2 }.max()!
                XCTAssertEqual(max - min, asset.dimensions[axis], accuracy: 1e-7)
                if axis == 1 { XCTAssertEqual(min, 0, accuracy: 1e-7) }
            }
        }
    }

    func testFurnitureHierarchyIncludesPlacementYawScaleTranslationAndStory() throws {
        var room = RoomDocument.example
        room.elevation = 3.4
        let model = FurnitureAsset.catalog[0]
        let placement = Placement(asset: model, center: [1.8, 2], yaw: .pi / 2, scale: 0.75)
        room.placements = [placement]
        let geometry = room.designBlocks.suffix(model.parts.count)
        for (source, part) in zip(model.parts, geometry) {
            XCTAssertEqual(part.origin.x, 1.8 + 0.75 * source.origin.z, accuracy: 1e-8)
            XCTAssertEqual(part.origin.z, 2 - 0.75 * source.origin.x, accuracy: 1e-8)
            XCTAssertEqual(part.origin.y, room.elevation + 0.75 * source.origin.y, accuracy: 1e-8)
            XCTAssertEqual(part.size, source.size * 0.75)
            XCTAssertEqual(part.yaw, .pi / 2)
        }
    }

    func testAxisSnapIsExplicitAndReversible() throws {
        let room = RoomDocument.example
        let angled = try room.editingWall(room.walls[0].id, length: 5.8, orthogonal: false)
        let id = angled.walls[1].id
        let fixed = try angled.editingWall(id, length: 3.1, orthogonal: true)
        XCTAssertNotEqual(angled.walls[1].end.x, angled.walls[1].start.x)
        XCTAssertEqual(fixed.walls[1].end.x, angled.walls[1].start.x)
        XCTAssertEqual(fixed.walls[2].start, fixed.walls[1].end)
        XCTAssertEqual(fixed.floor[2], fixed.walls[2].start)
        XCTAssertEqual(room.floor[2], [5.2, 3.1])
    }

    func testProjectionAndSVGPrintScale() throws {
        var room = RoomDocument.example
        room.name = "Bedroom <1> & office"
        let sheet = PlanSheet(room, units: .imperial)
        let p = PlanPoint(1.23, -1.75)
        XCTAssertLessThan((p - sheet.drawing.project(sheet.drawing.screen(p))).metres, 1e-10)
        XCTAssertEqual(sheet.drawing.ratio * Double(sheet.scale) * 0.0254, 72, accuracy: 1e-7)
        XCTAssertTrue(sheet.svg().contains("Bedroom &lt;1&gt; &amp; office"))
        XCTAssertTrue(sheet.svg().contains("ft²"))
        if let folder = ProcessInfo.processInfo.environment["STUDIO_ROOM_FIXTURES"] {
            try sheet.svg().write(to: URL(fileURLWithPath: folder + "/Room.svg"), atomically: true, encoding: .utf8)
        }
    }

    func testUSDZAndCorruptArchives() throws {
        let data = try DesignUSDZ.data(.example)
        XCTAssertNoThrow(try AssetArchive.validate(data))
        XCTAssertEqual(String(data: data[64..<73], encoding: .utf8), "#usda 1.0")
        if let folder = ProcessInfo.processInfo.environment["STUDIO_ROOM_FIXTURES"] {
            try data.write(to: URL(fileURLWithPath: folder + "/Room.usdz"))
        }
        for position in [0, 8, 18, 28, 30, data.count - 22, data.count - 6] {
            var damaged = data
            damaged[position] ^= 1
            XCTAssertThrowsError(try AssetArchive.validate(damaged))
        }
        XCTAssertThrowsError(try AssetArchive.validate(Data(data.prefix(86))))
    }
}
