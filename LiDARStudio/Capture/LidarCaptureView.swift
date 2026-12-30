#if !targetEnvironment(simulator)
import ARKit
import RealityKit
import SwiftUI
import StudioCore
import os

extension SIMD4 where Scalar == Float {
    var scanXYZ: SIMD3<Float> { [x, y, z] }
}

extension CaptureTransform {
    init(_ matrix: simd_float4x4) {
        let c = matrix.columns
        self.init(c.0.scanXYZ, c.1.scanXYZ, c.2.scanXYZ, c.3.scanXYZ)
    }
}

struct CameraSurface: UIViewRepresentable {
    let view: ARView
    func makeUIView(context: Context) -> ARView { view }
    func updateUIView(_ uiView: ARView, context: Context) {}
    static func dismantleUIView(_ uiView: ARView, coordinator: ()) { uiView.session.pause() }
}

struct AimMark: View {
    var body: some View {
        ZStack {
            Circle().stroke(.white, lineWidth: 2).frame(width: 28, height: 28)
            Circle().fill(.white).frame(width: 5, height: 5)
        }.shadow(color: .black, radius: 1).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Leave the centre reticle unobstructed on compact and rotated displays. The controls
/// scroll when Dynamic Type or a short viewport needs more space.
struct CameraTray: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { area in
            let wide = area.size.width > area.size.height
            let height = wide ? area.size.height : max(112, area.size.height / 2 - 45)
            let width = wide ? area.size.width * 0.44 : min(560, area.size.width)
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }
            }
            .frame(maxWidth: width, maxHeight: height, alignment: .bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: wide ? .bottomTrailing : .bottom)
        }
    }
}

/// Metal data is copied before each delegate callback returns. All mutation and status reads
/// are serialized on the AR delegate queue. SwiftUI polls counts without retaining ARFrames.
private final class MeshReceiver: NSObject, ARSessionDelegate {
    let queue = DispatchQueue(label: "studio.capture.mesh", qos: .userInitiated)
    private var revision: UInt64 = 0
    private struct State: Sendable {
        var cache = LatestMesh()
        var failure: String?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func status() async -> (count: Int, error: String?) {
        await withCheckedContinuation { continuation in
            queue.async { [state] in
                continuation.resume(returning: state.withLock { ($0.cache.triangleCount, $0.failure) })
            }
        }
    }

    func latest() async throws -> LatestMesh {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [state] in
                let snapshot = state.withLock { $0 }
                if let error = snapshot.failure {
                    continuation.resume(throwing: NSError(domain: "Studio.Capture", code: 1,
                                                         userInfo: [NSLocalizedDescriptionKey: error]))
                } else { continuation.resume(returning: snapshot.cache) }
            }
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) { replace(anchors) }
    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) { replace(anchors) }
    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        for anchor in anchors { state.withLock { $0.cache.remove(anchor.identifier) } }
    }
    func sessionWasInterrupted(_ session: ARSession) {
        state.withLock { $0.failure = "Tracking interrupted. Restart to keep the mesh in a single coordinate frame." }
    }
    func session(_ session: ARSession, didFailWithError error: Error) {
        state.withLock { $0.failure = error.localizedDescription }
    }

    private func replace(_ anchors: [ARAnchor]) {
        guard state.withLock({ $0.failure == nil }) else { return }
        for case let anchor as ARMeshAnchor in anchors {
            do {
                let vertices = anchor.geometry.vertices
                let faces = anchor.geometry.faces
                guard vertices.format == .float3, vertices.componentsPerVector == 3,
                      faces.primitiveType == .triangle, faces.indexCountPerPrimitive == 3 else {
                    throw CaptureIssue.buffers
                }
                let id = anchor.identifier
                guard faces.count > 0 else { state.withLock { $0.cache.remove(id) }; continue }
                let points = try MeshBufferReader.vertices(
                    UnsafeRawBufferPointer(start: vertices.buffer.contents(), count: vertices.buffer.length),
                    offset: vertices.offset, count: vertices.count, stride: vertices.stride)
                let indices = try MeshBufferReader.triangles(
                    UnsafeRawBufferPointer(start: faces.buffer.contents(), count: faces.buffer.length),
                    count: faces.count, indexBytes: faces.bytesPerIndex, vertexCount: vertices.count)
                revision += 1
                let snapshot = MeshSnapshot(id: id, revision: revision, timestamp: Date.timeIntervalSinceReferenceDate,
                    localToProject: CaptureTransform(anchor.transform),
                    mesh: TriangleMesh(positions: points, indices: indices))
                try state.withLock { try $0.cache.update(snapshot) }
            } catch {
                state.withLock { $0.failure = error.localizedDescription }
                return
            }
        }
    }
}

