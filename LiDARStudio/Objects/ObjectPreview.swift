import SceneKit
import SwiftUI
import StudioCore
import simd

/// Prepare flat normals and interleaved vertex buffers off the UI executor.
/// Display coordinates are normalized only here. Export always uses full project data.
struct ObjectPreviewData: Sendable {
    let id = UUID()
    let bounds: ObjectBounds
    let scale: Float
    let vertices: Data
    let indices: Data
    let count: Int
    let faceCount: Int
    let report: MeshValidationReport

    init(_ mesh: TriangleMesh) throws {
        report = try MeshValidationReport(mesh: mesh)
        guard let box = ObjectBounds(mesh) else { throw ObjectError.noFaces }
        bounds = box
        let extent = max(box.size.x, box.size.y, box.size.z)
        guard extent > 0 else { throw ObjectError.noFaces }
        let factor: Float = 1 / extent
        scale = factor
        faceCount = mesh.indices.count / 3
        let cap = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue ? 35_000 : 120_000
        let hop = max(1, (faceCount + cap - 1) / cap)
        var buffer = [Float]()
        buffer.reserveCapacity(min(faceCount, cap) * 18)
        for i in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3 * hop) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let a = Int(mesh.indices[i]), b = Int(mesh.indices[i+1]), c = Int(mesh.indices[i+2])
            guard max(a,b,c) < mesh.positions.count else { continue }
            let p = (mesh.positions[a] - box.center) * factor
            let q = (mesh.positions[b] - box.center) * factor
            let r = (mesh.positions[c] - box.center) * factor
            let normal = simd_normalize(simd_cross(q-p, r-p))
            guard normal.x.isFinite, normal.y.isFinite, normal.z.isFinite else { continue }
            for v in [p,q,r] {
                buffer.append(contentsOf: [v.x,v.y,v.z,normal.x,normal.y,normal.z])
            }
        }
        count = buffer.count / 6
        guard count > 0 else { throw ObjectError.noFaces }
        vertices = buffer.withUnsafeBytes { Data($0) }
        indices = Array(UInt32(0)..<UInt32(count)).withUnsafeBytes { Data($0) }
    }
}

struct ObjectPreview: UIViewRepresentable {
    let data: ObjectPreviewData
    let crop: ObjectBounds?
    let wireframe: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Coordinator {
        var revision: UUID?
        let shape = SCNNode()
        let frame = SCNNode()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(red: 0.056, green: 0.105, blue: 0.14, alpha: 1)
        let scene = SCNScene()
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 42
        camera.camera?.zNear = 0.005
        camera.camera?.zFar = 100
        camera.position = SCNVector3(1.4, 1.12, 1.78)
        camera.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(context.coordinator.shape)
        scene.rootNode.addChildNode(context.coordinator.frame)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 340
        scene.rootNode.addChildNode(ambient)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 880
        sun.position = SCNVector3(2, 4, 1)
        sun.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(sun)
        let rim = SCNNode()
        rim.light = SCNLight()
        rim.light?.type = .directional
        rim.light?.color = UIColor.systemTeal
        rim.light?.intensity = 650
        rim.position = SCNVector3(-2, 1, -1)
        rim.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(rim)
        view.scene = scene
        view.pointOfView = camera
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.target = SCNVector3Zero
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 60
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let state = context.coordinator
        view.defaultCameraController.inertiaEnabled = !reduceMotion
        if state.revision != data.id {
            state.revision = data.id
            func source(_ semantic: SCNGeometrySource.Semantic, _ offset: Int) -> SCNGeometrySource {
                SCNGeometrySource(data: data.vertices, semantic: semantic, vectorCount: data.count,
                                  usesFloatComponents: true, componentsPerVector: 3,
                                  bytesPerComponent: 4, dataOffset: offset, dataStride: 24)
            }
            let element = SCNGeometryElement(data: data.indices, primitiveType: .triangles,
                                             primitiveCount: data.count / 3, bytesPerIndex: 4)
            let geometry = SCNGeometry(sources: [source(.vertex, 0), source(.normal, 12)], elements: [element])
            let material = SCNMaterial()
            material.lightingModel = .blinn
            material.diffuse.contents = UIColor(red: 0.72, green: 0.88, blue: 0.89, alpha: 1)
            material.specular.contents = UIColor(white: 0.3, alpha: 1)
            material.isDoubleSided = true
            geometry.materials = [material]
            state.shape.geometry = geometry
        }
        state.shape.geometry?.firstMaterial?.fillMode = wireframe ? .lines : .fill
        if let crop {
            let s = crop.size * data.scale
            let frame = SCNBox(width: CGFloat(s.x), height: CGFloat(s.y), length: CGFloat(s.z), chamferRadius: 0)
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = UIColor.systemOrange
            material.isDoubleSided = true
            material.fillMode = .lines
            material.readsFromDepthBuffer = false
            frame.materials = [material]
            state.frame.renderingOrder = 10
            state.frame.geometry = frame
            state.frame.simdPosition = (crop.center - data.bounds.center) * data.scale
        } else {
            state.frame.geometry = nil
        }
    }
}
