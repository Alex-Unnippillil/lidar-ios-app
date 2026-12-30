import SwiftUI
import StudioCore

struct Sketch: View {
    let lines: [PlanPoint]
    let room: Bool
    var body: some View {
        Canvas { context, size in
            guard let first = lines.first else { return }
            var lo = first, hi = first
            for q in lines {
                lo = .init(min(lo.x,q.x), min(lo.y,q.y))
                hi = .init(max(hi.x,q.x), max(hi.y,q.y))
            }
            let mid = (hi + lo) / 2
            let ratio = 0.74 * min(Double(size.width) / max(hi.x - lo.x, 1e-9),
                                   Double(size.height) / max(hi.y - lo.y, 1e-9))
            var path = Path()
            for (i, q) in lines.enumerated() {
                let xy = (q - mid) * ratio
                let p = CGPoint(x: size.width / 2 + xy.x, y: size.height / 2 + xy.y)
                if i.isMultiple(of: 2) { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.stroke(path, with: .color(room ? .mint : .cyan), lineWidth: room ? 2.4 : 0.65)
        }
        .background(Color(red: 0.04, green: 0.15, blue: 0.2), in: RoundedRectangle(cornerRadius: 13))
        .accessibilityHidden(true)
    }
}

/// Isometric cutaway for the capture action, separate from previews of actual projects.
struct Blueprint: View {
    var body: some View {
        Canvas { g, size in
            let s = min(size.width / 138, size.height / 116)
            func point(_ x: CGFloat, _ z: CGFloat, _ h: CGFloat) -> CGPoint {
                CGPoint(x: size.width / 2 + (x - z) * 0.9 * s,
                        y: size.height / 2 + ((x + z) * 0.44 - h - 10) * s)
            }
            func polygon(_ p: [CGPoint], _ opacity: Double, _ line: CGFloat = 0.8) {
                var path = Path()
                path.addLines(p)
                if p.count > 2 {
                    path.closeSubpath()
                    g.fill(path, with: .color(.mint.opacity(opacity)))
                }
                g.stroke(path, with: .color(.mint.opacity(line < 0.5 ? 0.42 : 0.96)), lineWidth: line)
            }
            func box(_ x: CGFloat, _ z: CGFloat, _ w: CGFloat, _ d: CGFloat, _ h: CGFloat, base: CGFloat = 0) {
                let y = base + h
                polygon([point(x,z+d,base),point(x+w,z+d,base),point(x+w,z+d,y),point(x,z+d,y)], 0.15)
                polygon([point(x+w,z,base),point(x+w,z+d,base),point(x+w,z+d,y),point(x+w,z,y)], 0.3)
                polygon([point(x,z,y),point(x+w,z,y),point(x+w,z+d,y),point(x,z+d,y)], 0.45)
            }
            box(0,0,72,72,2)
            for i in stride(from: CGFloat(8), to: 72, by: 8) {
                polygon([point(i,0,2),point(i,72,2)],0,0.35)
                polygon([point(0,i,2),point(72,i,2)],0,0.35)
            }
            box(0,0,2,72,40)
            box(2,0,70,2,12)
            box(2,0,15,2,28,base:12)
            box(49,0,23,2,28,base:12)
            box(17,0,32,2,6,base:34)
            box(32,0,2,2,22,base:12)
            box(7,17,17,38,6,base:2)
            box(7,17,4,38,10,base:8)
            for z in [CGFloat(20),36] { box(11,z,14,15,3,base:8) }
            for z in [CGFloat(17),52] { box(11,z,14,3,6,base:8) }
            box(36,27,15,22,7,base:2)
            for j in 0..<9 {
                for i in 0..<13 where (i+j) % 3 != 0 {
                    let p = point(CGFloat(i*5), 1, CGFloat(j*4 + 12))
                    g.fill(Path(ellipseIn: CGRect(x: p.x, y: p.y, width: 1.4, height: 1.4)),
                           with: .color(.white.opacity(0.65)))
                }
            }
        }.accessibilityHidden(true)
    }
}
