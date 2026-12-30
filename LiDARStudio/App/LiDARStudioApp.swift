import SwiftUI
import StudioCore

@main
struct LiDARStudioApp: App {
    var body: some Scene {
        WindowGroup { StudioRoot() }
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct StudioRoot: View {
    @StateObject private var studio = StudioController()
    @AppStorage("units") private var units = DisplayUnits.metric
    @AppStorage("keepPhotos") private var keepPhotos = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Gallery(studio: studio)
                .navigationDestination(isPresented: Binding(get: { studio.project != nil }, set: { visible in
                    if !visible {
                        studio.project = nil
                        Task { await studio.refresh() }
                    }
                })) {
                    if let opened = studio.project {
                        editor(opened)
                            .id(opened.metadata.revision)
                            .navigationTitle(opened.metadata.name)
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
        }
        .tint(Color.accentColor)
        .task { await studio.refresh() }
        .onChange(of: phase) { _, next in studio.sceneChanged(next) }
        .overlay {
            if let job = studio.job {
                ZStack {
                    Color.black.opacity(0.24).ignoresSafeArea()
                    VStack(spacing: 16) {
                        if let value = studio.progress { ProgressView(value: value) }
                        else { ProgressView() }
                        Text(job).font(.headline)
                        Button("Cancel") { studio.cancelWork() }
                    }
                    .padding(28).frame(maxWidth: 300)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                }
                .accessibilityAddTraits(.isModal)
            }
        }
        .fullScreenCover(item: $studio.camera) { request in
            capture(request).interactiveDismissDisabled()
        }
        .alert("Camera access is off", isPresented: $studio.permissionDenied) {
            Button("Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow camera access in Settings to scan. You can still edit projects and import STL files.")
        }
        .alert("LiDAR Studio", isPresented: Binding(get: { studio.message != nil }, set: { if !$0 { studio.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(studio.message ?? "") }
    }

    @ViewBuilder private func editor(_ opened: OpenProject) -> some View {
        switch opened.content {
        case let .object(mesh, source):
            ObjectEditor(mesh: mesh, source: source, units: units) { edited in
                try await studio.store.save(opened.metadata.id, content: .object(current: edited, original: source))
            }
        case .room(let room):
            RoomEditor(room: room, units: units, assetDirectory: opened.assets, save: { edited in
                try await studio.store.save(opened.metadata.id, content: .room(edited))
            }, live: { edited in studio.request(.live, room: edited) })
        }
    }

    @ViewBuilder private func capture(_ request: CameraRequest) -> some View {
        #if targetEnvironment(simulator)
        Button("Return to projects") { _ = studio.close(request) }
        #else
        let cancel: () -> Void = { _ = studio.close(request, discard: true) }
        switch request.mode {
        case .lidar:
            LidarCaptureView(complete: { studio.finishObject(request, mesh: $0, retain: false) }, cancel: cancel)
        case .photos:
            PhotoScanView(directory: studio.store.pending, complete: {
                studio.finishObject(request, mesh: $0, retain: keepPhotos)
            }, cancel: cancel, pause: {
                _ = studio.close(request)
                Task { await studio.refresh() }
            })
        case .room:
            RoomScanView(complete: { studio.finishRoom(request, room: $0, raw: $1, map: $2) }, cancel: cancel)
        case .live:
            if let room = request.room, let assets = studio.project?.assets {
                LiveDesignView(room: room, assetDirectory: assets, worldMap: request.map, units: units,
                               complete: { studio.finishLayout(request, room: $0) }, cancel: cancel)
            } else { Button("Return to projects", action: cancel) }
        }
        #endif
    }
}
