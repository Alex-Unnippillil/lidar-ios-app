#if !targetEnvironment(simulator)
import ARKit
import RealityKit
import StudioCore
import SwiftUI

@MainActor
private final class DesignSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Mode { case locating, manual, preview, editing, failed }
    @Published var mode = Mode.locating
    @Published var room: RoomDocument
    @Published var selection: UUID?
    @Published var wallIndex = 0
    @Published var first: SIMD3<Double>?
    @Published var tracked = false
    @Published var hint: String?
    @Published var mark: PlanPoint?
    @Published var undo: [RoomDocument] = []
    @Published var redo: [RoomDocument] = []
    @Published var ready = false
    @Published var loadError: String?

    let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    let project = Entity()
    let anchor = AnchorEntity(world: SIMD3<Float>.zero)
    private let traces = Entity()
    private var items: [UUID: Entity] = [:]
    private var originID: UUID?
    private var map: ARWorldMap?
    private var started = Date()
    private var clock = FrameClock()
    private var lost: Date?
    private var registration = "Unaligned"
    private var walls: [Wall] { room.walls.filter { $0.length >= 0.4 } }
    var wall: Wall? { walls.indices.contains(wallIndex) ? walls[wallIndex] : nil }
    var wallCount: Int { walls.count }
    var canRetryMap: Bool { map != nil }
    var selected: Placement? { room.placements.first { $0.id == selection } }
    var status: String { registration }

    init(room: RoomDocument) {
        self.room = room
        selection = room.placements.first?.id
        super.init()
        project.isEnabled = false
        project.addChild(traces)
        anchor.addChild(project)
        view.session.delegate = self
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(selectItem(_:))))
    }

    func start(worldMap: Data?, directory: URL) async {
        if let worldMap {
            map = await Task.detached {
                try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: worldMap)
            }.value
        }
        guard !Task.isCancelled else { return }
        originID = map?.anchors.first(where: { $0.name == "StudioProjectOrigin" })?.identifier
        if originID == nil { map = nil }
        restart(manual: map == nil)
        do {
            for wall in room.walls {
                let mesh = MeshResource.generateBox(size: [Float(wall.length), 0.025, 0.025])
                let bar = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: .systemTeal)])
                let mid = (wall.start + wall.end) / 2
                bar.position = [Float(mid.x), Float(room.elevation) + 0.02, Float(mid.y)]
                bar.orientation = simd_quatf(angle: -Float(atan2(wall.direction.y, wall.direction.x)), axis: [0, 1, 0])
                traces.addChild(bar)
            }
            for placement in room.placements {
                let model = try await FurnitureModels.entity(placement.asset, directory: directory)
                try Task.checkCancellation()
                let target = Entity()
                target.name = placement.id.uuidString
                target.addChild(model)
                let proxy = Entity()
                let size = SIMD3<Float>(placement.asset.dimensions)
                proxy.components.set(CollisionComponent(shapes: [.generateBox(size: size)]))
                proxy.position.y = size.y / 2
                target.addChild(proxy)
                project.addChild(target)
                items[placement.id] = target
            }
            sync()
            ready = true
        } catch {
            if !Task.isCancelled { loadError = "Couldn’t load a furniture asset. " + error.localizedDescription }
        }
    }

    func restart(manual: Bool) {
        tracked = false
        first = nil
        mark = nil
        hint = nil
        lost = nil
        registration = "Unaligned"
        clock = FrameClock()
        started = Date()
        traces.isEnabled = true
        project.isEnabled = false
        mode = manual ? .manual : .locating
        let config = ARWorldTrackingConfiguration()
        config.initialWorldMap = manual ? nil : map
        config.planeDetection = [.horizontal]
        config.isLightEstimationEnabled = true
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
            view.environment.sceneUnderstanding.options.insert(.occlusion)
            view.environment.sceneUnderstanding.options.insert(.receivesLighting)
        }
        anchor.removeFromParent()
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        view.scene.addAnchor(anchor)
    }

    nonisolated func sessionWasInterrupted(_ session: ARSession) {
        Task { @MainActor in self.fail("Session interrupted. Align again to continue.") }
    }

    nonisolated func session(_ session: ARSession, didFailWithError error: Error) {
        Task { @MainActor in self.fail(error.localizedDescription) }
    }

    private func fail(_ reason: String) {
        mode = .failed
        project.isEnabled = false
        tracked = false
        hint = reason
        mark = nil
        first = nil
        view.session.pause()
    }

    func tick() {
        guard mode != .failed else { return }
        if mode == .locating, Date().timeIntervalSince(started) > 25 {
            fail("Couldn’t match this view to the saved room. Retry near the original starting point.")
            return
        }
        guard let frame = view.session.currentFrame, case .normal = frame.camera.trackingState,
              clock.isCurrent(frame.timestamp) else {
            project.isEnabled = false
            if tracked { tracked = false; mark = nil; first = nil }
            if mode != .locating {
                if let lost {
                    if Date().timeIntervalSince(lost) > 15 { fail("Tracking lost. Align again in better light.") }
                } else { lost = Date() }
            }
            return
        }
        lost = nil
        if !tracked { tracked = true }
        if mode == .locating,
           let origin = frame.anchors.first(where: { $0.identifier == originID }) {
            project.setTransformMatrix(origin.transform, relativeTo: nil)
            registration = "Saved map"
            mode = .preview
        }
        project.isEnabled = ready && (mode == .preview || mode == .editing)
    }

    private func floorHit() -> SIMD3<Float>? {
        guard tracked else { return nil }
        let aim = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        guard let result = view.raycast(from: aim, allowing: .existingPlaneGeometry, alignment: .horizontal).first else {
            hint = "Sweep across the floor, then aim at a detected floor patch."
            return nil
        }
        hint = nil
        return result.worldTransform.columns.3.scanXYZ
    }

    func registerCorner() {
        guard let wall, let hit = floorHit() else { return }
        let point = SIMD3<Double>(hit)
        guard let first else { self.first = point; return }
        self.first = nil
        do {
            let alignment = try FloorRegistration(start: wall.start, end: wall.end, elevation: room.elevation,
                                                  observedStart: first, observedEnd: point)
            let rotation = simd_quatf(angle: Float(alignment.yaw), axis: [0, 1, 0])
            project.setTransformMatrix(Transform(scale: .one, rotation: rotation,
                                                 translation: SIMD3<Float>(alignment.offset)).matrix, relativeTo: nil)
            registration = "Manual alignment"
            mode = .preview
        } catch { hint = error.localizedDescription }
    }

    func acceptAlignment() {
        traces.isEnabled = false
        mode = .editing
    }

    private func projectHit() -> PlanPoint? {
        guard mode == .editing, let hit = floorHit() else { return nil }
        let local = project.convert(position: hit, from: nil)
        guard abs(Double(local.y) - room.elevation) < 0.12 else {
            hint = "Hit above or below the floor. Check alignment and aim at the floor."
            return nil
        }
        return [Double(local.x), Double(local.z)]
    }

    @objc private func selectItem(_ tap: UITapGestureRecognizer) {
        guard tracked, mode == .editing else { return }
        var entity = view.entity(at: tap.location(in: view))
        while let node = entity {
            if let id = UUID(uuidString: node.name), items[id] === node {
                selection = id
                return
            }
            entity = node.parent
        }
    }

    private func sync() {
        for placement in room.placements {
            let target = items[placement.id]
            target?.position = [Float(placement.center.x), Float(room.elevation), Float(placement.center.y)]
            target?.orientation = simd_quatf(angle: Float(placement.yaw), axis: [0, 1, 0])
            target?.scale = SIMD3(repeating: Float(placement.scale))
        }
    }

    private func commit(_ operation: String) {
        undo.append(room)
        if undo.count > 30 { undo.removeFirst() }
        redo.removeAll()
        room.revision += 1
        room.history.append("\(operation) • \(registration), unverified")
    }

    func move(turn: Double? = nil) {
        guard let index = room.placements.firstIndex(where: { $0.id == selection }) else { return }
        if let turn {
            commit("AR rotation")
            room.placements[index].yaw += turn
        } else if let point = projectHit() {
            commit("AR floor placement")
            room.placements[index].center = point
        }
        sync()
    }

    func measure(units: DisplayUnits) {
        guard let point = projectHit() else { return }
        guard let mark else { self.mark = point; return }
        commit("AR floor measurement")
        room.measurements.append(Measurement(start: mark, end: point, revision: room.revision))
        hint = "Plan distance • \(units.length((mark - point).metres)) • unverified"
        self.mark = nil
    }

    func history(back: Bool) {
        if back, let previous = undo.popLast() {
            redo.append(room)
            room = previous
        } else if !back, let next = redo.popLast() {
            undo.append(room)
            room = next
        }
        mark = nil
        hint = nil
        sync()
    }
}

