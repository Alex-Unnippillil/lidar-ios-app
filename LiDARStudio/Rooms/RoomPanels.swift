import SwiftUI
import StudioCore

extension DisplayUnits {
    var inputLabel: String { self == .metric ? "m" : "in" }
    func editableLength(_ metres: Double) -> String {
        let value = self == .metric ? metres : metres / 0.0254
        return value.formatted(.number.precision(.fractionLength(0...5)).grouping(.never))
    }
    func parseLength(_ text: String) -> Double? {
        let separator = Locale.current.decimalSeparator ?? "."
        let normalized = text.replacingOccurrences(of: separator, with: ".")
        guard let value = Double(normalized), value > 0, value.isFinite else { return nil }
        return self == .metric ? value : value * 0.0254
    }
    func dimensions(_ d: SIMD3<Double>) -> String { [d.x, d.z, d.y].map(length).joined(separator: " × ") }
}

struct RoomSelection: View {
    let room: RoomDocument
    let selected: UUID?
    let units: DisplayUnits
    let choose: (UUID?) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if selected != nil { Button("Clear selection") { choose(nil) } }
                Section("Furniture") {
                    ForEach(Array(room.placements.enumerated()), id: \.element.id) { index, item in
                        if matches(item.asset.name) {
                            row(item.id, name: item.asset.name, detail: "Item \(index + 1) · " + units.dimensions(item.size))
                                .accessibilityIdentifier("select.asset." + item.asset.id)
                        }
                    }
                }
                Section("Walls") {
                    ForEach(Array(room.walls.enumerated()), id: \.element.id) { index, wall in
                        let name = "Wall \(index + 1)"
                        if matches(name) {
                            row(wall.id, name: name, detail: units.length(wall.length))
                        }
                    }
                }
            }
            .navigationTitle("Select an item")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Furniture or wall number")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    private func matches(_ name: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query)
    }

    private func row(_ id: UUID, name: String, detail: String) -> some View {
        Button { choose(id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selected == id { Image(systemName: "checkmark") }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityAddTraits(selected == id ? .isSelected : [])
    }
}

struct FurnitureInspector: View {
    let item: Placement
    let design: RoomDocument
    let units: DisplayUnits
    let edit: (Placement, String) -> Void
    let delete: () -> Void
    let duplicate: () -> Void
    @State private var customScale = false

    private var nearest: Wall? {
        design.walls.filter { $0.length >= item.size.x }.min {
            ($0.closest(to: item.center) - item.center).metres < ($1.closest(to: item.center) - item.center).metres
        }
    }

    var body: some View {
        let clearance = design.clearance(for: item)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.asset.name).font(.headline)
                if item.scale != 1 { Text("Custom scale").font(.caption).foregroundStyle(.orange) }
                Spacer()
                Menu {
                    Button("Duplicate", systemImage: "plus.square.on.square", action: duplicate)
                    Button("Delete", systemImage: "trash", role: .destructive, action: delete)
                } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 40, height: 30) }
                .accessibilityLabel("Furniture actions")
            }
            Text(units.dimensions(item.size) + " · W × D × H").font(.footnote.monospacedDigit())
            if !item.asset.verified { Text("Imported dimensions unverified").font(.caption).foregroundStyle(.orange) }
            if clearance.outside == true || clearance.overlaps {
                Label(clearance.outside == true ? "Extends beyond floor" : "Contact or overlap in plan", systemImage: "exclamationmark.triangle")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            }
            Text("Wall \(clearance.nearestWall.map(units.length) ?? "—")   ·   Furniture \(clearance.nearestItem.map(units.length) ?? "—")")
                .font(.footnote.monospacedDigit())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button { rotate(15) } label: { Label("15°", systemImage: "rotate.left") }
                        .accessibilityLabel("Rotate left fifteen degrees")
                    Button { rotate(-15) } label: { Label("15°", systemImage: "rotate.right") }
                        .accessibilityLabel("Rotate right fifteen degrees")
                    Button("Snap to wall") {
                        if let nearest { edit(item.snapped(to: nearest), "Aligned") }
                    }.disabled(nearest == nil)
                    Menu("Nudge 5 cm") {
                        Button("Left") { move(-0.05, 0) }
                        Button("Right") { move(0.05, 0) }
                        Button("Up") { move(0, -0.05) }
                        Button("Down") { move(0, 0.05) }
                    }
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            Toggle("Unlock scale", isOn: $customScale).font(.footnote)
            if customScale {
                HStack {
                    Stepper("Scale \(item.scale.formatted(.percent.precision(.fractionLength(0))))", value: Binding(
                        get: { item.scale }, set: { value in
                            var updated = item
                            updated.scale = (value * 100).rounded() / 100
                            edit(updated, "Resized")
                        }
                    ), in: 0.1...3, step: 0.05)
                    Button("Reset") {
                        var updated = item
                        updated.scale = 1
                        edit(updated, "Reset scale of")
                    }
                }.font(.footnote)
            }
            Text("Unverified plan distances use rotated rectangular envelopes and continuous 100 mm walls. Check doorways, overhead space and fit on site.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func rotate(_ degrees: Double) {
        var updated = item
        updated.yaw = (item.yaw + degrees * .pi / 180).truncatingRemainder(dividingBy: 2 * .pi)
        edit(updated, "Rotated")
    }

    private func move(_ dx: Double, _ dz: Double) {
        var updated = item
        updated.center += PlanPoint(dx, dz)
        edit(updated, "Moved")
    }
}

