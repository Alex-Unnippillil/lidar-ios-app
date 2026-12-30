import Foundation

/// One vector display list feeds the interactive plan, PDF and SVG.
public struct PlanDrawing {
    public enum Ink: String {
        case graphite = "233C45", teal = "007971", warm = "AE5700", paper = "FFFFFF",
             tint = "DBEEEB", azure = "3676AA", line = "A1C2C1", overlay = "FFE0BB"
    }

    public enum Element {
        case line(PlanPoint, PlanPoint, Ink, Double)
        case polygon([PlanPoint], fill: Ink, stroke: Ink, width: Double)
        case label(String, PlanPoint, Ink, Double)
    }

    public let size: PlanPoint
    public let center: PlanPoint
    public let ratio: Double
    public let offset: PlanPoint
    public private(set) var primitives: [Element] = []

    public func screen(_ p: PlanPoint) -> PlanPoint { (p - center) * ratio + size / 2 + offset }
    public func project(_ p: PlanPoint) -> PlanPoint { (p - size / 2 - offset) / ratio + center }

    public init(_ room: RoomDocument, units: DisplayUnits, size: PlanPoint, scale: Double? = nil,
                zoom: Double = 1, offset: PlanPoint = .zero, selection: UUID? = nil,
                ruler: [PlanPoint] = [], font: Double = 11) {
        self.size = size
        self.offset = offset
        let bounds = room.planBounds
        let span = bounds.max - bounds.min
        let margin = min(55, min(size.x, size.y) * 0.18)
        let x = (size.x - 2 * margin) / max(0.1, span.x)
        let y = (size.y - 2 * margin) / max(0.1, span.y)
        self.ratio = scale ?? max(0.0001, min(x, y) * zoom)
        self.center = room.planCenter
        let depth = max(3, ratio * RoomDocument.wallDepth)
        let boundary = room.boundary
        let outline = boundary.map(screen)
        if !outline.isEmpty {
            primitives.append(.polygon(outline, fill: .paper, stroke: .line, width: 1))
        }
        for wall in room.walls {
            let ink: Ink = wall.id == selection ? .teal : (wall.edited ? .warm : .graphite)
            primitives.append(.line(screen(wall.start), screen(wall.end), ink, depth))
        }
        for op in room.openings {
            let p = screen(op.center)
            guard let parent = room.walls.first(where: { $0.id == op.wallID }) else {
                primitives.append(.label("?", p, .warm, font + 3))
                continue
            }
            let station = screen(parent.closest(to: op.center))
            let d = parent.direction * (op.width * ratio / 2)
            primitives.append(.line(station - d, station + d, .paper, depth + 1))
            let ink: Ink = op.kind == .window ? .azure : .teal
            primitives.append(.line(station - d, station + d, ink, op.kind == .window ? 2.5 : 1))
            for end in [station - d, station + d] {
                let n = parent.direction.left * (depth / 2 + 2)
                primitives.append(.line(end - n, end + n, ink, 1.5))
            }
        }
        var occupied: [(PlanPoint, Double)] = []
        if let active = room.walls.first(where: { $0.id == selection }) {
            for (point, label) in [(active.start, "A"), (active.end, "B")] {
                let anchor = screen(point)
                let u = PlanPoint(font * 0.85, 0), v = u.left
                let marker = [anchor - u - v, anchor + u - v, anchor + u + v, anchor - u + v]
                primitives.append(.polygon(marker, fill: .teal, stroke: .paper, width: 1))
                primitives.append(.label(label, anchor, .paper, font))
                occupied.append((anchor, font * 2))
            }
        }
        for item in room.placements {
            let active = item.id == selection
            let outline = item.corners.map(screen)
            primitives.append(.polygon(outline, fill: active ? .overlay : .tint, stroke: active ? .warm : .teal, width: active ? 2 : 1))
            let mid = (outline[2] + outline[3]) / 2
            let mark = PlanPoint(0, min(6, item.size.z * ratio / 4)).rotated(item.yaw)
            primitives.append(.line(mid, mid - mark, .teal, 2))
            let name = String(item.asset.name.prefix(14))
            let width = Double(name.count) * font * 0.63
            if max(item.size.x, item.size.z) * ratio > width || active {
                let p = screen(item.center)
                primitives.append(.label(name, p, .graphite, font))
                occupied.append((p, width))
            }
        }
        for wall in room.walls.sorted(by: { $0.length > $1.length }) {
            let label = (wall.edited ? "* " : "") + units.length(wall.length)
            let width = Double(label.count) * font * 0.63 + 4
            let mid = (wall.start + wall.end) / 2
            let normal = wall.direction.left
            let sign = Footprint.contains(mid + normal * 0.02, in: boundary) ? -1.0 : 1.0
            let shift = (abs(normal.x) * width + abs(normal.y) * font + depth) / 2 + 4
            for dist in [shift, -shift, shift + font + 4, -shift - font - 4] {
                let anchor = screen(mid) + normal * (dist * sign)
                guard anchor.x >= width / 2, anchor.x <= size.x - width / 2,
                      anchor.y >= font, anchor.y < size.y - font else { continue }
                let overlaps = occupied.contains {
                    abs($0.0.x - anchor.x) < ($0.1 + width) / 2 && abs($0.0.y - anchor.y) < font + 3
                }
                if overlaps && selection != wall.id { continue }
                let ink: Ink = wall.id == selection ? .teal : (wall.edited ? .warm : .graphite)
                primitives.append(.label(label, anchor, ink, font))
                occupied.append((anchor, width))
                break
            }
        }

        if let p = ruler.first {
            let a = screen(p)
            let b = screen(ruler.last ?? p)
            for point in [a, b] {
                let horizontal = PlanPoint(6, 0)
                primitives.append(.line(point - horizontal, point + horizontal, .warm, 2))
                primitives.append(.line(point - horizontal.left, point + horizontal.left, .warm, 2))
            }
            if ruler.count == 2 {
                primitives.append(.line(a, b, .warm, 2))
                primitives.append(.label(units.length((b - a).metres / ratio), (a + b) / 2 - PlanPoint(0, 12), .warm, font + 1))
            }
        }
        let step = units == .imperial ? 0.3048 : 1.0
        let metres = [100.0, 50, 20, 10, 5, 2, 1, 0.5, 0.25, 0.1, 0.05, 0.01].map { $0 * step }
            .first { $0 * ratio <= min(size.x * 0.32, 120) } ?? 0.01 * step
        let a = PlanPoint(16, size.y - 16)
        let b = a + PlanPoint(metres * ratio, 0)
        primitives.append(.line(a, b, .graphite, 2))
        for p in [a, b] { primitives.append(.line(p, p - PlanPoint(0, 5), .graphite, 2)) }
        primitives.append(.label(units.length(metres), (a + b) / 2 - PlanPoint(0, 12), .graphite, font - 1))
    }
}

