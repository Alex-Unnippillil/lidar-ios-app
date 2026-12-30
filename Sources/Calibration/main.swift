import Foundation
import StudioCore

guard CommandLine.arguments.count == 2 else {
    fatalError("Pass the output path for the 100 mm calibration STL.")
}
try ObjectIO.writeSTL(ObjectIO.calibrationCube, to: URL(fileURLWithPath: CommandLine.arguments[1]))
