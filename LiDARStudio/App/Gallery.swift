import SwiftUI
import StudioCore
import UniformTypeIdentifiers

private enum GalleryAction: Identifiable {
    case delete(ScanProject), rename(ScanProject), removePhotos(ScanProject), discard
    var id: String { title }
    var title: String {
        switch self {
        case .delete: return "Delete project?"
        case .rename: return "Rename project"
        case .removePhotos: return "Remove source photos?"
        case .discard: return "Discard interrupted scan?"
        }
    }
}

struct Gallery: View {
    @ObservedObject var studio: StudioController
    @AppStorage("keepPhotos") private var keepPhotos = false
    @State private var settings = false
    @State private var importing = false
    @State private var name = ""
    @State private var action: GalleryAction?
    @State private var filter = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var projects: [ScanProject] {
        (studio.listing?.projects ?? []).filter { filter == 0 || $0.kind.isRoom == (filter == 1) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                captureOptions
                if let listing = studio.listing {
                    if listing.pending { interrupted(listing) }
                    if !listing.unreadable.isEmpty {
                        Label("\(listing.unreadable.count) project(s) couldn’t be read. Original files retained.",
                              systemImage: "exclamationmark.triangle").font(.callout)
                    }
                    if listing.projects.isEmpty { examples }
                    else {
                        recent
                        if projects.isEmpty {
                            ContentUnavailableView("No matching projects", systemImage: "square.stack.3d.up")
                        }
                        examples
                    }
                } else { ProgressView("Opening projects") }
            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(.horizontal, 20).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await studio.refresh() }
        .sheet(isPresented: $settings) { StudioSettings() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "stl") ?? .data]) {
            switch $0 {
            case .success(let url): studio.importSTL(url)
            case .failure(let error): studio.message = error.localizedDescription
            }
        }
        .alert(action?.title ?? "", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
               presenting: action) { action in
            switch action {
            case .rename(let p):
                TextField("Name", text: $name)
                Button("Save") { studio.run("Renaming") { try await studio.store.rename(p.id, to: name) } }
            case .delete(let p):
                Button("Delete", role: .destructive) { studio.run("Deleting") { try await studio.store.delete(p.id) } }
            case .removePhotos(let p):
                Button("Remove", role: .destructive) {
                    studio.run("Removing photos") { try await studio.store.removePhotos(p.id) }
                }
            case .discard:
                Button("Discard", role: .destructive) { studio.run("Discarding") { try await studio.store.discardPending() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            switch action {
            case .rename: Text("Choose a name for this project.")
            case .delete(let p): Text("“\(p.name)” and its local source files will be permanently removed.")
            case .removePhotos: Text("Deletes the photos, reconstruction checkpoints and textured USDZ. The mesh stays editable.")
            case .discard: Text("Deletes the unfinished scan and its temporary photos.")
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Label("LiDAR Studio", systemImage: "viewfinder")
                    .foregroundStyle(Color.accentColor).font(.subheadline.weight(.semibold))
                Text("Projects").font(.largeTitle.bold())
            }
            Spacer()
            Button { settings = true } label: {
                Image(systemName: "slider.horizontal.3").frame(width: 46, height: 46)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
            }.accessibilityLabel("Studio settings")
        }.padding(.top, 12)
    }

    private var captureOptions: some View {
        VStack(spacing: 12) {
            Button { studio.request(.room) } label: {
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "viewfinder").font(.title2).foregroundStyle(.mint)
                        Spacer(minLength: 18)
                        Text("Scan a room").font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                        Text("Floor plans & furniture").font(.subheadline)
                            .foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                    }.layoutPriority(1)
                    Spacer(minLength: 8)
                    if !typeSize.isAccessibilitySize {
                        Blueprint().frame(minWidth: 110, maxWidth: 340, minHeight: 126)
                    }
                }
                .multilineTextAlignment(.leading).padding(20)
                .foregroundStyle(.white)
                .background(LinearGradient(colors: [Color(red: 0.035, green: 0.105, blue: 0.16),
                                                    Color(red: 0.045, green: 0.235, blue: 0.265)],
                                           startPoint: .bottomLeading, endPoint: .topTrailing),
                            in: RoundedRectangle(cornerRadius: 24))
            }.buttonStyle(.plain)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Menu {
                    Button("LiDAR mesh", systemImage: "cube.transparent") { studio.request(.lidar) }
                    Button("Guided photos", systemImage: "camera.aperture") { studio.request(.photos) }
                } label: {
                    tile("Scan object", symbol: "cube", detail: "LiDAR or photos")
                }
                Button { importing = true } label: {
                    tile("Import STL", symbol: "square.and.arrow.down", detail: "Binary · mm · Z up")
                }
            }.buttonStyle(.plain)
        }
    }

    private func tile(_ title: String, symbol: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentColor).padding(.bottom, 6)
            Text(title).font(.headline).foregroundStyle(.primary)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }.multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading).padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }

    private func interrupted(_ listing: LibraryListing) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Interrupted photo scan", systemImage: "exclamationmark.circle").font(.headline)
            Text(listing.canRebuild ? "The images are ready for reconstruction." : "The image set was incomplete. Discard it to start again.")
            HStack {
                if listing.canRebuild {
                    Button("Rebuild") { studio.rebuild(retain: keepPhotos) }.buttonStyle(.borderedProminent)
                }
                Button("Discard", role: .destructive) { action = .discard }.buttonStyle(.bordered)
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Saved on this device").font(.title3.bold())
            Picker("Project type", selection: $filter) {
                Text("All").tag(0)
                Text("Rooms").tag(1)
                Text("Objects").tag(2)
            }.pickerStyle(.segmented)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 310), spacing: 14)], spacing: 12) {
                ForEach(projects) { p in
                    HStack(spacing: 0) {
                        Button { studio.run("Opening") { try await studio.open(p.id) } } label: {
                            HStack(spacing: 14) {
                                if !typeSize.isAccessibilitySize {
                                    Sketch(lines: p.sketch, room: p.kind.isRoom).frame(width: 76, height: 76)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(p.kind.title).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                                    Text(p.name).font(.headline).lineLimit(2)
                                    Text(p.updated, style: .date).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle()).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier(p.kind.isRoom ? "saved.room" : "saved.object")
                        Menu {
                            Button("Rename", systemImage: "pencil") { name = p.name; action = .rename(p) }
                            Button("Duplicate", systemImage: "plus.square.on.square") {
                                studio.run("Duplicating") { try await studio.store.duplicate(p.id) }
                            }
                            if p.previous != nil {
                                Button("Swap with previous save", systemImage: "clock.arrow.circlepath") {
                                    studio.run("Restoring") { try await studio.store.restorePrevious(p.id) }
                                }
                            }
                            if p.kind.isRoom {
                                Button("Clear unused imports", systemImage: "externaldrive") {
                                    studio.run("Checking saved layouts") {
                                        let n = try await studio.store.clearUnusedAssets(p.id)
                                        studio.message = n == 0 ? "No unused models found." : "Removed \(n) unused model(s)."
                                    }
                                }
                            }
                            if p.sourceFiles.contains("Photos") {
                                Button("Remove source photos", systemImage: "photo.badge.minus", role: .destructive) {
                                    action = .removePhotos(p)
                                }
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) { action = .delete(p) }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 50)
                        }.accessibilityLabel("Actions for \(p.name)")
                    }.padding(12)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Try an example").font(.title3.bold())
            Text("Open a synthetic project to explore the tools without a camera.")
                .font(.subheadline).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                exampleButton("Furnished studio", subtitle: "Plan, measure and arrange", icon: "sofa", room: true)
                Divider().padding(.leading, 70)
                exampleButton("100 mm cube", subtitle: "Inspect geometry and export STL", icon: "cube.transparent", room: false)
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private func exampleButton(_ title: String, subtitle: String, icon: String, room: Bool) -> some View {
        Button { filter = 0; studio.example(room: room) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 42, height: 42)
                    .foregroundStyle(Color.accentColor).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            }.padding(16).contentShape(Rectangle()).multilineTextAlignment(.leading)
        }.buttonStyle(.plain)
        .accessibilityIdentifier(room ? "example.room" : "example.cube")
    }
}

