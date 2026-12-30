#if !targetEnvironment(simulator)
import ARKit
import RoomPlan
import SwiftUI
import StudioCore

private enum RoomConversion {
    static func plan(_ p: SIMD4<Float>) -> PlanPoint { [Double(p.x), Double(p.z)] }

    static func decode(_ source: CapturedRoom) async throws -> (RoomDocument, Data) {
        let raw = try JSONEncoder().encode(source)
        let walls = source.walls.filter { $0.story == source.story }
        let floors = source.floors.filter { $0.story == source.story }
        guard !walls.isEmpty else { throw RoomProblem.missingWalls }
        let floor = floors.count == 1 ? floors.first : nil
        let bottom = walls.map { $0.transform.columns.3.y - $0.dimensions.y / 2 }.sorted()
        let elevation = Double(floor?.transform.columns.3.y ?? bottom[bottom.count / 2])
        let outline = floor.map { surface in
            surface.polygonCorners.map { plan(surface.transform * SIMD4<Float>($0, 1)) }
        } ?? []
        let segments = walls.map { s in
            let half = s.dimensions.x / 2
            let start = s.transform * SIMD4<Float>(-half, 0, 0, 1)
            let end = s.transform * SIMD4<Float>(half, 0, 0, 1)
            return Wall(id: s.identifier, start: plan(start), end: plan(end),
                        height: Double(s.dimensions.y), confidence: String(describing: s.confidence))
        }
        func apertures(_ surfaces: [CapturedRoom.Surface], kind: OpeningKind) -> [Opening] {
            surfaces.filter { $0.story == source.story }.map { surface in
                let p = surface.transform.columns.3
                let base = Double(p.y - surface.dimensions.y / 2) - elevation
                let parent = segments.first { $0.id == surface.parentIdentifier }
                return Opening(id: surface.identifier, kind: kind, wallID: parent?.id, center: plan(p),
                               width: Double(surface.dimensions.x), height: Double(surface.dimensions.y),
                               sill: max(0, base), confidence: String(describing: surface.confidence))
            }
        }
        let openings = apertures(source.doors, kind: .door) + apertures(source.windows, kind: .window)
            + apertures(source.openings, kind: .passage)
        var notes = ["RoomPlan capture. Wall dimensions use straight, rectangular envelopes."]
        if walls.contains(where: { $0.curve != nil }) { notes.append("Curved walls use straight approximations.") }
        if !Footprint.isSimple(outline) {
            notes.append("No single usable floor polygon. Check any outline inferred from the wall chain.")
        }
        return (RoomDocument(id: source.identifier, story: source.story, elevation: elevation,
            walls: segments, openings: openings, floor: Footprint.isSimple(outline) ? outline : [],
            history: notes), raw)
    }

    enum RoomProblem: LocalizedError {
        case missingWalls
        var errorDescription: String? { "No walls detected. Start over and include the floor and each corner." }
    }
}

@MainActor
private final class RoomController: UIViewController, RoomCaptureViewDelegate, ObservableObject {
    @Published var processing = false
    @Published var errorMessage: String?
    var deliver: ((RoomDocument, Data, Data?) -> Void)?
    private var capture: RoomCaptureView?
    private var map: Data?
    private var timeout: Task<Void, Never>?
    private var stopped = false

    override func viewDidLoad() {
        super.viewDidLoad()
        guard RoomCaptureSession.isSupported else {
            errorMessage = "RoomPlan requires a supported LiDAR device."
            return
        }
        let scanner = RoomCaptureView(frame: view.bounds)
        scanner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scanner.delegate = self
        view.addSubview(scanner)
        capture = scanner
        scanner.captureSession.run(configuration: .init())
    }

    func finish() {
        guard let session = capture?.captureSession, !processing else { return }
        processing = true
        // A world map helps on reopening but must never block saving the room.
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.stopAndProcess(nil) }
        }
        session.arSession.getCurrentWorldMap { [weak self] map, _ in
            let data = map.flatMap { map -> Data? in
                map.anchors.append(ARAnchor(name: "StudioProjectOrigin", transform: matrix_identity_float4x4))
                guard let bytes = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true),
                      bytes.count <= 128_000_000 else { return nil }
                return bytes
            }
            Task { @MainActor in self?.stopAndProcess(data) }
        }
    }

    private func stopAndProcess(_ data: Data?) {
        guard !stopped, let capture else { return }
        stopped = true
        timeout?.cancel()
        map = data
        capture.captureSession.stop(pauseARSession: true)
    }

    func close() {
        deliver = nil
        timeout?.cancel()
        capture?.delegate = nil
        if !stopped { capture?.captureSession.stop(pauseARSession: true) }
        stopped = true
        capture = nil
    }

    nonisolated func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        if let error {
            Task { @MainActor in self.errorMessage = error.localizedDescription }
            return false
        }
        return true
    }

    nonisolated func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        Task { @MainActor in
            guard self.deliver != nil else { return }
            do {
                if let error { throw error }
                let (room, raw) = try await RoomConversion.decode(processedResult)
                self.deliver?(room, raw, self.map)
                self.deliver = nil
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }
}

private struct RoomCamera: UIViewControllerRepresentable {
    let scanner: RoomController
    func makeUIViewController(context: Context) -> RoomController { scanner }
    func updateUIViewController(_ uiViewController: RoomController, context: Context) {}
    static func dismantleUIViewController(_ uiViewController: RoomController, coordinator: ()) {
        uiViewController.close()
    }
}

@MainActor
struct RoomScanView: View {
    let complete: (RoomDocument, Data, Data?) -> Void
    let cancel: () -> Void
    @StateObject private var scanner = RoomController()

    var body: some View {
        ZStack(alignment: .top) {
            RoomCamera(scanner: scanner).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Button("Cancel") { scanner.close(); cancel() }
                    Spacer()
                    Label("Room", systemImage: "square.dashed")
                    Spacer()
                    Button("Finish") { scanner.finish() }
                        .buttonStyle(.borderedProminent)
                        .disabled(scanner.processing || scanner.errorMessage != nil)
                }
                if let error = scanner.errorMessage {
                    Text(error).font(.callout)
                } else if scanner.processing {
                    ProgressView("Processing surfaces…")
                } else {
                    Text("Walk slowly around one level. Include floor edges, doors and windows.")
                        .font(.callout)
                }
            }.padding().background(.thickMaterial, in: RoundedRectangle(cornerRadius: 24)).padding()
        }.onAppear { scanner.deliver = complete }
    }
}
#endif
