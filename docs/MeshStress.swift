// Standalone synthetic exercise for the release build of StudioCore. See VALIDATION.md.
import Foundation
import StudioCore

let width = 500, depth = 300
var grid = TriangleMesh(positions: [], indices: [])
for z in 0...depth {
    for x in 0...width {
        grid.positions.append([Float(x) / 1000, 0, Float(z) / 1000])
        if x < width && z < depth {
            let a = UInt32(z * (width + 1) + x), b = a + UInt32(width + 1)
            grid.indices += [a, b, a + 1, a + 1, b, b + 1]
        }
    }
}
let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stl")
defer { try? FileManager.default.removeItem(at: file) }
let start = Date()
let report = try MeshValidationReport(mesh: grid)
let checked = Date()
precondition(report.boundaryEdges == 1600 && report.components == 1 && !report.passesScreen)
try ObjectIO.writeSTL(grid, to: file)
let written = Date()
let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
precondition(bytes == 15_000_084)
let reloaded = try ObjectIO.readSTL(file)
let finished = Date()
precondition(reloaded.indices.count == 900_000 && reloaded.positions.count == grid.positions.count)
print("300k faces • open grid • intersection search completed", report.intersectionTestComplete)
print("Inspection, write, read in seconds", checked.timeIntervalSince(start),
      written.timeIntervalSince(checked), finished.timeIntervalSince(written))
#if os(Linux)
let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
print(status.split(separator: "\n").first(where: { $0.hasPrefix("VmHWM:") }) ?? "Unknown peak")
#endif