/// Project the same primitives that appear in AR and USDZ.
private struct CatalogThumbnail: View {
    let asset: FurnitureAsset

    var body: some View {
        Canvas { context, size in
            let d = asset.dimensions
            let w = Double(size.width), h = Double(size.height)
            let fit = min(w / (0.87 * (d.x + d.z)), h / (d.y + 0.4 * (d.x + d.z))) * 0.82
            func project(_ v: SIMD3<Double>) -> CGPoint {
                let x = (v.x - v.z) * 0.87 * fit
                let y = ((v.x + v.z) * 0.4 - v.y + d.y / 2) * fit
                return CGPoint(x: x + w / 2, y: y + h / 2)
            }
            let blocks = asset.parts.sorted { a, b in
                a.origin.x + a.origin.z + a.origin.y < b.origin.x + b.origin.z + b.origin.y
            }
            for block in blocks {
                let lo = block.origin - block.size / 2, hi = block.origin + block.size / 2
                let rgb = block.color
                func face(_ points: [SIMD3<Double>]) -> Path {
                    var path = Path()
                    path.addLines(points.map(project))
                    path.closeSubpath()
                    return path
                }
                let side = face([[hi.x, lo.y, lo.z], [hi.x, hi.y, lo.z], hi, [hi.x, lo.y, hi.z]])
                let front = face([[lo.x, lo.y, hi.z], [lo.x, hi.y, hi.z], hi, [hi.x, lo.y, hi.z]])
                let top = face([[lo.x, hi.y, lo.z], [hi.x, hi.y, lo.z], hi, [lo.x, hi.y, hi.z]])
                for (path, light) in [(side, 0.72), (front, 1.0), (top, 1.25)] {
                    let ink = Color(red: rgb.x * light, green: rgb.y * light, blue: rgb.z * light)
                    context.fill(path, with: .color(ink))
                }
            }
        }
        .frame(width: 66, height: 56)
        .background(Color.teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }
}

struct FurnitureLibrary: View {
    let units: DisplayUnits
    let add: (FurnitureAsset) -> Void
    let chooseFile: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(FurnitureAsset.catalog) { asset in
                        Button { add(asset) } label: {
                            HStack(spacing: 12) {
                                CatalogThumbnail(asset: asset)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(asset.name).font(.headline).foregroundStyle(.primary)
                                    Text(units.dimensions(asset.dimensions)).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle")
                            }
                        }
                        .accessibilityIdentifier("catalog." + asset.id)
                    }
                } header: { Text("Width × depth × height") }
                footer: { Text("Original CC0 designs. Dimensions describe the model, independent of real products.") }
                Section {
                    Button(action: chooseFile) { Label("Import USDZ", systemImage: "square.and.arrow.down") }
                } footer: {
                    Text("Use a trusted static model with correct source units, under 32 MiB. Confirm its dimensions before relying on fit. The 3D preview shows your model. USDZ exports use its size envelope.")
                }
            }
            .navigationTitle("Furniture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }
}

