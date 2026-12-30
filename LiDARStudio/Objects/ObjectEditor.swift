import SwiftUI
import StudioCore

@MainActor
struct ObjectEditor: View {
    let units: DisplayUnits
    @StateObject private var model: ObjectWorkbench
    @State private var tab = 0
    @State private var wireframe = false
    @State private var crop: ObjectBounds?
    @State private var resetID = UUID()
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(mesh: TriangleMesh, source: TriangleMesh, units: DisplayUnits,
         save: @escaping (TriangleMesh) async throws -> Void) {
        self.units = units
        _model = StateObject(wrappedValue: ObjectWorkbench(mesh: mesh, source: source, save: save))
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground).ignoresSafeArea()
            if let data = model.preview {
                GeometryReader { proxy in
                    let wide = proxy.size.width > 760 || verticalSizeClass == .compact
                    if wide {
                        HStack(spacing: 0) {
                            canvas(data)
                            panel(data).frame(width: max(315, proxy.size.width * 0.46))
                        }
                    } else {
                        VStack(spacing: 0) {
                            canvas(data).frame(height: max(138, proxy.size.height * 0.39))
                            panel(data)
                        }
                    }
                }
                .disabled(model.progress != nil)
            } else if model.progress == nil {
                ContentUnavailableView {
                    Label("No preview", systemImage: "cube.transparent")
                } description: {
                    Text("Try inspecting the mesh again or open another project.")
                } actions: {
                    Button("Inspect again", action: model.load)
                }
            }
            if let progress = model.progress {
                VStack(spacing: 12) {
                    ProgressView(progress)
                    if !model.saving { Button("Cancel", role: .cancel, action: model.cancel) }
                }
                .padding(22)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.saving)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.apply(.undo) }
                    .disabled(!model.canUndo || model.comparing || model.progress != nil)
                Button("Redo", systemImage: "arrow.uturn.forward") { model.apply(.redo) }
                    .disabled(!model.canRedo || model.comparing || model.progress != nil)
            }
        }
        .onAppear(perform: model.load)
        .onDisappear(perform: model.cancel)
        .onChange(of: model.preview?.id) { _, _ in crop = nil }
        .onChange(of: tab) { _, _ in crop = nil }
        .alert("Mesh operation failed", isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(model.error ?? "") }
        .sheet(item: $model.share, onDismiss: model.removeExport) { item in
            ActivitySheet(items: [item.url])
        }
    }

    private func canvas(_ data: ObjectPreviewData) -> some View {
        ZStack {
            ObjectPreview(data: data, crop: crop, wireframe: wireframe)
                .id(resetID)
                .accessibilityLabel("Untextured mesh, \(data.faceCount) triangles")
                .accessibilityHint("Drag to orbit. Pinch to zoom.")
            VStack {
                HStack {
                    Button(action: {
                        tab = 0
                        model.toggleComparison()
                    }) {
                        Label(model.comparing ? "Back to edit" : "View source", systemImage: "square.on.square")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                    }
                    .background(.black.opacity(0.45), in: Capsule())
                    Spacer()
                    HStack(spacing: 0) {
                        Button { wireframe.toggle() } label: {
                            Image(systemName: wireframe ? "cube.fill" : "cube.transparent")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(wireframe ? "Show solid faces" : "Show wireframe")
                        Button { resetID = UUID() } label: {
                            Image(systemName: "viewfinder").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Reset camera")
                    }
                    .background(.black.opacity(0.45), in: Capsule())
                }
                Spacer()
                HStack {
                    Text(model.comparing ? "ORIGINAL" : "WORKING MESH")
                        .font(.caption2.bold()).tracking(1.2)
                    Spacer()
                    Text(data.count / 3 == data.faceCount ? "\(data.faceCount) faces" : "Sampled preview")
                        .font(.caption.monospacedDigit())
                }
                .padding(.horizontal, 6)
                .allowsHitTesting(false)
            }
            .foregroundStyle(.white)
            .padding(10)
        }
        .clipped()
    }

    private func panel(_ data: ObjectPreviewData) -> some View {
        VStack(spacing: 0) {
            if !model.comparing {
                Picker("Workspace", selection: $tab) {
                    Text("Inspect").tag(0)
                    Text("Prepare").tag(1)
                    Text("Export").tag(2)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 12)
            }
            Form {
                if !model.changeNote.isEmpty && !model.comparing {
                    Text(model.changeNote).font(.footnote).foregroundStyle(.secondary)
                }
                if tab == 0 || model.comparing {
                    InspectionPanel(data: data, units: units)
                } else if tab == 1 {
                    PreparationPanel(data: data, units: units, crop: $crop, apply: model.apply)
                        .id(data.id)
                } else {
                    PrintPanel(data: data, export: model.export)
                }
            }
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

private struct InspectionPanel: View {
    let data: ObjectPreviewData
    let units: DisplayUnits
    private var report: MeshValidationReport { data.report }

    var body: some View {
        Section {
            HStack(alignment: .top) {
                Image(systemName: report.passesScreen ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.passesScreen ? Color.teal : Color.orange)
                VStack(alignment: .leading, spacing: 5) {
                    Text(report.passesScreen ? "Topology screen passed" : "Geometry needs review").font(.headline)
                    Text(summary).font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(0..<3, id: \.self) { i in
                LabeledContent(["Width · X", "Height · Y", "Depth · Z"][i],
                               value: units.length(Double(data.bounds.size[i])))
            }
            if let volume = report.signedVolume {
                LabeledContent("Signed volume", value: String(format: "%.2f cm³", volume * 1_000_000))
            }
            LabeledContent("Triangles", value: data.faceCount.formatted())
        } footer: {
            Text("Compare these extents with a ruler. Scan accuracy and printability are unverified.")
        }
        Section("Geometry checks") {
            indicator("Nonfinite vertices", report.nonfiniteVertices)
            indicator("Invalid or trailing indices", report.invalidIndices)
            indicator("Degenerate faces", report.degenerateFaces)
            indicator("Duplicate faces", report.duplicateFaces)
            indicator("Boundary edges", report.boundaryEdges)
            indicator("Nonmanifold edges", report.nonmanifoldEdges)
            indicator("Nonmanifold vertices", report.nonmanifoldVertices)
            indicator("Winding conflicts", report.inconsistentEdges)
            indicator("Edge-connected shells", report.components, expected: 1)
            indicator("Intersecting pairs", report.intersectionPairs)
            if !report.intersectionTestComplete {
                Text("Intersection search stopped at its work limit. The count is a lower bound.")
                    .font(.footnote)
            }
        }
        Section("How to read these checks") {
            Text("A pass requires one closed manifold shell, valid unique triangles, consistent winding, positive signed volume and a complete numerical screen with no detected intersections. Very small overlaps may escape detection.")
            Text("The preview uses flat shading. Rotate it to inspect missing surfaces and the underside. A sampled preview can show extra gaps. Diagnostics and STL use all triangles.")
        }
        .font(.footnote)
    }

    private var summary: String {
        if !report.cleanFaces { return "Use Prepare to clean damaged and duplicate triangles." }
        if report.nonmanifoldEdges + report.nonmanifoldVertices > 0 { return "Check seams and junctions. Try a tighter crop or rescan." }
        if report.inconsistentEdges > 0 { return "Align the winding of adjacent faces in Prepare." }
        if report.boundaryEdges > 0 { return "Open edges detected. Check the underside and rescan missing surfaces." }
        if report.components != 1 { return "Separate shells detected. Inspect the background and intended gaps." }
        if report.intersectionPairs > 0 { return "Overlapping surfaces detected. Isolate the object or rescan." }
        if !report.intersectionTestComplete { return "Intersection search incomplete. Crop a smaller region." }
        if (report.signedVolume ?? 0) <= 0 { return "Check for inverted faces or a flattened part." }
        return "One closed shell with positive volume. Check dimensions before sharing."
    }

    private func indicator(_ name: String, _ value: Int, expected: Int = 0) -> some View {
        LabeledContent {
            Text(value.formatted()).monospacedDigit()
                .foregroundStyle(value == expected ? Color.secondary : Color.orange)
        } label: { Text(name) }
    }
}
