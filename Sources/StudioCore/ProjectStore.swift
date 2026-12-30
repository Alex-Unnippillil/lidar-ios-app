import Foundation

public enum ProjectError: LocalizedError, Equatable {
    case damaged, version, storage, meshLimit, invalidName, wrongKind, busy
    public var errorDescription: String? {
        switch self {
        case .damaged: return "The file is damaged or has invalid geometry. Try the original scan or import a new copy."
        case .version: return "This project needs a different version of LiDAR Studio. Its files are unchanged."
        case .storage: return "There isn’t enough local space. Free up storage and try again."
        case .meshLimit: return "Use a smaller region with up to 300,000 triangles and 1 million vertices."
        case .invalidName: return "Enter a name between 1 and 80 characters."
        case .wrongKind: return "This edit belongs to a different project."
        case .busy: return "Finish or discard the interrupted photo job before starting another."
        }
    }
}

public enum SourceKind: String, Codable, Sendable {
    case lidar, photos, roomPlan, stl, exampleRoom, exampleCube
    public var isRoom: Bool { self == .roomPlan || self == .exampleRoom }
    public var isExample: Bool { self == .exampleRoom || self == .exampleCube }
    public var title: String {
        switch self {
        case .lidar: return "LiDAR mesh"
        case .photos: return "Photo model"
        case .roomPlan: return "Room scan"
        case .stl: return "STL import"
        case .exampleRoom: return "Room example"
        case .exampleCube: return "Cube example"
        }
    }
}

public struct ScanProject: Identifiable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public let kind: SourceKind
    public var created, updated: Date
    public var schema = 2
    public let environment: String
    public let pipeline: String
    public let frame: String
    public let stlUnit: String
    public var revision: UUID
    public var previous: UUID?
    public var sourceFiles: [String]
    /// Pairs of points sampled from the saved geometry, for a lightweight gallery preview.
    public var sketch: [PlanPoint]
}

public struct LibraryListing: Sendable {
    public let projects: [ScanProject]
    public let unreadable: [UUID]
    public let pending: Bool
    public let canRebuild: Bool
}

public enum ProjectContent: Sendable {
    case room(RoomDocument)
    case object(current: TriangleMesh, original: TriangleMesh)
}

public struct OpenProject: Sendable {
    public let metadata: ScanProject
    public let content: ProjectContent
    public let assets: URL
    public let recovered: Bool
}