struct WallCorrection: View {
    let room: RoomDocument
    let wall: Wall
    let units: DisplayUnits
    let commit: (RoomDocument, String) -> Void
    @State private var input = ""
    @State private var snap = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Length in \(units.inputLabel)") {
                    TextField("Wall length", text: $input).keyboardType(.decimalPad)
                    Toggle("Snap to nearest axis", isOn: $snap)
                }
                Section("Geometry") {
                    Text("Point A stays fixed. Point B and connected corners move together. Openings retain their width and fractional position. Furniture stays in project coordinates.")
                    Text("Corrections are marked * on plans. Verify clearances again after editing.")
                    if let issue { Text(issue).foregroundStyle(.red) }
                }.font(.footnote)
            }
            .navigationTitle("Edit wall")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") {
                        guard let length = units.parseLength(input) else { issue = "Enter a positive length."; return }
                        do {
                            let next = try room.editingWall(wall.id, length: length, orthogonal: snap)
                            let action = snap ? "Snapped and changed wall" : "Changed wall"
                            commit(next, "\(action) from \(units.length(wall.length)) to \(units.length(length))")
                        } catch { issue = error.localizedDescription }
                    }
                }
            }
            .onAppear { input = units.editableLength(wall.length) }
        }
        .presentationDetents([.medium, .large])
    }
}

struct RoomDetails: View {
    let room: RoomDocument
    let units: DisplayUnits
    let rename: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Plan label") {
                    TextField("Room", text: $label)
                    let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Update label") { rename(name) }
                        .disabled(name.isEmpty || name.count > 38 || name == room.name)
                }
                Section("Level \(room.story) · Rev \(room.revision)") {
                    LabeledContent("Floor elevation", value: units.length(room.elevation))
                    LabeledContent("Area", value: room.area.map(units.area) ?? "Unknown")
                    LabeledContent("Perimeter", value: room.perimeter.map(units.length) ?? "Unknown")
                    Text("Plan space only. Live AR needs separate alignment. Wall thickness is inferred at 100 mm. Classification confidence describes categories. Verify dimensions independently.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !room.openings.isEmpty {
                    Section("Openings") {
                        ForEach(room.openings) { op in
                            VStack(alignment: .leading) {
                                Text(op.kind.rawValue.capitalized + (op.wallID == nil ? " · unresolved" : ""))
                                Text("\(units.length(op.width)) × \(units.length(op.height)) · Sill \(units.length(op.sill))")
                                    .font(.footnote)
                            }
                        }
                    }
                }
                Section("Saved plan readings") {
                    if room.measurements.isEmpty { Text("Use Measure to record a distance.").foregroundStyle(.secondary) }
                    ForEach(room.measurements.reversed()) { reading in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Plan · \(units.length((reading.start - reading.end).metres))")
                            if let reference = reading.reference { Text("Your reference · \(units.length(reference))") }
                            Text("r\(reading.revision) · \(reading.date.formatted())").font(.caption).foregroundStyle(.secondary)
                            if reading.revision < room.revision { Text("Earlier revision. Recheck against current geometry.").font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }
                if !room.history.isEmpty {
                    Section("History") {
                        ForEach(Array(room.history.reversed().enumerated()), id: \.offset) { _, text in
                            Text(text).font(.footnote)
                        }
                    }
                }
            }
            .onAppear { label = room.name }
            .navigationTitle("Room details").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
