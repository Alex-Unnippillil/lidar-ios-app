import SwiftUI
import StudioCore
import AVFoundation
import ARKit
import RoomPlan
import RealityKit

enum CaptureMode: String, Identifiable, CaseIterable {
    case lidar, photos, room, live
    var id: String { rawValue }

    var title: String {
        switch self {
        case .lidar: return "LiDAR object"
        case .photos: return "Photo object"
        case .room: return "Room & layout"
        case .live: return "Live placement"
        }
    }

    @MainActor var unavailable: String? {
        #if targetEnvironment(simulator)
        return "Use a supported iPhone or iPad for camera capture. You can edit examples and import STL here."
        #else
        switch self {
        case .lidar:
            guard ARWorldTrackingConfiguration.isSupported,
                  ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) else {
                return "Scene reconstruction requires a LiDAR-equipped iPhone or iPad."
            }
        case .photos:
            guard ObjectCaptureSession.isSupported else { return "This device can’t capture guided photo sets." }
            guard PhotogrammetrySession.isSupported else { return "This device can’t reconstruct a local photo model." }
        case .room:
            guard RoomCaptureSession.isSupported else { return "RoomPlan requires a supported LiDAR-equipped device." }
        case .live:
            guard ARWorldTrackingConfiguration.isSupported else { return "This device doesn’t support world tracking." }
        }
        return nil
        #endif
    }
}

struct CameraRequest: Identifiable {
    let id = UUID()
    let mode: CaptureMode
    var room: RoomDocument?
    var map: Data?
}

/// Only this controller may present a camera. Each request token expires on dismissal.
/// A late completion from an interrupted session cannot replace a newly opened project.
@MainActor
final class StudioController: ObservableObject {
    let store: ProjectStore
    @Published var listing: LibraryListing?
    @Published var project: OpenProject?
    @Published var camera: CameraRequest?
    @Published var message: String?
    @Published var permissionDenied = false
    @Published var job: String?
    @Published var progress: Double?
    private var work: Task<Void, Never>?
    private var foreground = true

    init() {
        let device = UIDevice.current
        store = ProjectStore(root: URL.applicationSupportDirectory.appendingPathComponent("Studio", isDirectory: true),
                             environment: "\(device.model) · \(device.systemName) \(device.systemVersion)")
    }

    func refresh() async {
        do { listing = try await store.list() }
        catch { message = error.localizedDescription }
    }

    func run(_ label: String, operation: @escaping @MainActor () async throws -> Void) {
        guard job == nil, camera == nil else { return }
        job = label
        work = Task {
            do { try await operation() }
            catch is CancellationError {}
            catch { message = error.localizedDescription }
            await refresh()
            progress = nil
            job = nil
            work = nil
        }
    }

    func cancelWork() { work?.cancel() }

    func open(_ id: UUID) async throws {
        let loaded = try await store.open(id)
        project = loaded
        if loaded.recovered {
            message = "The last edit was unreadable. An earlier version opened. Review it before saving."
        }
    }

    func request(_ mode: CaptureMode, room: RoomDocument? = nil) {
        if let reason = mode.unavailable { message = reason; return }
        run("Preparing camera") { [self] in
            var allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                allowed = await AVCaptureDevice.requestAccess(for: .video)
            }
            try Task.checkCancellation()
            guard allowed else { permissionDenied = true; return }
            guard foreground else { return }
            var request = CameraRequest(mode: mode, room: room)
            if mode == .photos { _ = try await store.beginPhotos() }
            if mode == .live, let id = project?.metadata.id {
                // Manual alignment is still available when no usable map was saved.
                request.map = try? await store.worldMap(id)
            }
            guard foreground, !Task.isCancelled else { return }
            camera = request
        }
    }

    func sceneChanged(_ phase: ScenePhase) {
        if phase == .active { foreground = true }
        guard phase == .background else { return }
        foreground = false
        if let active = camera {
            camera = nil
            message = active.mode == .photos
                ? "Photo capture stopped. Completed image sets can be rebuilt in Projects."
                : "Camera paused in the background. Start again when ready. Saved projects are unchanged."
            Task { await refresh() }
        }
        if progress != nil { work?.cancel() }
    }

    func close(_ request: CameraRequest, discard: Bool = false) -> Bool {
        guard camera?.id == request.id else { return false }
        camera = nil
        if discard && request.mode == .photos {
            run("Removing temporary images") { try await self.store.discardPending() }
        }
        return true
    }

    func example(room: Bool) {
        run("Creating example") { [self] in
            let saved: ScanProject
            if room {
                saved = try await store.createRoom(name: "Studio study", room: .example, kind: .exampleRoom)
            } else {
                saved = try await store.createObject(name: "100 mm cube", mesh: ObjectIO.calibrationCube, kind: .exampleCube)
            }
            try await open(saved.id)
        }
    }

    func importSTL(_ url: URL) {
        run("Reading binary STL") { [self] in
            let reader = Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try ObjectIO.readSTL(url)
            }
            let mesh = try await withTaskCancellationHandler(operation: { try await reader.value },
                                                             onCancel: { reader.cancel() })
            let name = String(url.deletingPathExtension().lastPathComponent.prefix(80))
            let saved = try await store.createObject(name: name, mesh: mesh, kind: .stl)
            try await open(saved.id)
        }
    }

    func finishObject(_ request: CameraRequest, mesh: TriangleMesh, retain: Bool) {
        guard close(request) else { return }
        run("Saving mesh") { [self] in
            let kind: SourceKind = request.mode == .photos ? .photos : .lidar
            let saved = try await store.createObject(name: dated(kind.title), mesh: mesh, kind: kind, retainPhotos: retain)
            try await open(saved.id)
        }
    }

    func finishRoom(_ request: CameraRequest, room: RoomDocument, raw: Data, map: Data?) {
        guard close(request) else { return }
        run("Saving room") { [self] in
            let saved = try await store.createRoom(name: dated("Room"), room: room.resolvingOpenings(),
                                                   kind: .roomPlan, raw: raw, map: map)
            try await open(saved.id)
        }
    }

    func finishLayout(_ request: CameraRequest, room: RoomDocument) {
        guard close(request), let id = project?.metadata.id else { return }
        run("Saving layout") { [self] in
            try await store.save(id, content: .room(room))
            try await open(id)
        }
    }

    private func dated(_ title: String) -> String {
        title + " · " + Date.now.formatted(date: .abbreviated, time: .shortened)
    }

    func rebuild(retain: Bool) {
        #if !targetEnvironment(simulator)
        guard PhotogrammetrySession.isSupported else { message = "Reconstruction is unavailable."; return }
        run("Rebuilding model") { [self] in
            progress = 0
            let mesh = try await PhotoScanView.rebuild(directory: store.pending) { [weak self] in self?.progress = $0 }
            try Task.checkCancellation()
            let saved = try await store.createObject(name: dated("Photo model"), mesh: mesh, kind: .photos,
                                                     retainPhotos: retain)
            try await open(saved.id)
        }
        #else
        message = "Resume reconstruction on a supported physical device."
        #endif
    }
}