@MainActor
private final class LidarPass: ObservableObject {
    let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    private let receiver = MeshReceiver()
    private var guide: AnchorEntity?
    private var lastSample = -Double.infinity
    private var clock = FrameClock()
    private var running = false
    @Published var center: SIMD3<Float>?
    @Published var radius: Float = 0.3
    @Published var covered = Set<Int>()
    @Published var status = "Move slowly while tracking starts."
    @Published var count = 0
    @Published var failure: String?
    @Published var tracking = false
    @Published var reduced = false
    @Published var busy = false

    func start() {
        guard !running, failure == nil else { return }
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else {
            failure = "Mesh reconstruction requires a supported LiDAR device."
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        configuration.sceneReconstruction = .mesh
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        view.session.delegateQueue = receiver.queue
        view.session.delegate = receiver
        view.debugOptions.insert(.showSceneUnderstanding)
        view.session.run(configuration)
        running = true
    }

    func stop() {
        view.session.pause()
        running = false
    }

    func update() async {
        guard running, !busy else { return }
        let current = await receiver.status()
        guard running, !busy, !Task.isCancelled else { return }
        if let error = current.error {
            failure = error
            stop()
            return
        }
        count = current.count
        let thermal = ProcessInfo.processInfo.thermalState
        reduced = thermal == .serious || thermal == .critical
        if reduced, view.debugOptions.contains(.showSceneUnderstanding) {
            view.debugOptions.remove(.showSceneUnderstanding)
        } else if !reduced, !view.debugOptions.contains(.showSceneUnderstanding) {
            view.debugOptions.insert(.showSceneUnderstanding)
        }

        guard let frame = view.session.currentFrame, case .normal = frame.camera.trackingState,
              clock.isCurrent(frame.timestamp) else {
            tracking = false
            status = "Tracking limited. Move slowly back to a well-lit, textured area."
            return
        }
        tracking = true
        guard frame.timestamp - lastSample > (reduced ? 0.6 : 0.15) else { return }
        lastSample = frame.timestamp
        if let center {
            let position = frame.camera.transform.columns.3.scanXYZ
            let delta = position - center
            if simd_length(delta) > 0.05,
               simd_dot(simd_normalize(delta), frame.camera.transform.columns.2.scanXYZ) > 0.85 {
                let angle = atan2(delta.z, delta.x) + .pi
                covered.insert(Int(angle / (.pi * 2) * 12) % 12)
            }
            status = covered.count >= 10
                ? "Check the top and low edges. Inspect the underside separately."
                : "Circle the stationary object slowly. Keep the box in view."
        } else {
            status = "Aim at the object’s centre. Avoid glass and reflective surfaces."
        }
    }

    func aim() {
        guard let frame = view.session.currentFrame, case .normal = frame.camera.trackingState,
              clock.isCurrent(frame.timestamp) else { return }
        var point = rawDepthTarget(frame)
        if point == nil {
            let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            point = view.raycast(from: middle, allowing: .estimatedPlane, alignment: .any)
                .first?.worldTransform.columns.3.scanXYZ
        }
        guard let point else {
            status = "No reliable surface. Move closer or change the viewing angle."
            return
        }
        center = point
        covered.removeAll()
        drawGuide()
    }

    func drawGuide() {
        guard let center else { return }
        guide?.removeFromParent()
        let box = AnchorEntity(world: center)
        let material = UnlitMaterial(color: .systemTeal)
        for axis in 0...2 {
            var size = SIMD3<Float>(repeating: 0.003)
            size[axis] = radius * 2
            let edge = MeshResource.generateBox(size: size)
            for a in [-radius, radius] {
                for b in [-radius, radius] {
                    let bar = ModelEntity(mesh: edge, materials: [material])
                    bar.position[(axis + 1) % 3] = a
                    bar.position[(axis + 2) % 3] = b
                    box.addChild(bar)
                }
            }
        }
        view.scene.addAnchor(box)
        guide = box
    }

    func finish() async throws -> TriangleMesh {
        guard let center else { throw CaptureIssue.empty }
        busy = true
        defer { busy = false }
        view.session.pause()
        let snapshot = try await receiver.latest()
        try Task.checkCancellation()
        let radius = self.radius
        let work = Task.detached(priority: .userInitiated) {
            try snapshot.merged(center: center, radius: radius)
        }
        do {
            return try await withTaskCancellationHandler(operation: { try await work.value },
                                                         onCancel: { work.cancel() })
        } catch {
            if running, !Task.isCancelled, let configuration = view.session.configuration {
                view.session.run(configuration)
            }
            throw error
        }
    }

    /// Use raw depth only for target selection, leaving reconstruction to ARKit. No RGB or
    /// depth frame escapes this call. Map the reticle back through the live orientation/crop.
    private func rawDepthTarget(_ frame: ARFrame) -> SIMD3<Float>? {
        guard let depth = frame.sceneDepth, let confidence = depth.confidenceMap,
              let orientation = view.window?.windowScene?.interfaceOrientation,
              !view.bounds.isEmpty else { return nil }
        let map = depth.depthMap
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32,
              CVPixelBufferGetPixelFormatType(confidence) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferGetWidth(confidence) == w, CVPixelBufferGetHeight(confidence) == h,
              CVPixelBufferLockBaseAddress(map, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard CVPixelBufferLockBaseAddress(confidence, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(confidence, .readOnly) }
        let transform = frame.displayTransform(for: orientation, viewportSize: view.bounds.size)
        let point = CGPoint(x: 0.5, y: 0.5).applying(transform.inverted())
        guard (0..<1).contains(point.x), (0..<1).contains(point.y),
              let pixels = CVPixelBufferGetBaseAddress(map),
              let scores = CVPixelBufferGetBaseAddress(confidence) else { return nil }
        let x = Int(point.x * CGFloat(w)), y = Int(point.y * CGFloat(h))
        let distance = pixels.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(map) + x * 4, as: Float.self)
        let quality = scores.load(fromByteOffset: y * CVPixelBufferGetBytesPerRow(confidence) + x, as: UInt8.self)
        let resolution = frame.camera.imageResolution
        let k = frame.camera.intrinsics.columns
        return DepthProjection.unproject(pixel: [Float(x), Float(y)], depth: distance, confidence: quality,
            mapSize: [Float(w), Float(h)], imageSize: [Float(resolution.width), Float(resolution.height)],
            focal: [k.0.x, k.1.y], principal: [k.2.x, k.2.y], camera: CaptureTransform(frame.camera.transform))
    }
}

@MainActor
struct LidarCaptureView: View {
    let complete: (TriangleMesh) -> Void
    let cancel: () -> Void
    @StateObject private var pass = LidarPass()
    @State private var work: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        ZStack {
            CameraSurface(view: pass.view).overlay { AimMark() }.ignoresSafeArea()
            VStack {
                HStack {
                    Button("Cancel", action: cancel)
                    Spacer()
                    Label("LiDAR", systemImage: "cube.transparent")
                }.padding().background(.ultraThinMaterial, in: Capsule())
                Spacer()
                VStack(spacing: 12) {
                    if let failure = pass.failure {
                        Text(failure)
                    } else if pass.busy {
                        ProgressView("Preparing geometry…")
                    } else {
                        Text(pass.status).font(.headline)
                        if pass.reduced { Text("Device warm. Mesh overlay paused.").font(.caption) }
                        if pass.center != nil {
                            ProgressView(value: Double(pass.covered.count), total: 12)
                            Text("\(pass.covered.count)/12 viewing angles • \(pass.count) scene triangles")
                                .font(.caption.monospacedDigit())
                            HStack {
                                Text("Box")
                                Slider(value: $pass.radius, in: 0.08...1.25, step: 0.01, onEditingChanged: { _ in
                                    pass.drawGuide()
                                }).accessibilityLabel("Scan box side")
                                Text("\(Int((pass.radius * 200).rounded())) cm").monospacedDigit()
                            }
                            Text("Keep the entire object inside. Trim the support in the editor.")
                                .font(.caption)
                        }
                        HStack {
                            Button(pass.center == nil ? "Set scan box" : "Recenter") { pass.aim() }
                                .buttonStyle(.bordered)
                            if pass.center != nil {
                                Button("Finish") {
                                    work = Task {
                                        do {
                                            let result = try await pass.finish()
                                            if !Task.isCancelled { complete(result) }
                                        } catch {
                                            if !Task.isCancelled { problem = error.localizedDescription }
                                        }
                                    }
                                }.buttonStyle(.borderedProminent).disabled(pass.count == 0)
                            }
                        }.disabled(!pass.tracking).controlSize(.large)
                    }
                }.padding().background(.thickMaterial, in: RoundedRectangle(cornerRadius: 24))
                    .modifier(CameraTray())
            }.padding()
        }
        .task {
            pass.start()
            while !Task.isCancelled {
                await pass.update()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .onDisappear { work?.cancel(); pass.stop() }
        .alert("Check the scan box", isPresented: Binding(get: { problem != nil }, set: { _ in problem = nil })) {
            Button("Continue", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }
}
#endif
