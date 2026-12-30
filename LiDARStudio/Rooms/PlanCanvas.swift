import SwiftUI
import StudioCore

private extension PlanDrawing.Ink {
    var color: UIColor {
        let hex = UInt32(rawValue, radix: 16) ?? 0
        return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                       blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

private extension CGPoint {
    init(_ p: PlanPoint) { self.init(x: p.x, y: p.y) }
    var vector: PlanPoint { PlanPoint(x, y) }
}

private extension PlanDrawing {
    func render(_ context: CGContext) {
        for primitive in primitives {
            switch primitive {
            case let .line(a, b, ink, thickness):
                context.setStrokeColor(ink.color.cgColor)
                context.setLineWidth(thickness)
                context.move(to: CGPoint(a))
                context.addLine(to: CGPoint(b))
                context.strokePath()
            case let .polygon(outline, fill, stroke, width):
                guard let first = outline.first else { continue }
                context.setFillColor(fill.color.cgColor)
                context.setStrokeColor(stroke.color.cgColor)
                context.setLineWidth(width)
                context.move(to: CGPoint(first))
                for p in outline.dropFirst() { context.addLine(to: CGPoint(p)) }
                context.closePath()
                context.drawPath(using: .fillStroke)
            case let .label(s, p, ink, size):
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
                    .foregroundColor: ink.color
                ]
                let bounds = (s as NSString).size(withAttributes: attributes)
                let position = CGPoint(x: p.x - bounds.width / 2, y: p.y - bounds.height / 2)
                (s as NSString).draw(at: position, withAttributes: attributes)
            }
        }
    }
}

extension PlanSheet {
    func pdf() -> Data {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 842, height: 595))
        return renderer.pdfData { page in
            page.beginPage()
            func write(_ text: String, _ y: CGFloat, _ size: CGFloat) {
                let font = UIFont.systemFont(ofSize: size, weight: size > 12 ? .semibold : .regular)
                (text as NSString).draw(at: CGPoint(x: 41, y: y),
                                        withAttributes: [.font: font, .foregroundColor: PlanDrawing.Ink.graphite.color])
            }
            write(title, 17, 18)
            write(detail, 42, 12)
            write(footer, 560, 10)
            page.cgContext.translateBy(x: 41, y: 71)
            drawing.render(page.cgContext)
        }
    }
}

private struct VectorPlan: UIViewRepresentable {
    let drawing: PlanDrawing

    final class Board: UIView {
        var drawing: PlanDrawing? { didSet { setNeedsDisplay() } }

        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext(), let drawing else { return }
            let step = max(12, min(64, drawing.ratio / 2))
            let origin = drawing.screen(.zero)
            context.setFillColor(UIColor(red: 0.77, green: 0.83, blue: 0.82, alpha: 1).cgColor)
            for x in stride(from: origin.x.truncatingRemainder(dividingBy: step), to: bounds.width, by: step) {
                for y in stride(from: origin.y.truncatingRemainder(dividingBy: step), to: bounds.height, by: step) {
                    context.fillEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            drawing.render(context)
        }
    }

    func makeUIView(context: Context) -> Board {
        let board = Board()
        board.backgroundColor = UIColor(red: 0.94, green: 0.96, blue: 0.96, alpha: 1)
        board.contentMode = .redraw
        board.isUserInteractionEnabled = false
        return board
    }

    func updateUIView(_ view: Board, context: Context) { view.drawing = drawing }
}

struct PlanCanvas: View {
    let room: RoomDocument
    let units: DisplayUnits
    @Binding var selected: UUID?
    @Binding var ruler: [PlanPoint]
    let measuring: Bool
    let moved: (Placement) -> Void
    @State private var zoom = 1.0
    @State private var offset = PlanPoint.zero
    @GestureState private var pinch = 1.0
    @GestureState private var drag: DragGesture.Value?
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 11

    private func hit(_ p: PlanPoint, _ drawing: PlanDrawing) -> UUID? {
        let point = drawing.project(p)
        if let item = room.placements.last(where: { Footprint.contains(point, in: $0.corners) }) { return item.id }
        let candidates = room.walls.map { ($0.id, ($0.closest(to: point) - point).metres) }
        if let nearest = candidates.min(by: { $0.1 < $1.1 }), nearest.1 * drawing.ratio <= 22 { return nearest.0 }
        return nil
    }

    private func movedItem(_ drag: DragGesture.Value, _ drawing: PlanDrawing) -> Placement? {
        guard !measuring, let id = hit(drag.startLocation.vector, drawing),
              var item = room.placements.first(where: { $0.id == id }) else { return nil }
        item.center += (drag.location.vector - drag.startLocation.vector) / drawing.ratio
        return item
    }

    private func drawing(_ size: CGSize, ignoringDrag: Bool = false) -> PlanDrawing {
        let bounds = PlanPoint(max(1, size.width), max(1, size.height))
        let scale = max(0.4, min(8, zoom * pinch))
        let font = min(17, Double(self.size))
        let base = PlanDrawing(room, units: units, size: bounds, zoom: scale, offset: offset,
                               selection: selected, ruler: ruler, font: font)
        guard let drag, !ignoringDrag else { return base }
        if let item = movedItem(drag, base), let i = room.placements.firstIndex(where: { $0.id == item.id }) {
            var preview = room
            preview.placements[i] = item
            return PlanDrawing(preview, units: units, size: bounds, zoom: scale, offset: offset, selection: item.id, font: font)
        }
        let delta = drag.location.vector - drag.startLocation.vector
        return PlanDrawing(room, units: units, size: bounds, zoom: scale, offset: offset + delta,
                           selection: selected, ruler: ruler, font: font)
    }

    var body: some View {
        GeometryReader { proxy in
            let plan = drawing(proxy.size)
            VectorPlan(drawing: plan)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { event in
                    if measuring {
                        if ruler.count >= 2 { ruler.removeAll() }
                        ruler.append(plan.project(event.location.vector))
                    } else {
                        selected = hit(event.location.vector, plan)
                    }
                })
                .simultaneousGesture(DragGesture(minimumDistance: 4)
                    .updating($drag) { value, state, _ in state = value }
                    .onEnded { value in
                        if let item = movedItem(value, drawing(proxy.size, ignoringDrag: true)) {
                            selected = item.id
                            moved(item)
                        } else {
                            offset += value.location.vector - value.startLocation.vector
                        }
                    })
                .simultaneousGesture(MagnifyGesture()
                    .updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = min(8, max(0.4, zoom * $0.magnification)) })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Floor plan with \(room.walls.count) walls and \(room.placements.count) furniture items. Select an element from the list below.")
                .overlay(alignment: .top) {
                    if let drag, let moving = movedItem(drag, drawing(proxy.size, ignoringDrag: true)) {
                        let gaps = room.clearance(for: moving)
                        HStack {
                            if gaps.overlaps || gaps.outside == true {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            }
                            Text("Wall \(gaps.nearestWall.map(units.length) ?? "—")  ·  Furniture \(gaps.nearestItem.map(units.length) ?? "—")")
                        }
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(9).background(.regularMaterial, in: Capsule()).padding(8)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        zoom = 1
                        offset = .zero
                    } label: {
                        Image(systemName: "viewfinder").frame(width: 44, height: 44)
                            .background(.regularMaterial, in: Circle())
                    }
                    .accessibilityLabel("Fit plan")
                    .padding(8)
                }
        }
        .clipped()
    }
}