private struct StudioSettings: View {
    @AppStorage("units") private var units = DisplayUnits.metric
    @AppStorage("keepPhotos") private var keepPhotos = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Measurements") {
                    Picker("Display", selection: $units) {
                        Text("Metric").tag(DisplayUnits.metric)
                        Text("Imperial").tag(DisplayUnits.imperial)
                    }.pickerStyle(.segmented)
                    Text("STL always uses millimetres. Confirm scale in your slicer.").font(.footnote)
                }
                Section("Camera capabilities") {
                    ForEach(CaptureMode.allCases) { mode in
                        LabeledContent(mode.title) {
                            Text(mode.unavailable == nil ? "Supported" : "Unavailable")
                        }
                    }
                }
                Section {
                    Toggle("Keep photo reconstruction files", isOn: $keepPhotos)
                    Text("When enabled, the original images, checkpoints and textured model stay in the project. Delete them from the project menu. Interrupted sets remain until rebuilt or discarded.")
                    Text("Room scans can include a private alignment map. Projects live in this app’s storage and may be included in device backups. Share only the files you intend to send.")
                } header: { Text("Privacy & storage") }
                Section("Before you scan") {
                    Text("Keep objects still during LiDAR capture. Watch for missing bases, reflections, glass and thin edges. For rooms, cover all walls and corners.")
                    Text("Compare important dimensions against a physical reference. Clearance and mesh checks are estimates.")
                }
            }
            .navigationTitle("Studio settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
