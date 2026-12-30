import XCTest
@testable import StudioCore

final class ProjectTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: ProjectStore { .init(root: root, environment: "synthetic test") }
    private let cube = ObjectIO.calibrationCube
    private let fm = FileManager.default
    private func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString + ".lidar") }

    override func tearDownWithError() throws {
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }

    func testOriginalAndFallbackAfterInterruptedEdit() async throws {
        let disk = store
        let p = try await disk.createObject(name: "A", mesh: cube, kind: .exampleCube)
        var modified = cube
        modified.positions[0].x = 0.01
        try await disk.save(p.id, content: .object(current: modified, original: modified))
        let opened = try await disk.open(p.id)
        guard case let .object(current, source) = opened.content else { return XCTFail() }
        XCTAssertEqual(current, modified)
        XCTAssertEqual(source, cube)
        let dir = directory(p.id)
        try Data([255]).write(to: dir.appendingPathComponent(opened.metadata.revision.uuidString), options: .atomic)
        let recovered = try await disk.open(p.id)
        XCTAssertTrue(recovered.recovered)
        guard case let .object(restored, _) = recovered.content else { return XCTFail() }
        XCTAssertEqual(restored, cube)
        let orphan = root.appendingPathComponent(UUID().uuidString + ".partial")
        try fm.createDirectory(at: orphan, withIntermediateDirectories: true)
        let listing = try await disk.list()
        XCTAssertEqual(listing.projects.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: orphan.path))
    }

    func testRoomAssetPathsAndIndependentCopies() async throws {
        let disk = store
        var room = RoomDocument(walls: [Wall(start: .zero, end: [4, 1], height: 3)])
        let p = try await disk.createRoom(name: "Original", room: room, kind: .roomPlan,
                                          raw: Data("{}".utf8), map: Data([1,2]))
        let asset = FurnitureAsset(id: "sample", name: "Seat", file: "seat.usdz", dimensions: [1, 1, 1], license: "test")
        room.placements = [Placement(asset: asset, center: [1, 2], yaw: 1.2, scale: 1.4)]
        try await disk.save(p.id, content: .room(room))
        try await disk.duplicate(p.id)
        let listing = try await disk.list()
        let copy = try XCTUnwrap(listing.projects.first { $0.id != p.id })
        try await disk.delete(p.id)
        try await disk.rename(copy.id, to: "Saved")
        let reopened = try await disk.open(copy.id)
        XCTAssertEqual(reopened.metadata.name, "Saved")
        guard case .room(let reloaded) = reopened.content else { return XCTFail() }
        XCTAssertEqual(room, reloaded)
        let map = try await disk.worldMap(copy.id)
        XCTAssertEqual(map, Data([1,2]))
        room.placements[0].asset.file = "../outside.usdz"
        do { try await disk.save(copy.id, content: .room(room)); XCTFail() }
        catch { XCTAssertEqual(error as? ProjectError, .damaged) }
    }

    func testReversibleVersionsAndAssetRetention() async throws {
        let disk = store
        let original = RoomDocument(walls: [.init(start: .zero, end: [5, 0], height: 2)])
        let p = try await disk.createRoom(name: "Studio", room: original, kind: .exampleRoom)
        let folder = try await disk.open(p.id).assets
        let file = UUID().uuidString + ".usdz"
        let url = folder.appendingPathComponent(file)
        try Data([1]).write(to: url)
        var edited = original
        let asset = FurnitureAsset(id: "item", name: "Test", file: file, dimensions: [1,1,1], license: "test")
        edited.placements.append(Placement(asset: asset, center: .zero))
        try await disk.save(p.id, content: .room(edited))
        try await disk.restorePrevious(p.id)
        let restored = try await disk.open(p.id)
        XCTAssertEqual(restored.metadata.revision, p.revision)
        let retained = try await disk.clearUnusedAssets(p.id)
        XCTAssertEqual(retained, 0)
        try await disk.restorePrevious(p.id)
        guard case .room(let recovered) = try await disk.open(p.id).content else { return XCTFail() }
        XCTAssertEqual(recovered, edited)
        try await disk.save(p.id, content: .room(original))
        try await disk.save(p.id, content: .room(original))
        let removed = try await disk.clearUnusedAssets(p.id)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(fm.fileExists(atPath: url.path))
    }

    func testManifestMigrationAndIsolation() async throws {
        let disk = store
        let p = try await disk.createObject(name: "Cube", mesh: cube, kind: .stl)
        let file = directory(p.id).appendingPathComponent("Project.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["schema"] = 1
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let migrated = try await disk.open(p.id)
        XCTAssertEqual(migrated.metadata.schema, 2)
        object["schema"] = 100
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let listing = try await disk.list()
        XCTAssertEqual(listing.unreadable, [p.id])
        do { _ = try await disk.open(p.id); XCTFail() }
        catch { XCTAssertEqual(error as? ProjectError, .version) }
    }

    func testStorageAndCancellationLeaveNoProjects() async throws {
        let low = ProjectStore(root: root, environment: "test", availableBytes: { _ in 100 })
        do { _ = try await low.createObject(name: "Test", mesh: cube, kind: .lidar); XCTFail() }
        catch { XCTAssertEqual(error as? ProjectError, .storage) }
        let disk = store
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await disk.createObject(name: "Test", mesh: cube, kind: .lidar)
        }
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
        let listing = try await disk.list()
        XCTAssertTrue(listing.projects.isEmpty)
    }

    func testInterruptedPhotoSessionAndRemoval() async throws {
        let disk = store
        let staged = try await disk.beginPhotos()
        try Data().write(to: staged.appendingPathComponent("ReadyForRebuild"))
        let resumed = try await store.list()
        XCTAssertTrue(resumed.canRebuild)
        let p = try await disk.createObject(name: "Model", mesh: cube, kind: .photos, retainPhotos: true)
        let saved = try await disk.list()
        XCTAssertFalse(saved.pending)
        XCTAssertTrue(p.sourceFiles.contains("Photos"))
        try await disk.removePhotos(p.id)
        let reopened = try await disk.open(p.id)
        XCTAssertFalse(reopened.metadata.sourceFiles.contains("Photos"))
    }

    func testMeshFileLimitsAndFormatters() throws {
        var bad = cube
        bad.indices[0] = .max
        XCTAssertThrowsError(try MeshFile.encode(bad))
        bad = cube
        bad.positions[0].z = .infinity
        XCTAssertThrowsError(try MeshFile.encode(bad))
        let encoded = try MeshFile.encode(cube)
        XCTAssertThrowsError(try MeshFile.decode(encoded.dropLast()))
        XCTAssertEqual(DisplayUnits.imperial.length(0.3048), "1′ 0.00″")
        XCTAssertEqual(DisplayUnits.metric.length(0.1), "100.0 mm")
    }
}