public actor ProjectStore {
    private let root: URL
    private let environment: String
    private let fm = FileManager.default
    private let availableBytes: @Sendable (URL) throws -> Int64
    public nonisolated let pending: URL
    private let manifest = "Project.json"

    public init(root: URL, environment: String,
                availableBytes: @escaping @Sendable (URL) throws -> Int64 = { url in
                    let info = try FileManager.default.attributesOfFileSystem(forPath: url.path)
                    return (info[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
                }) {
        self.root = root
        self.pending = root.appendingPathComponent("PendingPhotos", isDirectory: true)
        self.environment = environment
        self.availableBytes = availableBytes
    }

    private func package(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString + ".lidar", isDirectory: true)
    }

    private func prepare(bytes: Int = 0) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        guard try availableBytes(root) >= Int64(bytes) + 32_000_000 else { throw ProjectError.storage }
        try Task.checkCancellation()
    }

    private func read(_ file: URL, limit: Int) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let bytes = info.fileSize,
              bytes <= limit else { throw ProjectError.damaged }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count <= limit else { throw ProjectError.damaged }
        return data
    }

    private func write(_ project: ScanProject, in folder: URL) throws {
        let bytes = try JSONEncoder().encode(project)
        try Task.checkCancellation()
        try bytes.write(to: folder.appendingPathComponent(manifest), options: .atomic)
    }

    private func metadata(_ id: UUID) throws -> ScanProject {
        let folder = package(id)
        let bytes = try read(folder.appendingPathComponent(manifest), limit: 512_000)
        struct Header: Decodable { let schema: Int }
        let schema = try JSONDecoder().decode(Header.self, from: bytes).schema
        guard schema == 1 || schema == 2 else { throw ProjectError.version }
        var project = try JSONDecoder().decode(ScanProject.self, from: bytes)
        guard project.id == id else { throw ProjectError.damaged }
        // v1 used the same payload, without a previous-revision pointer.
        if schema == 1 {
            project.schema = 2
            project.previous = nil
            try write(project, in: folder)
        }
        return project
    }

    public func list() throws -> LibraryListing {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var projects: [ScanProject] = []
        var unreadable: [UUID] = []
        for path in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            if path.pathExtension == "partial", UUID(uuidString: path.deletingPathExtension().lastPathComponent) != nil {
                try? fm.removeItem(at: path)
                continue
            }
            guard path.pathExtension == "lidar",
                  let id = UUID(uuidString: path.deletingPathExtension().lastPathComponent) else { continue }
            do { projects.append(try metadata(id)) }
            catch { unreadable.append(id) }
        }
        return LibraryListing(projects: projects.sorted { $0.updated > $1.updated }, unreadable: unreadable,
                              pending: fm.fileExists(atPath: pending.path),
                              canRebuild: fm.fileExists(atPath: pending.appendingPathComponent("ReadyForRebuild").path))
    }

    private func validatedName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.count) else { throw ProjectError.invalidName }
        return name
    }

    private func check(_ room: RoomDocument) throws {
        guard !room.walls.isEmpty, room.walls.count <= 2048, room.placements.count <= 1024,
              room.openings.count <= 4096, room.floor.count <= 8192,
              Set(room.walls.map(\.id)).count == room.walls.count,
              Set(room.openings.map(\.id)).count == room.openings.count,
              Set(room.placements.map(\.id)).count == room.placements.count,
              room.walls.allSatisfy({ $0.height > 0 && $0.start != $0.end }) else { throw ProjectError.damaged }
        for item in room.placements {
            let d = item.asset.dimensions
            guard d.x > 0, d.y > 0, d.z > 0, item.scale > 0 else { throw ProjectError.damaged }
            if let file = item.asset.file {
                guard !file.contains("/"), !file.contains("\\"), file.lowercased().hasSuffix(".usdz") else {
                    throw ProjectError.damaged
                }
            }
        }
    }

    private func encoded(_ content: ProjectContent) throws -> (Data, [PlanPoint]) {
        switch content {
        case .room(let room):
            try check(room)
            let data = try JSONEncoder().encode(room)
            guard data.count <= 8_000_000 else { throw ProjectError.damaged }
            return (data, room.walls.prefix(256).flatMap { [$0.start, $0.end] })
        case .object(let mesh, _):
            let data = try MeshFile.encode(mesh)
            func iso(_ index: UInt32) -> PlanPoint {
                let p = mesh.positions[Int(index)]
                return PlanPoint(Double(p.x) - Double(p.z),
                                 0.45 * (Double(p.x) + Double(p.z)) - Double(p.y))
            }
            var lines: [PlanPoint] = []
            for i in stride(from: 0, to: mesh.indices.count, by: 3 * max(1, mesh.indices.count / 480)) {
                let j = mesh.indices
                let a = iso(j[i]), b = iso(j[i + 1]), c = iso(j[i + 2])
                lines += [a, b, b, c, c, a]
            }
            return (data, lines)
        }
    }

    private func create(name: String, kind: SourceKind, content: ProjectContent,
                        raw: Data? = nil, map: Data? = nil, retainPhotos: Bool = false) throws -> ScanProject {
        let (data, sketch) = try encoded(content)
        try prepare(bytes: data.count + (raw?.count ?? 0) + (map?.count ?? 0))
        let id = UUID(), now = Date(), rev = UUID()
        let folder = root.appendingPathComponent(id.uuidString + ".partial")
        try fm.createDirectory(at: folder.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        var files = ["Source"]
        try data.write(to: folder.appendingPathComponent("Source"))
        let firstRevision = folder.appendingPathComponent(rev.uuidString)
        do { try fm.linkItem(at: folder.appendingPathComponent("Source"), to: firstRevision) }
        catch { try data.write(to: firstRevision) }
        for (name, file) in [("CapturedRoom.json", raw), ("WorldMap", map)] {
            if let file {
                guard file.count <= 128_000_000 else { throw ProjectError.damaged }
                try file.write(to: folder.appendingPathComponent(name))
                files.append(name)
            }
        }
        if retainPhotos {
            try fm.copyItem(at: pending, to: folder.appendingPathComponent("Photos"))
            files.append("Photos")
        }
        let project = ScanProject(id: id, name: try validatedName(name), kind: kind, created: now,
                                  updated: now, environment: environment, pipeline: "1.0",
                                  frame: "RH Y-up m", stlUnit: "mm", revision: rev, sourceFiles: files, sketch: sketch)
        try write(project, in: folder)
        try fm.moveItem(at: folder, to: package(id))
        return project
    }

    public func createObject(name: String, mesh: TriangleMesh, kind: SourceKind,
                             retainPhotos: Bool = false) throws -> ScanProject {
        guard !kind.isRoom else { throw ProjectError.wrongKind }
        let project = try create(name: name, kind: kind, content: .object(current: mesh, original: mesh),
                                 retainPhotos: retainPhotos && kind == .photos)
        if kind == .photos { try? discardPending() }
        return project
    }

    public func createRoom(name: String, room: RoomDocument, kind: SourceKind,
                           raw: Data? = nil, map: Data? = nil) throws -> ScanProject {
        guard kind.isRoom else { throw ProjectError.wrongKind }
        return try create(name: name, kind: kind, content: .room(room), raw: raw, map: map)
    }

    public func open(_ id: UUID) throws -> OpenProject {
        let project = try metadata(id)
        let folder = package(id)
        var choices = [project.revision.uuidString]
        if let previous = project.previous { choices.append(previous.uuidString) }
        choices.append("Source")
        let original = project.kind.isRoom ? nil :
            try MeshFile.decode(read(folder.appendingPathComponent("Source"), limit: MeshFile.maximumBytes))
        for (i, file) in choices.enumerated() {
            do {
                let data = try read(folder.appendingPathComponent(file), limit: MeshFile.maximumBytes)
                let content: ProjectContent
                if let original {
                    content = .object(current: try MeshFile.decode(data), original: original)
                } else {
                    let room = try JSONDecoder().decode(RoomDocument.self, from: data)
                    try check(room)
                    content = .room(room)
                }
                return OpenProject(metadata: project, content: content,
                                   assets: folder.appendingPathComponent("Assets"), recovered: i > 0)
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        throw ProjectError.damaged
    }

    public func worldMap(_ id: UUID) throws -> Data? {
        let file = package(id).appendingPathComponent("WorldMap")
        return fm.fileExists(atPath: file.path) ? try read(file, limit: 128_000_000) : nil
    }

    public func save(_ id: UUID, content: ProjectContent) throws {
        var project = try metadata(id)
        switch content {
        case .room where !project.kind.isRoom, .object where project.kind.isRoom:
            throw ProjectError.wrongKind
        default: break
        }
        let (data, sketch) = try encoded(content)
        try prepare(bytes: data.count)
        let folder = package(id)
        project.previous = project.revision
        project.revision = UUID()
        project.sketch = sketch
        project.updated = Date()
        let file = folder.appendingPathComponent(project.revision.uuidString)
        try data.write(to: file, options: .atomic)
        do { try write(project, in: folder) }
        catch { try? fm.removeItem(at: file); throw error }
        // Interrupted writes may leave unreferenced payloads. Never prune the source or current pair.
        for entry in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            if let rev = UUID(uuidString: entry.lastPathComponent), rev != project.revision, rev != project.previous {
                try? fm.removeItem(at: entry)
            }
        }
    }

    public func rename(_ id: UUID, to name: String) throws {
        var project = try metadata(id)
        project.name = try validatedName(name)
        project.updated = Date()
        try write(project, in: package(id))
    }

    /// Flip between the two committed versions without mutating either payload.
    public func restorePrevious(_ id: UUID) throws {
        var project = try metadata(id)
        guard let previous = project.previous else { throw ProjectError.damaged }
        let folder = package(id)
        let bytes = try read(folder.appendingPathComponent(previous.uuidString), limit: MeshFile.maximumBytes)
        let content: ProjectContent
        if project.kind.isRoom {
            content = .room(try JSONDecoder().decode(RoomDocument.self, from: bytes))
        } else {
            let mesh = try MeshFile.decode(bytes)
            content = .object(current: mesh, original: mesh)
        }
        project.sketch = try encoded(content).1
        project.previous = project.revision
        project.revision = previous
        project.updated = Date()
        try write(project, in: folder)
    }

    /// Call only from the gallery after closing the editor and its in-memory undo stack.
    /// A corrupt revision stops cleanup before removal, preserving potentially referenced files.
    public func clearUnusedAssets(_ id: UUID) throws -> Int {
        let project = try metadata(id)
        guard project.kind.isRoom else { throw ProjectError.wrongKind }
        let folder = package(id)
        var keep = Set<String>()
        let versions = ["Source", project.revision.uuidString] + (project.previous.map { [$0.uuidString] } ?? [])
        for name in versions {
            let data = try read(folder.appendingPathComponent(name), limit: 8_000_000)
            let room = try JSONDecoder().decode(RoomDocument.self, from: data)
            try check(room)
            keep.formUnion(room.placements.compactMap { $0.asset.file })
        }
        var count = 0
        let assets = folder.appendingPathComponent("Assets")
        for url in try fm.contentsOfDirectory(at: assets, includingPropertiesForKeys: [.isRegularFileKey]) {
            try Task.checkCancellation()
            guard url.pathExtension == "usdz", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  !keep.contains(url.lastPathComponent),
                  try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try fm.removeItem(at: url)
            count += 1
        }
        return count
    }

    public func duplicate(_ id: UUID) throws {
        try prepare()
        var copy = try metadata(id)
        copy.id = UUID()
        copy.created = Date()
        copy.updated = copy.created
        copy.name = String(copy.name.prefix(75)) + " copy"
        let folder = root.appendingPathComponent(copy.id.uuidString + ".partial")
        defer { try? fm.removeItem(at: folder) }
        try fm.copyItem(at: package(id), to: folder)
        try write(copy, in: folder)
        try fm.moveItem(at: folder, to: package(copy.id))
    }

    public func delete(_ id: UUID) throws { try fm.removeItem(at: package(id)) }

    public func beginPhotos() throws -> URL {
        try prepare(bytes: 1_000_000_000)
        guard !fm.fileExists(atPath: pending.path) else { throw ProjectError.busy }
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        return pending
    }

    public func discardPending() throws {
        if fm.fileExists(atPath: pending.path) { try fm.removeItem(at: pending) }
    }

    public func removePhotos(_ id: UUID) throws {
        var project = try metadata(id)
        let folder = package(id)
        let photos = folder.appendingPathComponent("Photos")
        if fm.fileExists(atPath: photos.path) { try fm.removeItem(at: photos) }
        project.sourceFiles.removeAll { $0 == "Photos" }
        try write(project, in: folder)
    }
}
