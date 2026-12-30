#if !targetEnvironment(simulator)
import Combine
import RealityKit
import SwiftUI
import StudioCore

private enum PhotoProblem: LocalizedError {
    case camera, reconstruction, space, incomplete, stitching
    var errorDescription: String? {
        switch self {
        case .camera: return "Guided photo capture is unavailable on this device."
        case .reconstruction: return "On-device reconstruction is unavailable on this device."
        case .space: return "Free at least 2 GB for photos and reconstruction, then try again."
        case .incomplete: return "No complete model was produced. Scan again in even light with more overlap."
        case .stitching: return "The passes could not be joined. Rescan without turning the object over."
        }
    }
}

@MainActor
struct PhotoScanView: View {
    let directory: URL
    let complete: (TriangleMesh) -> Void
    let cancel: () -> Void
    var pause: (() -> Void)? = nil
    @State private var session: ObjectCaptureSession?
    @State private var progress: Double?
    @State private var failure: String?
    @State private var guidance: String?
    @State private var work: Task<Void, Never>?
    @State private var retryable = false
    @State private var flipping = false
    @State private var discarding = false
    @State private var leaving = false

    var body: some View {
        ZStack {
            if let session, progress == nil, failure == nil {
                ObjectCaptureView(session: session).ignoresSafeArea()
                    .onChange(of: session.state, initial: true) { _, state in
                        guard !leaving else { return }
                        switch state {
                        case .failed(let error): failure = error.localizedDescription
                        case .completed:
                            self.session = nil
                            reconstruct()
                        default: break
                        }
                    }
            }
            VStack {
                HStack {
                    Button("Cancel") {
                        if retryable || (session?.numberOfShotsTaken ?? 0) > 0 { discarding = true }
                        else { leave(keepingPhotos: false) }
                    }
                    Spacer()
                    Label("Photo scan", systemImage: "camera.aperture")
                }.padding().background(.thickMaterial, in: Capsule())
                Spacer()
                VStack(spacing: 14) {
                    if leaving {
                        ProgressView("Stopping…")
                    } else if let failure {
                        Text(failure)
                        if retryable { Button("Retry reconstruction") { reconstruct() } }
                    } else if let progress {
                        Text("Building the model").font(.headline)
                        ProgressView(value: progress)
                        Text("Keep the app open. Photos and checkpoints stay on this device.")
                            .font(.callout)
                    } else if let session {
                        controls(session)
                    } else {
                        ProgressView("Starting camera…")
                    }
                    if retryable && !leaving && pause != nil {
                        Button("Rebuild later") { leave(keepingPhotos: true) }.buttonStyle(.bordered)
                    }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .padding().background(.thickMaterial, in: RoundedRectangle(cornerRadius: 24))
                .modifier(CameraTray())
            }.padding()
        }
        .task { start() }
        .onDisappear { stop() }
        .confirmationDialog("Discard this photo set?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard photos", role: .destructive) { leave(keepingPhotos: false) }
            Button("Continue", role: .cancel) {}
        }
    }

    private func instructions(_ scan: ObjectCaptureSession) -> String {
        let feedback = scan.feedback
        if feedback.contains(.environmentTooDark) || feedback.contains(.environmentLowLight) {
            return "Increase the light. Avoid glare and moving shadows."
        }
        if feedback.contains(.movingTooFast) { return "Move more slowly for sharper photos." }
        if feedback.contains(.objectTooClose) { return "Step back a little." }
        if feedback.contains(.objectTooFar) { return "Move closer." }
        if feedback.contains(.outOfFieldOfView) { return "Bring the object back into view." }
        if scan.userCompletedScanPass { return "Pass complete. Try a different height for more coverage." }
        return "Circle slowly. Keep the object still and the box in view."
    }

    @ViewBuilder private func controls(_ scan: ObjectCaptureSession) -> some View {
        switch scan.state {
        case .initializing:
            ProgressView("Move slowly to find a surface…")
        case .ready:
            Text(guidance ?? "Centre a textured object on a well-lit surface.")
            Button("Detect object") {
                guidance = scan.startDetecting() ? nil : "Unable to detect. Change your angle and try again."
            }
        case .detecting:
            Text("Adjust the box to fit snugly around the object.")
            HStack {
                Button("Reset") { _ = scan.resetDetection() }.buttonStyle(.bordered)
                Button("Start pass") { scan.startCapturing() }
            }
        case .capturing:
            if flipping {
                Text("Turn the object onto a different side, then centre it again.")
                Button("Start after flip") {
                    scan.beginNewScanPassAfterFlip()
                    scan.resume()
                    flipping = false
                }
            } else {
                Text(instructions(scan))
                Text("\(scan.numberOfShotsTaken) / \(scan.maximumNumberOfInputImages) photos")
                    .font(.caption.monospacedDigit())
                HStack {
                    if scan.userCompletedScanPass, scan.numberOfShotsTaken < scan.maximumNumberOfInputImages {
                        Menu("Next pass") {
                            Button("Keep orientation") { scan.beginNewScanPass() }
                            if !scan.feedback.contains(.objectNotFlippable) {
                                Button("Flip to another side") { scan.pause(); flipping = true }
                            }
                        }
                    }
                    Button("Reconstruct") { scan.finish() }.disabled(scan.numberOfShotsTaken == 0)
                }
            }
        case .finishing, .completed:
            ProgressView("Saving photos…")
        case .failed(let error):
            Text(error.localizedDescription)
        @unknown default:
            Text("Unknown capture state. Cancel and try again.")
        }
    }