@MainActor
struct LiveDesignView: View {
    let assetDirectory: URL
    let worldMap: Data?
    let units: DisplayUnits
    let complete: (RoomDocument) -> Void
    let cancel: () -> Void
    @StateObject private var live: DesignSession

    init(room: RoomDocument, assetDirectory: URL, worldMap: Data?, units: DisplayUnits,
         complete: @escaping (RoomDocument) -> Void, cancel: @escaping () -> Void) {
        self.assetDirectory = assetDirectory
        self.worldMap = worldMap
        self.units = units
        self.complete = complete
        self.cancel = cancel
        _live = StateObject(wrappedValue: DesignSession(room: room))
    }

    var body: some View {
        ZStack {
            CameraSurface(view: live.view).overlay { AimMark() }.ignoresSafeArea()
            VStack {
                HStack {
                    Button("Cancel", action: cancel)
                    Spacer()
                    Label("Live design", systemImage: "arkit")
                    Spacer()
                    Button("Save") { complete(live.room) }
                        .disabled(live.undo.isEmpty)
                }.padding().background(.thickMaterial, in: Capsule())
                Spacer()
                VStack(spacing: 10) {
                    if let error = live.loadError { Text(error) }
                    else if !live.ready { ProgressView("Loading layout…") }
                    else {
                        if let hint = live.hint { Text(hint).font(.callout) }
                        if !live.tracked, live.mode != .locating, live.mode != .failed {
                            Text("Tracking limited. Move slowly in good light.").font(.callout)
                        }
                        switch live.mode {
                        case .locating, .failed:
                            if live.mode == .locating {
                                ProgressView("Revisit the starting view to align the saved room.")
                            }
                            HStack {
                                if live.canRetryMap && live.mode == .failed {
                                    Button("Retry") { live.restart(manual: false) }
                                }
                                Button("Align manually") { live.restart(manual: true) }
                            }
                        case .manual: manual
                        case .preview:
                            Text("Check the teal lines against the wall bases. Alignment is an estimate.")
                            HStack {
                                Button("Adjust") { live.restart(manual: true) }
                                Button("Use alignment") { live.acceptAlignment() }
                                    .buttonStyle(.borderedProminent).disabled(!live.tracked)
                            }
                        case .editing:
                            if live.tracked { editor }
                            else { Button("Realign") { live.restart(manual: true) } }
                        }
                    }
                }.buttonStyle(.bordered).padding().background(.thickMaterial, in: RoundedRectangle(cornerRadius: 24))
                    .modifier(CameraTray())
            }.padding()
        }
        .task {
            await live.start(worldMap: worldMap, directory: assetDirectory)
            while !Task.isCancelled {
                live.tick()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        .onDisappear { live.view.session.pause() }
    }

    @ViewBuilder private var manual: some View {
        if let wall = live.wall {
            HStack {
                alignmentMap(wall)
                VStack(alignment: .leading) {
                    Text("Mark the floor corners in order.").font(.callout)
                    Text("Wall \(live.wallIndex + 1) • \(units.length(wall.length))").font(.caption)
                    if live.wallCount > 1 {
                        Button("Next wall") {
                            live.wallIndex = (live.wallIndex + 1) % live.wallCount
                            live.first = nil
                        }
                    }
                }
            }
            HStack {
                if live.first != nil { Button("Reset") { live.first = nil } }
                Button(live.first == nil ? "Mark A" : "Mark B") { live.registerCorner() }
                    .buttonStyle(.borderedProminent).disabled(!live.tracked)
            }
        } else { Text("No wall long enough to align. Scan the room again.") }
    }

    private func alignmentMap(_ wall: Wall) -> some View {
        let room = live.room
        let center = room.planCenter
        return Canvas { context, size in
            let bounds = room.planBounds, span = bounds.max - bounds.min
            let scale = min((Double(size.width) - 36) / max(span.x, 0.1),
                            (Double(size.height) - 36) / max(span.y, 0.1))
            func point(_ p: PlanPoint) -> CGPoint {
                let d = (p - center) * scale
                return CGPoint(x: CGFloat(d.x) + size.width / 2, y: CGFloat(d.y) + size.height / 2)
            }
            for segment in room.walls {
                var path = Path()
                path.move(to: point(segment.start))
                path.addLine(to: point(segment.end))
                context.stroke(path, with: .color(segment.id == wall.id ? .teal : .secondary), lineWidth: 3)
            }
            for (label, p) in [("A", wall.start), ("B", wall.end)] {
                let c = point(p)
                context.fill(Path(ellipseIn: CGRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)),
                             with: .color(.black))
                context.draw(Text(label).font(.caption.bold()).foregroundColor(.white), at: c)
            }
        }.frame(width: 125, height: 115).accessibilityLabel("Selected wall, from A to B")
    }

    @ViewBuilder private var editor: some View {
        HStack {
            Text("\(live.status) • unverified").font(.caption)
            Spacer()
            Menu {
                Button("Undo") { live.history(back: true) }.disabled(live.undo.isEmpty)
                Button("Redo") { live.history(back: false) }.disabled(live.redo.isEmpty)
                Button("Realign") { live.restart(manual: true) }
            } label: { Label("Options", systemImage: "ellipsis.circle") }
        }
        if let item = live.selected {
            let clearance = live.room.clearance(for: item)
            Menu {
                ForEach(live.room.placements) { placement in
                    Button(placement.asset.name) { live.selection = placement.id }
                }
            } label: { Label(item.asset.name, systemImage: "cursorarrow.click") }
            Text([item.size.x, item.size.y, item.size.z].map(units.length).joined(separator: " × "))
                .font(.caption.monospacedDigit())
            Text("Plan gaps  •  Wall \(clearance.nearestWall.map(units.length) ?? "—")  •  Item \(clearance.nearestItem.map(units.length) ?? "—")")
                .font(.caption.monospacedDigit())
            if clearance.overlaps || clearance.outside == true {
                Label("Overlap or outside room", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if clearance.outside == nil { Text("Room boundary unknown").font(.caption) }
            HStack {
                Button { live.move(turn: .pi / 12) } label: { Image(systemName: "rotate.left") }
                    .accessibilityLabel("Rotate left 15 degrees")
                Button("Move here") { live.move() }.buttonStyle(.borderedProminent)
                Button { live.move(turn: -.pi / 12) } label: { Image(systemName: "rotate.right") }
                    .accessibilityLabel("Rotate right 15 degrees")
            }
        }
        HStack {
            Button(live.mark == nil ? "Measure from here" : "Measure to here") { live.measure(units: units) }
            if live.mark != nil { Button("Reset") { live.mark = nil } }
        }
    }
}
#endif
