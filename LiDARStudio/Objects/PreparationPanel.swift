import SwiftUI
import StudioCore

struct PreparationPanel: View {
    let data: ObjectPreviewData
    let units: DisplayUnits
    @Binding var crop: ObjectBounds?
    let apply: (ObjectEdit) -> Void
    @State private var cropping = false
    @State private var tolerance = 0.2
    @State private var axis = 0
    @State private var reference = ""
    @State private var confirm = false
    @State private var low = SIMD3<Float>.zero
    @State private var high = SIMD3<Float>(repeating: 1)
    @FocusState private var typing: Bool

    private var measured: Double {
        Double(data.bounds.size[axis]) * (units == .metric ? 1000 : 1 / 0.0254)
    }

    private var entered: Double? {
        guard let d = try? Double(reference, format: .number), d.isFinite, d > 0 else { return nil }
        return d
    }

    var body: some View {
        Section {
            DisclosureGroup("Crop and trim support", isExpanded: $cropping) {
                Text("Keep triangles entirely inside the orange box. Raise the bottom to exclude a table or floor. Check for lost features along every cut.")
                    .font(.footnote)
                ForEach(0..<3, id: \.self) { k in
                    if data.bounds.size[k] > 0 {
                        slider(k, lower: true)
                        slider(k, lower: false)
                    }
                }
                Button("Apply open crop") { apply(.crop(selection)) }
                    .disabled(selection == data.bounds)
            }
            .onChange(of: cropping) { _, active in crop = active ? selection : nil }
            if data.report.components > 1 {
                Button("Keep largest surface only", role: .destructive) { confirm = true }
                    .confirmationDialog("Remove every smaller shell, including any intended parts?",
                                        isPresented: $confirm, titleVisibility: .visible) {
                        Button("Keep largest by area", role: .destructive) { apply(.largest) }
                    }
            }
        } header: { Text("Isolate") } footer: {
            Text("Edits save automatically. Undo is limited to recent steps. The original stays available.")
        }

        Section {
            Button("Clean invalid and duplicate faces") { apply(.clean) }
            if data.report.inconsistentEdges > 0 {
                Button("Align adjacent face winding") { apply(.align) }
            }
            Button("Reverse all faces") { apply(.flip) }
        } header: { Text("Repair") } footer: {
            Text("Cleanup also joins identical vertices. These tools leave holes open. Reverse all faces only if the whole surface is inside out.")
        }
        Section {
            LabeledContent("Limit", value: String(format: "%.2f mm", tolerance))
            Slider(value: $tolerance, in: 0.05...5, step: 0.05) { Text("Maximum vertex movement in millimetres") }
            Button("Weld nearby vertices") { apply(.weld(tolerance / 1000)) }
            Button("Smooth broad surfaces") { apply(.smooth(tolerance / 1000)) }
        } header: { Text("Refine") } footer: {
            Text("Welding can join small gaps and removes collapsed faces. Smoothing pins edges and creases over 30°. Start well below the smallest feature. Vertex movement does not bound surface error.")
        }

        Section {
            Picker("Reference axis", selection: $axis) {
                Text("Width X").tag(0)
                Text("Height Y").tag(1)
                Text("Depth Z").tag(2)
            }
            .pickerStyle(.segmented)
            .onChange(of: axis) { _, _ in reference = "" }
            LabeledContent("Mesh extent", value: units.length(Double(data.bounds.size[axis])))
            HStack {
                Text(units == .metric ? "Ruler (mm)" : "Ruler (in)")
                TextField("Reference", text: $reference)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                    .focused($typing)
                    .accessibilityLabel("Reference measurement")
                if typing { Button("Done") { typing = false } }
            }
            if let value = entered, measured > 0 {
                let factor = value / measured
                LabeledContent("Mesh vs. ruler", value: String(format: "%+.2f%%", (measured - value) * 100 / value))
                if (0.01...100).contains(factor) {
                    Button(String(format: "Apply uniform scale of %.4f×", factor)) { apply(.scale(Float(factor))) }
                } else {
                    Text("Choose a scale between 0.01× and 100×. Check your units.")
                }
            }
        } header: { Text("Compare scale") } footer: {
            Text("Measure the same bounding extent in the model’s current orientation. The ruler value is temporary. Applying scales all three axes about the center.")
        }
        Section {
            Button("Restore original mesh") { apply(.restore) }
        }
    }

