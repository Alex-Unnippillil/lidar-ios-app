import SwiftUI
import StudioCore
import UniformTypeIdentifiers

private enum RoomMode: String, CaseIterable { case plan = "Plan", space = "3D", ruler = "Measure" }

private enum RoomPanel: Identifiable {
    case assets, details, selection, edit(Wall), share(URL)
    var id: String {
        switch self {
        case .assets: return "catalog"
        case .selection: return "selection"
        case .details: return "details"
        case .edit(let wall): return wall.id.uuidString
        case .share(let url): return url.path
        }
    }
}

@MainActor
struct RoomEditor: View {
    let room: RoomDocument
    let units: DisplayUnits
    let assetDirectory: URL
    let save: (RoomDocument) async throws -> Void
    let live: (RoomDocument) -> Void
    @State private var design: RoomDocument
    @State private var mode: RoomMode = .plan
    @State private var wallsVisible = true
    @State private var viewpoint = 0
    @State private var selected: UUID?
    @State private var undo: [RoomDocument] = []
    @State private var redo: [RoomDocument] = []
    @State private var ruler: [PlanPoint] = []
    @State private var reference = ""
    @State private var panel: RoomPanel?
    @State private var importing = false
    @State private var busy: String?
    @State private var operation: Task<Void, Never>?
    @State private var saving = false
    @State private var unsaved = false
    @State private var error: String?
    @State private var pickingFile = false
    @State private var sharedFile: URL?
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dismiss) private var dismiss

    init(room: RoomDocument, units: DisplayUnits, assetDirectory: URL,
         save: @escaping (RoomDocument) async throws -> Void, live: @escaping (RoomDocument) -> Void) {
        self.room = room
        self.units = units
        self.assetDirectory = assetDirectory
        self.save = save
        self.live = live
        _design = State(initialValue: room.resolvingOpenings())
    }

    private var selectedItem: Placement? { design.placements.first { $0.id == selected } }
    private var selectedWall: Wall? { design.walls.first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("View", selection: $mode) {
                    ForEach(RoomMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                }.pickerStyle(.segmented)
                Button { panel = .details } label: { Image(systemName: "info.circle").font(.title3).frame(width: 36, height: 40) }
                    .accessibilityLabel("Room details and saved measurements")
            }
            .padding(.horizontal)
            .padding(.bottom, 6)

            GeometryReader { proxy in
                let compact = verticalSize == .compact && proxy.size.width > 520
                let layout = compact ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    viewport
                    VStack(spacing: 0) {
                        Divider()
                        workTools.padding(.horizontal, 12).padding(.vertical, 6)
                        Divider()
                        ScrollView {
                            inspector.padding(.horizontal).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                    .frame(width: compact ? min(330, proxy.size.width * 0.48) : nil,
                           height: compact ? nil : min(260, max(135, proxy.size.height * 0.38)))
                }
            }
        }
        .toolbar { commands }
        .navigationBarBackButtonHidden(saving || unsaved || busy != nil)
        .overlay {
            if let busy {
                ZStack {
                    Color.black.opacity(0.22).ignoresSafeArea()
                    VStack(spacing: 16) {
                        ProgressView(busy)
                        Button("Cancel") { operation?.cancel() }
                    }.padding(22).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
        }
        .onDisappear { operation?.cancel() }
        .onChange(of: room) { _, latest in
            guard !saving, !unsaved, latest != design else { return }
            design = latest.resolvingOpenings()
            selected = nil
            undo.removeAll()
            redo.removeAll()
            ruler.removeAll()
        }
        .onChange(of: mode) { _, value in
            if value != .ruler { ruler.removeAll(); reference = "" }
        }
        .onChange(of: ruler) { _, points in if points.count < 2 { reference = "" } }
        .sheet(item: $panel, onDismiss: closePanel) { sheet in
            switch sheet {
            case .selection:
                RoomSelection(room: design, selected: selected, units: units) { id in
                    selected = id
                    if mode == .ruler || selectedWall != nil { mode = .plan }
                    panel = nil
                }
            case .assets:
                FurnitureLibrary(units: units, add: { asset in panel = nil; insert(asset) }, chooseFile: {
                    pickingFile = true
                    panel = nil
                })
            case .details:
                RoomDetails(room: design, units: units, rename: { name in
                    panel = nil
                    var next = design
                    next.name = name
                    change(next, "Changed room label")
                })
            case .edit(let wall):
                WallCorrection(room: design, wall: wall, units: units) { next, reason in
                    panel = nil
                    change(next, reason)
                }
            case .share(let url):
                ActivitySheet(items: [url])
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.usdz]) { result in
            switch result {
            case .success(let url): loadAsset(url)
            case .failure(let issue): error = issue.localizedDescription
            }
        }
        .alert("Room editor", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            if unsaved {
                Button("Retry save") { persist() }
                Button("Discard unsaved changes", role: .destructive) { dismiss() }
            }
            Button("Dismiss", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var viewport: some View {
        if mode == .space {
            RoomScene(room: design, directory: assetDirectory, wallsVisible: wallsVisible, viewpoint: viewpoint) { error = $0 }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 14) {
                        Button { wallsVisible.toggle() } label: {
                            Label(wallsVisible ? "Hide walls" : "Show walls", systemImage: "square.split.2x1")
                        }
                        Button { viewpoint += 1 } label: {
                            Label(viewpoint.isMultiple(of: 2) ? "Top" : "Orbit", systemImage: "cube")
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(12).background(.regularMaterial, in: Capsule()).padding(10)
                }
        } else {
            PlanCanvas(room: design, units: units, selected: $selected, ruler: $ruler, measuring: mode == .ruler) {
                replace($0, "Moved")
            }
        }
    }

    @ToolbarContentBuilder private var commands: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                guard let previous = undo.popLast() else { return }
                redo.append(design)
                apply(previous, "Undo edit")
            } label: { Image(systemName: "arrow.uturn.backward") }
            .disabled(undo.isEmpty || busy != nil)
            .accessibilityLabel("Undo")
            Button {
                guard let next = redo.popLast() else { return }
                undo.append(design)
                apply(next, "Redo edit")
            } label: { Image(systemName: "arrow.uturn.forward") }
            .disabled(redo.isEmpty || busy != nil)
            .accessibilityLabel("Redo")
            Menu {
                Button("PDF • print at 100%") { export("pdf") }
                Button("SVG • vector plan") { export("svg") }
                Button("USDZ • 3D design") { export("usdz") }
                if design.placements.contains(where: { $0.asset.file != nil }) {
                    Text("USDZ represents private imports by their size envelopes.")
                }
            } label: { Image(systemName: "square.and.arrow.up") }
            .disabled(busy != nil)
            .accessibilityLabel("Export")
        }
    }

    private var workTools: some View {
        HStack(spacing: 10) {
            Button { panel = .assets } label: { Label("Add", systemImage: "plus") }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("layout.add")
            Button { panel = .selection } label: {
                Label("Select", systemImage: "list.bullet")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("layout.select")
            Spacer(minLength: 0)
            if saving {
                ProgressView().accessibilityLabel("Saving")
            } else if unsaved {
                Button("Unsaved") { error = "Retry saving or discard changes since the last successful save." }
                    .foregroundStyle(.orange)
            } else {
                Button { live(design) } label: {
                    Label("Live AR", systemImage: "arkit").frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
        .font(.subheadline.weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var inspector: some View {
        if mode == .ruler {
            measurePanel
        } else if let item = selectedItem {
            FurnitureInspector(item: item, design: design, units: units, edit: replace,
                               delete: { delete(item) }, duplicate: { duplicate(item) })
                .id(item.id)
        } else if let wall = selectedWall {
            wallPanel(wall)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(design.name).font(.headline)
                    Spacer()
                    Text("\(design.placements.count) items")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("layout.count")
                }
                HStack(spacing: 18) {
                    metric("Area", design.area.map(units.area) ?? "Unknown")
                    metric("Perimeter", design.perimeter.map(units.length) ?? "Unknown")
                }
                Text(mode == .plan
                     ? "Tap a wall to edit it. Drag furniture to move it or pinch to zoom."
                     : "Drag to orbit. Pinch to zoom. Use Select to adjust furniture.")
                    .font(.footnote).foregroundStyle(.secondary)
                if design.openings.contains(where: { $0.wallID == nil }) {
                    Label("Unresolved openings appear as ? in plan and are omitted from 3D.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if design.floor.isEmpty {
                    Text(design.boundary.isEmpty ? "The boundary is incomplete. Scan all corners again to measure the floor." : "Floor inferred from wall endpoints.")
                        .font(.footnote)
                }
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
    }

    private func wallPanel(_ wall: Wall) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                metric("Length", units.length(wall.length))
                metric("Height", units.length(wall.height))
                Spacer()
                Button("Edit") { panel = .edit(wall) }.buttonStyle(.bordered)
            }
            Text(wall.edited ? "Manually edited" : "Classification confidence · \(wall.confidence)")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(design.openings.filter { $0.wallID == wall.id }) { opening in
                Text("\(opening.kind.rawValue.capitalized) · \(units.length(opening.width)) × \(units.length(opening.height))")
                    .font(.footnote)
            }
        }
    }

    private var measurePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if ruler.count == 2 {
                Text(units.length((ruler[1] - ruler[0]).metres)).font(.title3.weight(.semibold))
                TextField("Optional tape reference (\(units.inputLabel))", text: $reference)
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Save measurement") {
                        let ref = units.parseLength(reference)
                        guard reference.isEmpty || ref != nil else { error = "Enter a positive reference value."; return }
                        var next = design
                        next.measurements.append(.init(start: ruler[0], end: ruler[1], reference: ref, revision: design.revision + 1))
                        change(next, "Saved plan measurement")
                        ruler.removeAll()
                    }.buttonStyle(.borderedProminent)
                    Button("Reset") { ruler.removeAll() }
                }
            } else {
                Label(ruler.isEmpty ? "Tap the first point" : "Tap the second point", systemImage: "ruler")
                    .font(.headline)
                Text("Plan distance only. Pinch to zoom for more precise taps. View saved readings in Room details.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func insert(_ asset: FurnitureAsset) {
        var next = design
        let item = Placement(asset: asset, center: design.insertionPoint)
        next.placements.append(item)
        selected = item.id
        mode = .plan
        change(next, "Added \(asset.name)")
    }

    private func replace(_ item: Placement, _ action: String) {
        guard let i = design.placements.firstIndex(where: { $0.id == item.id }) else { return }
        var next = design
        next.placements[i] = item
        change(next, "\(action) \(item.asset.name)")
    }

    private func delete(_ item: Placement) {
        var next = design
        next.placements.removeAll { $0.id == item.id }
        selected = nil
        change(next, "Removed \(item.asset.name)")
    }

    private func duplicate(_ item: Placement) {
        var next = design
        var clone = item
        clone.id = UUID()
        clone.center += PlanPoint(0.2, 0.2)
        next.placements.append(clone)
        selected = clone.id
        change(next, "Duplicated \(item.asset.name)")
    }

    private func change(_ next: RoomDocument, _ reason: String) {
        guard next != design else { return }
        undo.append(design)
        if undo.count > 32 { undo.removeFirst() }
        redo.removeAll()
        apply(next, reason)
    }

    private func apply(_ next: RoomDocument, _ reason: String) {
        var revised = next
        revised.revision = design.revision + 1
        revised.history = Array((design.history + ["r\(revised.revision) · \(reason)"]).suffix(100))
        design = revised
        if selectedItem == nil && selectedWall == nil { selected = nil }
        ruler.removeAll()
        unsaved = true
        persist()
    }

    // Serialize saves and coalesce any edits arriving while the actor writes a revision.
    private func persist() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                while unsaved {
                    let snapshot = design
                    try await save(snapshot)
                    unsaved = design.revision != snapshot.revision
                }
            } catch {
                self.error = "Changes have not been saved. \(error.localizedDescription)"
            }
        }
    }

    private func loadAsset(_ source: URL) {
        busy = "Checking model…"
        operation = Task {
            defer { busy = nil; operation = nil }
            do { insert(try await FurnitureModels.importing(source, into: assetDirectory)) }
            catch is CancellationError {}
            catch { self.error = error.localizedDescription }
        }
    }

    private func closePanel() {
        if pickingFile { pickingFile = false; importing = true }
        if let sharedFile {
            try? FileManager.default.removeItem(at: sharedFile)
            self.sharedFile = nil
        }
    }

    private func export(_ format: String) {
        let snapshot = design
        let units = units
        busy = "Preparing \(format.uppercased())…"
        operation = Task {
            defer { busy = nil; operation = nil }
            let name = "Design-r\(snapshot.revision)-\(UUID().uuidString.prefix(6)).\(format)"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            do {
                let pdf = format == "pdf" ? PlanSheet(snapshot, units: units).pdf() : nil
                let writer = Task.detached(priority: .userInitiated) {
                    let data: Data
                    if let pdf { data = pdf }
                    else if format == "svg" { data = Data(PlanSheet(snapshot, units: units).svg().utf8) }
                    else { data = try DesignUSDZ.data(snapshot) }
                    try Task.checkCancellation()
                    try data.write(to: url, options: .atomic)
                }
                try await withTaskCancellationHandler(operation: { try await writer.value }, onCancel: { writer.cancel() })
                try Task.checkCancellation()
                sharedFile = url
                panel = .share(url)
            } catch {
                try? FileManager.default.removeItem(at: url)
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
