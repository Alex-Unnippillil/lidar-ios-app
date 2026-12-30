import SwiftUI
import Combine
import RealityKit
import ImageIO
import StudioCore

@MainActor
enum FurnitureModels {
    private static let cache: NSCache<NSString, Entity> = {
        let c = NSCache<NSString, Entity>()
        c.countLimit = 6
        return c
    }()

    static func block(_ part: PlanBlock) -> ModelEntity {
        let rgb = part.color
        let color = UIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
        let mesh = MeshResource.generateBox(size: SIMD3<Float>(part.size))
        let model = ModelEntity(mesh: mesh, materials: [SimpleMaterial(color: color, roughness: 0.9, isMetallic: false)])
        model.position = SIMD3<Float>(part.origin)
        model.orientation = simd_quatf(angle: Float(part.yaw), axis: [0, 1, 0])
        return model
    }

    static func entity(_ asset: FurnitureAsset, directory: URL) async throws -> Entity {
        let key = (asset.file == nil ? asset.id : directory.path + "/" + asset.id) as NSString
        if let cached = cache.object(forKey: key) { return cached.clone(recursive: true) }

        let model = Entity()
        if let file = asset.file {
            guard file == (file as NSString).lastPathComponent, file.hasSuffix(".usdz") else {
                throw AssetArchive.Issue.package
            }
            let url = directory.appendingPathComponent(file)
            let imported = try await load(url)
            model.addChild(imported)
            let bounds = model.visualBounds(recursive: true, relativeTo: model)
            guard simd_length(SIMD3<Double>(bounds.extents) - asset.dimensions) < 0.001 else {
                throw AssetArchive.Issue.model
            }
            imported.position -= [bounds.center.x, bounds.min.y, bounds.center.z]
        } else {
            for part in asset.parts { model.addChild(block(part)) }
        }
        cache.setObject(model, forKey: key)
        return model.clone(recursive: true)
    }

    private static func load(_ url: URL) async throws -> Entity {
        for try await root in Entity.loadAsync(contentsOf: url).values {
            try Task.checkCancellation()
            return root
        }
        try Task.checkCancellation()
        throw AssetArchive.Issue.model
    }