public struct PlanSheet {
    public let drawing: PlanDrawing
    public let scale: Int
    public let title: String
    public let detail: String
    public let footer: String

    public init(_ room: RoomDocument, units: DisplayUnits) {
        let span = room.planBounds.max - room.planBounds.min
        let size = PlanPoint(760, 462)
        let required = 72 / 0.0254 * max(span.x / (size.x - 130), span.y / (size.y - 130))
        scale = [10, 20, 25, 50, 100, 200, 500, 1000].first { Double($0) >= required } ?? 5000
        drawing = PlanDrawing(room, units: units, size: size, scale: 72 / (0.0254 * Double(scale)))
        title = "\(String(room.name.prefix(38)))  ·  Level \(room.story)  ·  Rev \(room.revision)"
        detail = "1:\(scale) at 100%  ·  \(units.rawValue.capitalized)  ·  Area \(room.area.map(units.area) ?? "unresolved")  ·  Perimeter \(room.perimeter.map(units.length) ?? "unresolved")"
        footer = "* Manual edit   /   Blue window   /   Teal passage or door   /   ? Unresolved   /   100 mm walls assumed   /   Verify on site"
    }

    public func svg() -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var lines = [#"<svg xmlns="http://www.w3.org/2000/svg" width="842pt" height="595pt" viewBox="0 0 842 595">"#,
                     #"<rect width="842" height="595" fill="white"/>"#,
                     ##"<g font-family="Helvetica, sans-serif" fill="#233C45">"##,
                     #"<text x="41" y="35" font-size="18">\#(escape(title))</text>"#,
                     #"<text x="41" y="54" font-size="12">\#(escape(detail))</text>"#,
                     #"<text x="41" y="572" font-size="10">\#(escape(footer))</text>"#,
                     #"<g transform="translate(41 71)">"#]
        for element in drawing.primitives {
            switch element {
            case let .line(a, b, ink, width):
                lines.append(##"<line x1="\##(a.x)" y1="\##(a.y)" x2="\##(b.x)" y2="\##(b.y)" stroke="#\##(ink.rawValue)" stroke-width="\##(width)"/>"##)
            case let .polygon(points, fill, stroke, width):
                let coords = points.map { "\($0.x),\($0.y)" }.joined(separator: " ")
                lines.append(##"<polygon points="\##(coords)" fill="#\##(fill.rawValue)" stroke="#\##(stroke.rawValue)" stroke-width="\##(width)"/>"##)
            case let .label(text, point, ink, font):
                lines.append(##"<text x="\##(point.x)" y="\##(point.y + font * 0.35)" text-anchor="middle" font-size="\##(font)" fill="#\##(ink.rawValue)">\##(escape(text))</text>"##)
            }
        }
        lines.append("</g></g></svg>")
        return lines.joined(separator: "\n")
    }
}
