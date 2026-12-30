import Foundation

/// All geometry is in metres. Project space is right-handed, gravity up +Y.
public struct TriangleMesh: Codable, Sendable, Equatable {
    public var positions: [SIMD3<Float>]
    public var indices: [UInt32]
    public init(positions: [SIMD3<Float>], indices: [UInt32]) {
        self.positions = positions
        self.indices = indices
    }
}

public enum DisplayUnits: String, Codable, Sendable, CaseIterable {
    case metric, imperial

    public func length(_ metres: Double) -> String {
        guard metres.isFinite else { return "—" }
        if self == .imperial {
            let inches = (abs(metres) / 0.0254 * 100).rounded() / 100
            let feet = floor(inches / 12)
            let sign = metres < 0 ? "−" : ""
            let remainder = inches - feet * 12
            let prefix = feet > 0 ? String(format: "%.0f′ ", feet) : ""
            return sign + prefix + String(format: "%.2f″", remainder)
        }
        return abs(metres) < 1 ? String(format: "%.1f mm", metres * 1000)
            : String(format: "%.3f m", metres)
    }

    public func area(_ squareMetres: Double) -> String {
        guard squareMetres.isFinite else { return "—" }
        return self == .imperial ? String(format: "%.2f ft²", squareMetres / (0.3048 * 0.3048))
            : String(format: "%.2f m²", squareMetres)
    }
}

/// (x,z) in project coordinates. Positive z is down the plan.
public typealias PlanPoint = SIMD2<Double>

public struct Wall: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var start, end: PlanPoint
    public var height: Double
    public var confidence: String
    public var edited: Bool

    public init(id: UUID = UUID(), start: PlanPoint, end: PlanPoint, height: Double,
                confidence: String = "unknown", edited: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.height = height
        self.confidence = confidence
        self.edited = edited
    }
}

public enum OpeningKind: String, Codable, Sendable, CaseIterable {
    case door, window, passage
}

public struct Opening: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: OpeningKind
    public var wallID: UUID?
    public var center: PlanPoint
    public var width, height, sill: Double
    public var confidence: String

    public init(id: UUID = UUID(), kind: OpeningKind, wallID: UUID? = nil, center: PlanPoint,
                width: Double, height: Double, sill: Double, confidence: String = "unknown") {
        self.id = id
        self.kind = kind
        self.wallID = wallID
        self.center = center
        self.width = width
        self.height = height
        self.sill = sill
        self.confidence = confidence
    }
}

public struct FurnitureAsset: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var file: String?
    public var dimensions: SIMD3<Double>
    public var license: String
    public var verified: Bool

    public init(id: String, name: String, file: String? = nil, dimensions: SIMD3<Double>,
                license: String, verified: Bool = false) {
        self.id = id
        self.name = name
        self.file = file
        self.dimensions = dimensions
        self.license = license
        self.verified = verified
    }
}

public struct Placement: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var asset: FurnitureAsset
    public var center: PlanPoint
    /// Right-handed radians about +Y. The contact plane is the story elevation.
    public var yaw: Double
    public var scale: Double

    public init(id: UUID = UUID(), asset: FurnitureAsset, center: PlanPoint,
                yaw: Double = 0, scale: Double = 1) {
        self.id = id
        self.asset = asset
        self.center = center
        self.yaw = yaw
        self.scale = scale
    }
}

public struct Measurement: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var start, end: PlanPoint
    public var reference: Double?
    public var date: Date
    public var revision: Int

    public init(id: UUID = UUID(), start: PlanPoint, end: PlanPoint, reference: Double? = nil,
                date: Date = Date(), revision: Int) {
        self.id = id
        self.start = start
        self.end = end
        self.reference = reference
        self.date = date
        self.revision = revision
    }
}

public struct RoomDocument: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var story: Int
    public var elevation: Double
    public var walls: [Wall]
    public var openings: [Opening]
    public var floor: [PlanPoint]
    public var placements: [Placement]
    public var revision: Int
    public var history: [String]
    public var measurements: [Measurement]

    public init(id: UUID = UUID(), name: String = "Room", story: Int = 0, elevation: Double = 0,
                walls: [Wall], openings: [Opening] = [], floor: [PlanPoint] = [],
                placements: [Placement] = [], revision: Int = 0, history: [String] = [],
                measurements: [Measurement] = []) {
        self.id = id
        self.name = name
        self.story = story
        self.elevation = elevation
        self.walls = walls
        self.openings = openings
        self.floor = floor
        self.placements = placements
        self.revision = revision
        self.history = history
        self.measurements = measurements
    }
}