    static func importing(_ source: URL, into directory: URL) async throws -> FurnitureAsset {
        let id = UUID().uuidString
        let destination = directory.appendingPathComponent(id + ".usdz")
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let info = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  let size = info.fileSize, size <= AssetArchive.maxBytes else { throw AssetArchive.Issue.size }
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            var pixels = 0
            try AssetArchive.validate(data) { texture in
                guard let reader = CGImageSourceCreateWithData(texture as CFData, nil),
                      let properties = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      (1...4096).contains(width), (1...4096).contains(height) else { throw AssetArchive.Issue.size }
                pixels += width * height
                guard pixels <= 24_000_000 else { throw AssetArchive.Issue.size }
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        }.value
        do {
            try Task.checkCancellation()
            let root = try await load(destination)
            let container = Entity()
            container.addChild(root)
            // Include the root's own transform as well as all descendant transforms.
            let bounds = container.visualBounds(recursive: true, relativeTo: container)
            let size = SIMD3<Double>(bounds.extents)
            guard [size.x, size.y, size.z].allSatisfy({ (0.01...20).contains($0) }) else {
                throw AssetArchive.Issue.model
            }
            return FurnitureAsset(id: id, name: String(source.deletingPathExtension().lastPathComponent.prefix(36)),
                                  file: destination.lastPathComponent, dimensions: size, license: "User supplied", verified: false)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}

/// Non-AR orbit view. No camera session runs when opening a saved plan.
struct RoomScene: UIViewRepresentable {
    let room: RoomDocument
    let directory: URL
    let wallsVisible: Bool
    let viewpoint: Int
    let failed: (String) -> Void

    func makeCoordinator() -> Orbit { Orbit() }

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.environment.background = .color(UIColor(red: 0.88, green: 0.91, blue: 0.92, alpha: 1))
        let orbit = context.coordinator
        view.scene.addAnchor(orbit.anchor)
        view.addGestureRecognizer(UIPanGestureRecognizer(target: orbit, action: #selector(Orbit.pan(_:))))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: orbit, action: #selector(Orbit.pinch(_:))))
        return view
    }

    func updateUIView(_ view: ARView, context: Context) {
        let orbit = context.coordinator
        orbit.walls.isEnabled = wallsVisible
        if orbit.document != room {
            orbit.populate(room, directory: directory, failed: failed)
        }
        if viewpoint != orbit.viewpoint {
            orbit.viewpoint = viewpoint
            orbit.azimuth = viewpoint.isMultiple(of: 2) ? 0.55 : 0
            orbit.tilt = viewpoint.isMultiple(of: 2) ? 0.88 : 1.56
            orbit.zoom = 1
            orbit.updateCamera()
        }
    }

    static func dismantleUIView(_ uiView: ARView, coordinator: Orbit) {
        coordinator.loading?.cancel()
        coordinator.anchor.removeFromParent()
    }

    @MainActor final class Orbit: NSObject {
        let camera = PerspectiveCamera()
        let anchor = AnchorEntity(world: SIMD3<Float>.zero)
        let walls = Entity()
        private let contents = Entity()
        var document: RoomDocument?
        var viewpoint = 0
        var azimuth: Float = 0.55
        var tilt: Float = 0.88
        var zoom: Float = 1
        private var radius: Float = 6
        private var target = SIMD3<Float>.zero
        var loading: Task<Void, Never>?

        override init() {
            super.init()
            anchor.addChild(camera)
            anchor.addChild(walls)
            anchor.addChild(contents)
            let light = DirectionalLight()
            light.light.intensity = 1600
            anchor.addChild(light)
            light.look(at: .zero, from: [3, 7, 5], relativeTo: anchor)
        }

        func populate(_ room: RoomDocument, directory: URL, failed: @escaping (String) -> Void) {
            loading?.cancel()
            document = room
            for node in Array(walls.children) { node.removeFromParent() }
            for node in Array(contents.children) { node.removeFromParent() }
            for wall in room.walls {
                for block in room.wallBlocks(for: wall) { walls.addChild(FurnitureModels.block(block)) }
            }
            let mid = room.planCenter
            target = [Float(mid.x), Float(room.elevation + 0.7), Float(mid.y)]
            radius = Float(max(3, (room.planBounds.max - room.planBounds.min).metres * 1.25))
            updateCamera()
            loading = Task { [weak self] in
                do {
                    let outline = room.boundary
                    if !outline.isEmpty {
                        let triangles = await Task.detached { Footprint.triangles(outline) }.value
                        try Task.checkCancellation()
                        guard !triangles.isEmpty else { throw PlanEditError.crossing }
                        var floor = MeshDescriptor(name: "Floor")
                        floor.positions = MeshBuffers.Positions(outline.map {
                            SIMD3(Float($0.x), Float(room.elevation), Float($0.y))
                        })
                        floor.primitives = .triangles(triangles)
                        let mesh = try MeshResource.generate(from: [floor])
                        let color = UIColor(red: 0.77, green: 0.67, blue: 0.54, alpha: 1)
                        let material = SimpleMaterial(color: color, isMetallic: false)
                        self?.contents.addChild(ModelEntity(mesh: mesh, materials: [material]))
                    }
                    for item in room.placements {
                        let entity = try await FurnitureModels.entity(item.asset, directory: directory)
                        try Task.checkCancellation()
                        entity.position = [Float(item.center.x), Float(room.elevation), Float(item.center.y)]
                        entity.orientation = simd_quatf(angle: Float(item.yaw), axis: [0, 1, 0])
                        entity.scale = SIMD3(repeating: Float(item.scale))
                        self?.contents.addChild(entity)
                    }
                } catch {
                    if !Task.isCancelled { failed(error.localizedDescription) }
                }
            }
        }

        func updateCamera() {
            let direction = SIMD3(sin(azimuth) * cos(tilt), sin(tilt), cos(azimuth) * cos(tilt))
            camera.look(at: target, from: target + direction * (radius / zoom), relativeTo: anchor)
        }

        @objc func pan(_ gesture: UIPanGestureRecognizer) {
            let delta = gesture.translation(in: gesture.view)
            azimuth -= Float(delta.x) * 0.01
            tilt = max(0.04, min(1.56, tilt + Float(delta.y) * 0.01))
            gesture.setTranslation(.zero, in: gesture.view)
            updateCamera()
        }

        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            zoom = max(0.5, min(8, zoom * Float(gesture.scale)))
            gesture.scale = 1
            updateCamera()
        }
    }
}