    private var selection: ObjectBounds {
        let b = data.bounds
        var selected = b
        for k in 0..<3 {
            if low[k] > 0 { selected.low[k] = b.low[k] + low[k] * b.size[k] }
            if high[k] < 1 { selected.high[k] = b.low[k] + high[k] * b.size[k] }
        }
        return selected
    }

    private func slider(_ k: Int, lower: Bool) -> some View {
        let name = lower ? ["Left", "Bottom", "Back"][k] : ["Right", "Top", "Front"][k]
        let fraction = lower ? low[k] : 1-high[k]
        let amount = units.length(Double(fraction * data.bounds.size[k]))
        return VStack(alignment: .leading, spacing: 2) {
            LabeledContent(name, value: amount).font(.footnote)
            Slider(value: Binding(
                get: { lower ? low[k] : 1-high[k] },
                set: { value in
                    if lower { low[k] = max(0, min(value, high[k] - 0.001)) }
                    else { high[k] = min(1, max(1-value, low[k] + 0.001)) }
                    crop = selection
                }
            ), in: Float(0)...Float(0.999))
            .accessibilityLabel(name + " trim")
            .accessibilityValue(amount)
        }
    }
}

struct PrintPanel: View {
    let data: ObjectPreviewData
    let export: (STLAxis, STLOrigin) -> Void
    @State private var axis = STLAxis.zUp
    @State private var origin = STLOrigin.positive
    @State private var confirm = false
    @AppStorage("printWidth") private var width = 220
    @AppStorage("printDepth") private var depth = 220
    @AppStorage("printHeight") private var height = 250
    @FocusState private var editing: Bool

    private var mm: SIMD3<Float> { axis.dimensions(data.bounds.size) * 1000 }
    private var valid: Bool { [width,depth,height].allSatisfy { (1...100_000).contains($0) } }
    private var fits: Bool { mm.x <= Float(width) && mm.y <= Float(depth) && mm.z <= Float(height) }
    private var exportable: Bool {
        data.report.cleanFaces && data.report.inconsistentEdges == 0 && (data.report.signedVolume ?? 1) > 0
    }

    var body: some View {
        Section {
            Picker("Up direction", selection: $axis) {
                ForEach(STLAxis.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Picker("Origin", selection: $origin) {
                ForEach(STLOrigin.allCases, id: \.self) { Text($0.rawValue) }
            }
            LabeledContent("Extent X × Y × Z") {
                Text(String(format: "%.2f × %.2f × %.2f mm", mm.x, mm.y, mm.z)).monospacedDigit()
            }
        } header: { Text("Binary STL") } footer: {
            Text("STL has no standard units or textures. Choose millimetres in your slicer. Minimum moves the low corner to zero. Center can produce negative coordinates.")
        }
        Section {
            HStack {
                envelope("X", value: $width)
                envelope("Y", value: $depth)
                envelope("Z", value: $height)
                if editing { Button("Done") { editing = false } }
            }
            if !valid {
                Text("Use whole millimetres from 1 to 100,000.")
            } else if fits {
                Label("Within build dimensions", systemImage: "checkmark.circle")
            } else {
                Label("Exceeds build dimensions", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        } header: { Text("Printer envelope · mm") } footer: {
            Text("Envelope compares size only. Check bed position, thickness, supports, overhangs and material in a slicer.")
        }
        Section {
            if !exportable {
                Text("Resolve invalid or duplicate faces and winding issues before export. Check signed volume in Inspect.")
            } else if !data.report.passesScreen {
                Text("Unverified mesh. Review the diagnostics before slicing.")
                    .foregroundStyle(.orange)
            }
            Button {
                if data.report.passesScreen && valid && fits { export(axis, origin) }
                else { confirm = true }
            } label: {
                Label("Share STL", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!exportable)
            .confirmationDialog("The geometry or printer envelope needs review. Export for inspection?",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button("Export for inspection") { export(axis, origin) }
            }
        }
    }

    private func envelope(_ name: String, value: Binding<Int>) -> some View {
        VStack(alignment: .leading) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            TextField(name, value: value, format: .number.grouping(.never))
                .focused($editing)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Printer \(name) in millimetres")
        }
    }
}
