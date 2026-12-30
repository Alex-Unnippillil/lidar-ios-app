import Foundation
import SwiftUI
import StudioCore

enum ObjectEdit: Sendable {
    case clean, weld(Double), smooth(Double), crop(ObjectBounds)
    case largest, align, flip, scale(Float), restore, undo, redo

    func apply(_ current: TriangleMesh, target: TriangleMesh?) throws -> (TriangleMesh, String) {
        let change: MeshChange
        switch self {
        case .clean: change = try MeshPreparation.clean(current)
        case .weld(let radius): change = try MeshPreparation.clean(current, weldMetres: radius)
        case .smooth(let limit): change = try MeshPreparation.smooth(current, limitMetres: limit)
        case .crop(let box): return (try MeshPreparation.crop(current, to: box), "Cropped to whole triangles")
        case .largest: return (try MeshPreparation.largestPiece(current), "Kept the largest surface by area")
        case .align: return (try MeshPreparation.alignWinding(current), "Matched adjacent faces")
        case .flip: return (try MeshPreparation.flipWinding(current), "Reversed every face")
        case .scale(let factor):
            return (try MeshPreparation.scale(current, by: factor), String(format: "Scaled by %.3f×", factor))
        case .restore, .undo, .redo:
            guard let target else { throw ObjectError.noFaces }
            return (target, "Restored a previous version")
        }
        let removed = (current.indices.count - change.mesh.indices.count) / 3
        let shift = String(format: "%.3f mm", change.maxDisplacement * 1000)
        return (change.mesh, "\(removed) faces removed · max vertex shift \(shift)")
    }
}

struct ObjectShare: Identifiable {
    let url: URL
    var id: URL { url }
}

@MainActor
final class ObjectWorkbench: ObservableObject {
    @Published private(set) var preview: ObjectPreviewData?
    @Published private(set) var comparing = false
    @Published private(set) var progress: String?
    @Published private(set) var saving = false
    @Published private(set) var changeNote = ""
    @Published var error: String?
    @Published var share: ObjectShare?
    private let source: TriangleMesh
    private let save: (TriangleMesh) async throws -> Void
    private var current: TriangleMesh
    private var currentData: ObjectPreviewData?
    private var history: [TriangleMesh] = []
    private var future: [TriangleMesh] = []
    private var work: Task<Void, Never>?
    private var outputURL: URL?
    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    init(mesh: TriangleMesh, source: TriangleMesh, save: @escaping (TriangleMesh) async throws -> Void) {
        current = mesh
        self.source = source
        self.save = save
    }

    func load() {
        guard preview == nil else { return }
        let input = current
        start("Inspecting geometry", operation: { try ObjectPreviewData(input) }) { data in
            self.currentData = data
            self.preview = data
        }
    }

    func toggleComparison() {
        if comparing {
            preview = currentData
            comparing = false
        } else {
            let input = source
            start("Loading original", operation: { try ObjectPreviewData(input) }) { data in
                self.preview = data
                self.comparing = true
            }
        }
    }

    func apply(_ edit: ObjectEdit) {
        guard !comparing else { return }
        let before = current
        let target: TriangleMesh?
        switch edit {
        case .undo: target = history.last
        case .redo: target = future.last
        case .restore: target = source
        default: target = nil
        }

        start("Preparing and checking mesh", operation: {
            let (after, note) = try edit.apply(before, target: target)
            return (after, note, try ObjectPreviewData(after), before != after)
        }) { result in
            let (after, note, data, changed) = result
            guard changed else { self.changeNote = "No change to the mesh"; return }
            self.progress = "Saving changes"
            self.saving = true
            defer { self.saving = false }
            try await self.save(after)
            switch edit {
            case .undo:
                _ = self.history.popLast()
                self.future.append(before)
            case .redo:
                _ = self.future.popLast()
                self.history.append(before)
            default:
                self.future.removeAll()
                self.history.append(before)
            }
            self.trimHistory()
            self.changeNote = note
            self.current = after
            self.currentData = data
            self.preview = data
        }
    }

    private func trimHistory() {
        func bytes(_ mesh: TriangleMesh) -> Int {
            mesh.positions.count * MemoryLayout<SIMD3<Float>>.stride + mesh.indices.count * 4
        }
        var size = history.reduce(0) { $0 + bytes($1) } + future.reduce(0) { $0 + bytes($1) }
        while size > 48 * 1024 * 1024 || history.count + future.count > 12 {
            if history.count >= future.count { size -= bytes(history.removeFirst()) }
            else { size -= bytes(future.removeFirst()) }
        }
    }

    func export(axis: STLAxis, origin: STLOrigin) {
        guard !comparing, progress == nil else { return }
        let mesh = current
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Model-mm-\(UUID().uuidString.prefix(8)).stl")
        outputURL = url
        start("Writing binary STL", operation: {
            try ObjectIO.writeSTL(mesh, to: url, axis: axis, origin: origin)
            return url
        }) { result in
            self.share = ObjectShare(url: result)
        }
    }

    func removeExport() {
        if let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        outputURL = nil
    }

    private func start<T: Sendable>(_ message: String, operation: @escaping @Sendable () throws -> T,
                                    finish: @escaping @MainActor (T) async throws -> Void) {
        guard progress == nil else { return }
        progress = message
        work = Task {
            defer { self.progress = nil; self.work = nil }
            do {
                let job = Task.detached(priority: .userInitiated, operation: operation)
                let value = try await withTaskCancellationHandler(operation: { try await job.value },
                                                                  onCancel: { job.cancel() })
                try Task.checkCancellation()
                try await finish(value)
            } catch {
                if self.share == nil { self.removeExport() }
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    func cancel() {
        if !saving { work?.cancel() }
    }
}