    private func start() {
        guard session == nil, progress == nil else { return }
        do {
            guard ObjectCaptureSession.isSupported else { throw PhotoProblem.camera }
            guard PhotogrammetrySession.isSupported else { throw PhotoProblem.reconstruction }
            try Self.checkSpace(directory)
            let images = directory.appendingPathComponent("Images", isDirectory: true)
            let checkpoints = directory.appendingPathComponent("Checkpoints", isDirectory: true)
            for folder in [images, checkpoints] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let capture = ObjectCaptureSession()
            var configuration = ObjectCaptureSession.Configuration()
            configuration.checkpointDirectory = checkpoints
            capture.start(imagesDirectory: images, configuration: configuration)
            session = capture
        } catch {
            failure = error.localizedDescription
        }
    }

    private func stop() {
        work?.cancel()
        if let session {
            switch session.state {
            case .completed, .failed: break
            default: session.cancel()
            }
        }
    }

    private func leave(keepingPhotos: Bool) {
        guard !leaving else { return }
        leaving = true
        stop()
        Task {
            await work?.value
            if keepingPhotos { pause?() }
            else { cancel() }
        }
    }

    private func reconstruct() {
        failure = nil
        progress = 0
        work = Task {
            do {
                try Data().write(to: directory.appendingPathComponent("ReadyForRebuild"), options: .atomic)
                retryable = true
                let mesh = try await Self.rebuild(directory: directory) { progress = $0 }
                try Task.checkCancellation()
                complete(mesh)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    nonisolated private static func checkSpace(_ directory: URL) throws {
        let info = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = info.volumeAvailableCapacityForImportantUsage, available < 2_000_000_000 {
            throw PhotoProblem.space
        }
    }

    /// Only the .completed state commits the ReadyForRebuild marker. On recovery, reuse the
    /// checkpoint directory and never expose an interrupted USDZ as a completed model.
    nonisolated static func rebuild(directory: URL,
                                    progress: @escaping @MainActor (Double) -> Void) async throws -> TriangleMesh {
        guard PhotogrammetrySession.isSupported else { throw PhotoProblem.reconstruction }
        let fm = FileManager.default
        let model = directory.appendingPathComponent("Model.usdz")
        let output = directory.appendingPathComponent("Reconstructing.usdz")
        if !fm.fileExists(atPath: model.path) {
            try checkSpace(directory)
            if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
            let config = PhotogrammetrySession.Configuration(
                checkpointDirectory: directory.appendingPathComponent("Checkpoints", isDirectory: true))
            let job = try PhotogrammetrySession(input: directory.appendingPathComponent("Images", isDirectory: true),
                                                configuration: config)
            defer { try? fm.removeItem(at: output) }
            try await withTaskCancellationHandler(operation: {
                try Task.checkCancellation()
                try job.process(requests: [.modelFile(url: output, detail: .reduced)])
                var produced = false
                for try await update in job.outputs {
                    try Task.checkCancellation()
                    switch update {
                    case .requestProgress(_, let fraction): await progress(fraction * 0.96)
                    case .requestError(_, let error): throw error
                    case .requestComplete: produced = true
                    case .processingCancelled: throw CancellationError()
                    case .stitchingIncomplete: job.cancel(); throw PhotoProblem.stitching
                    case .processingComplete:
                        guard produced else { throw PhotoProblem.incomplete }
                        try fm.moveItem(at: output, to: model)
                        return
                    default: break
                    }
                }
                throw PhotoProblem.incomplete
            }, onCancel: { job.cancel() })
        }
        try Task.checkCancellation()
        do {
            let parts = try await readParts(from: model)
            let mesh = try parts.merged()
            await progress(1)
            return mesh
        } catch {
            // A damaged output must not force each retry to reopen the same unreadable file.
            // Retain the original images and the framework's resumable checkpoints.
            if !Task.isCancelled { try? fm.removeItem(at: model) }
            throw error
        }
    }

    /// Capture the full hierarchy and each instance transform. The bounded, owned arrays
    /// leave the main actor before transforming vertices or inspecting individual faces.
    private static func readParts(from url: URL) async throws -> LatestMesh {
        let root: Entity
        if #available(iOS 18.0, *) {
            root = try await Entity(contentsOf: url)
        } else {
            let request = Entity.loadAsync(contentsOf: url)
            guard let first = try await request.values.first(where: { _ in true }) else {
                throw PhotoProblem.incomplete
            }
            root = first
        }
        var parts = LatestMesh()
        var stack = [root]
        while let entity = stack.popLast() {
            try Task.checkCancellation()
            stack.append(contentsOf: entity.children)
            guard let mesh = entity.components[ModelComponent.self]?.mesh else { continue }
            let contents = mesh.contents
            let world = entity.transformMatrix(relativeTo: nil)
            func append(_ model: MeshResource.Model, transform: CaptureTransform) throws {
                for part in model.parts {
                    guard let indices = part.triangleIndices?.elements else { throw CaptureIssue.buffers }
                    let data = TriangleMesh(positions: part.positions.elements, indices: indices)
                    try parts.update(MeshSnapshot(id: UUID(), revision: 1, timestamp: 0,
                                                  localToProject: transform, mesh: data))
                }
            }
            if contents.instances.isEmpty {
                guard contents.models.count == 1 else { throw CaptureIssue.buffers }
                for model in contents.models {
                    try append(model, transform: CaptureTransform(world))
                }
            } else {
                for instance in contents.instances {
                    guard let model = contents.models[instance.model] else { throw CaptureIssue.buffers }
                    try append(model, transform: CaptureTransform(world * instance.transform))
                }
            }
        }
        guard parts.triangleCount > 0 else { throw PhotoProblem.incomplete }
        return parts
    }
}
#endif
