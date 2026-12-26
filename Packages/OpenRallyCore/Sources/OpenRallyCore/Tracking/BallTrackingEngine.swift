import CoreGraphics
import Foundation

/// Identifiers for ablatable ball-tracking backends.
public enum BallTrackingBackendID: String, Codable, Sendable, CaseIterable, Hashable {
    case none = "none"
    case classicalMotionColor = "classical-motion-color"
    case wasbCoreML = "wasb-coreml"

    public var displayName: String {
        switch self {
        case .none:
            return "None (Baseline)"
        case .classicalMotionColor:
            return "Classical Motion+Color"
        case .wasbCoreML:
            return "WASB CoreML"
        }
    }
}

/// Normalized 2D image coordinate in `[0, 1]` (origin at top-left, matching video pixel coordinates).
public struct NormalizedPoint: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }

    public init(cgPoint: CGPoint) {
        self.x = Double(cgPoint.x)
        self.y = Double(cgPoint.y)
    }
}

/// Four-corner court Region of Interest in normalized `[0, 1]` coordinates (clockwise order).
public struct CourtROI: Codable, Sendable, Hashable {
    public var topLeft: NormalizedPoint
    public var topRight: NormalizedPoint
    public var bottomRight: NormalizedPoint
    public var bottomLeft: NormalizedPoint

    public init(
        topLeft: NormalizedPoint,
        topRight: NormalizedPoint,
        bottomRight: NormalizedPoint,
        bottomLeft: NormalizedPoint
    ) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    public var corners: [NormalizedPoint] {
        [topLeft, topRight, bottomRight, bottomLeft]
    }

    public static let fullFrame = CourtROI(
        topLeft: NormalizedPoint(x: 0.0, y: 0.0),
        topRight: NormalizedPoint(x: 1.0, y: 0.0),
        bottomRight: NormalizedPoint(x: 1.0, y: 1.0),
        bottomLeft: NormalizedPoint(x: 0.0, y: 1.0)
    )

    /// Reasonable default court trapezoid for a back-fence single-camera perspective.
    public static let defaultFenceCourt = CourtROI(
        topLeft: NormalizedPoint(x: 0.22, y: 0.25),
        topRight: NormalizedPoint(x: 0.78, y: 0.25),
        bottomRight: NormalizedPoint(x: 0.95, y: 0.92),
        bottomLeft: NormalizedPoint(x: 0.05, y: 0.92)
    )

    public var boundingBox: (minX: Double, minY: Double, maxX: Double, maxY: Double) {
        let xs = [topLeft.x, topRight.x, bottomRight.x, bottomLeft.x]
        let ys = [topLeft.y, topRight.y, bottomRight.y, bottomLeft.y]
        return (
            minX: max(0.0, xs.min() ?? 0.0),
            minY: max(0.0, ys.min() ?? 0.0),
            maxX: min(1.0, xs.max() ?? 1.0),
            maxY: min(1.0, ys.max() ?? 1.0)
        )
    }

    /// Ray-casting point-in-polygon test with inclusive boundary tolerance.
    public func contains(_ point: NormalizedPoint) -> Bool {
        contains(x: point.x, y: point.y)
    }

    public func contains(x: Double, y: Double) -> Bool {
        let polygon = corners
        let epsilon = 1e-9

        // Quick bounding-box reject.
        let box = boundingBox
        if x < box.minX - epsilon || x > box.maxX + epsilon || y < box.minY - epsilon || y > box.maxY + epsilon {
            return false
        }

        // Inclusive boundary segment check.
        for i in 0..<polygon.count {
            let a = polygon[i]
            let b = polygon[(i + 1) % polygon.count]
            if Self.pointOnSegment(px: x, py: y, ax: a.x, ay: a.y, bx: b.x, by: b.y, epsilon: epsilon) {
                return true
            }
        }

        // Standard ray-casting test.
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let xi = polygon[i].x
            let yi = polygon[i].y
            let xj = polygon[j].x
            let yj = polygon[j].y

            let intersects = ((yi > y) != (yj > y))
                && (x < (xj - xi) * (y - yi) / (yj - yi) + xi)
            if intersects {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    private static func pointOnSegment(
        px: Double,
        py: Double,
        ax: Double,
        ay: Double,
        bx: Double,
        by: Double,
        epsilon: Double
    ) -> Bool {
        let cross = (py - ay) * (bx - ax) - (px - ax) * (by - ay)
        if abs(cross) > epsilon {
            return false
        }
        let minX = min(ax, bx) - epsilon
        let maxX = max(ax, bx) + epsilon
        let minY = min(ay, by) - epsilon
        let maxY = max(ay, by) + epsilon
        return px >= minX && px <= maxX && py >= minY && py <= maxY
    }
}

/// Supported uncompressed pixel layouts for `TrackingFrameInput`.
public enum FramePixelFormat: String, Codable, Sendable, Hashable {
    case bgra8
    case rgba8
    case rgb8

    public var bytesPerPixel: Int {
        switch self {
        case .bgra8, .rgba8:
            return 4
        case .rgb8:
            return 3
        }
    }
}

/// Platform-neutral video frame container usable across macOS, iOS, and watchOS tests & adapters.
public struct TrackingFrameInput: Sendable {
    public let frameIndex: Int
    public let timestampSeconds: Double
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let pixelFormat: FramePixelFormat
    public let pixelData: Data

    public init(
        frameIndex: Int,
        timestampSeconds: Double,
        width: Int,
        height: Int,
        bytesPerRow: Int? = nil,
        pixelFormat: FramePixelFormat = .bgra8,
        pixelData: Data
    ) {
        self.frameIndex = frameIndex
        self.timestampSeconds = timestampSeconds
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow ?? (width * pixelFormat.bytesPerPixel)
        self.pixelFormat = pixelFormat
        self.pixelData = pixelData
    }

    public init(
        frameIndex: Int,
        timestampSeconds: Double,
        width: Int,
        height: Int,
        bytesPerRow: Int? = nil,
        pixelFormat: FramePixelFormat = .bgra8,
        pixelBytes: [UInt8]
    ) {
        self.init(
            frameIndex: frameIndex,
            timestampSeconds: timestampSeconds,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixelFormat: pixelFormat,
            pixelData: Data(pixelBytes)
        )
    }

    /// Reads `(r, g, b)` components at `(x, y)` or `nil` if out of bounds.
    @inline(__always)
    public func rgb(atX x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard x >= 0, x < width, y >= 0, y < height else {
            return nil
        }
        let bpp = pixelFormat.bytesPerPixel
        let offset = y * bytesPerRow + x * bpp
        guard offset + bpp <= pixelData.count else {
            return nil
        }
        switch pixelFormat {
        case .bgra8:
            return (pixelData[offset + 2], pixelData[offset + 1], pixelData[offset])
        case .rgba8, .rgb8:
            return (pixelData[offset], pixelData[offset + 1], pixelData[offset + 2])
        }
    }
}

/// Result produced by a `BallTrackingEngine` batch run.
public struct TrackingBatchResult: Codable, Sendable, Hashable {
    public let backendID: BallTrackingBackendID
    public let observations: [BallObservation]
    public let framesProcessed: Int
    public let elapsedMilliseconds: Double

    public init(
        backendID: BallTrackingBackendID,
        observations: [BallObservation],
        framesProcessed: Int,
        elapsedMilliseconds: Double
    ) {
        self.backendID = backendID
        self.observations = observations
        self.framesProcessed = framesProcessed
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// Pluggable ball-tracking backend contract designed for on-device execution and ablation.
public protocol BallTrackingEngine: Sendable {
    var backendID: BallTrackingBackendID { get }

    func track(
        frames: [TrackingFrameInput],
        courtROI: CourtROI?
    ) async throws -> TrackingBatchResult
}
