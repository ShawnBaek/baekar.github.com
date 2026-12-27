
/// Corners of a marker, clockwise from the marker image's top-left corner.
public struct Quad: Equatable, Sendable {
    public var topLeft: Point2
    public var topRight: Point2
    public var bottomRight: Point2
    public var bottomLeft: Point2

    public init(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2) {
        topLeft = a
        topRight = b
        bottomRight = c
        bottomLeft = d
    }

    /// The outline of a `width` x `height` image, at pixel centres.
    public init(imageWidth width: Int, height: Int) {
        let w = Double(width - 1), h = Double(height - 1)
        self.init(Point2(0, 0), Point2(w, 0), Point2(w, h), Point2(0, h))
    }

    public var points: [Point2] { [topLeft, topRight, bottomRight, bottomLeft] }

    public func map(_ f: (Point2) -> Point2) -> Quad {
        Quad(f(topLeft), f(topRight), f(bottomRight), f(bottomLeft))
    }

    /// Mean distance between corresponding corners.
    public func meanDistance(to other: Quad) -> Double {
        zip(points, other.points).reduce(0) { $0 + $1.0.distance(to: $1.1) } / 4
    }

    /// Positive for corners in clockwise order on screen (y down).
    public var signedArea: Double {
        let p = points
        return (0..<4).reduce(0) { $0 + p[$1].x * p[($1 + 1) % 4].y - p[($1 + 1) % 4].x * p[$1].y } / 2
    }

    public var isConvex: Bool {
        let p = points
        var positive = 0
        for i in 0..<4 {
            let a = p[(i + 1) % 4] - p[i], b = p[(i + 2) % 4] - p[(i + 1) % 4]
            if a.x * b.y - a.y * b.x > 0 { positive += 1 }
        }
        return positive == 0 || positive == 4
    }
}

/// One camera image and what else the source knows about it.
public struct Frame: Sendable {
    public var image: RGBImage
    /// Strictly increasing per source, from 1.
    public var sequence: UInt64
    public var timestamp: Double
    public var intrinsics: Intrinsics?
    /// From motion sensors, if known.
    public var motion: CameraMotion?
    /// Accelerometer readings since the previous frame, if known.
    public var accelerations: [AccelerationReading]
    /// world_from_camera ground truth, if known.
    public var referencePose: Pose?
    /// Ground-truth marker outlines, for synthetic scenes.
    public var referenceMarkers: [Quad]

    public init(image: RGBImage, sequence: UInt64, timestamp: Double, intrinsics: Intrinsics? = nil,
                motion: CameraMotion? = nil, accelerations: [AccelerationReading] = [], referencePose: Pose? = nil, referenceMarkers: [Quad] = []) {
        self.image = image
        self.sequence = sequence
        self.timestamp = timestamp
        self.intrinsics = intrinsics
        self.motion = motion
        self.accelerations = accelerations
        self.referencePose = referencePose
        self.referenceMarkers = referenceMarkers
    }
}

/// One marker in one frame.
public struct MarkerObservation: Equatable, Sendable {
    public enum Mode: Sendable {
        case lost
        /// Found by its features.
        case detected
        /// Followed from the previous frame.
        case tracked
        /// Not seen, but known a moment ago: placed by the motion sensors.
        case predicted
    }
    public var markerIndex: Int
    public var name: String
    public var mode: Mode
    /// Marker image pixels to frame pixels.
    public var homography: Mat3
    public var corners: Quad
    public var inliers: Int
    public var frameSequence: UInt64
    public var found: Bool { mode != .lost }

    public init(markerIndex: Int, name: String, mode: Mode = .lost, homography: Mat3 = .identity,
                corners: Quad = Quad(Point2(0, 0), Point2(0, 0), Point2(0, 0), Point2(0, 0)),
                inliers: Int = 0, frameSequence: UInt64 = 0) {
        self.markerIndex = markerIndex
        self.name = name
        self.mode = mode
        self.homography = homography
        self.corners = corners
        self.inliers = inliers
        self.frameSequence = frameSequence
    }
}

/// Anything that finds markers in a stream of frames.
public protocol MarkerTracking: AnyObject {
    var name: String { get }
    func process(_ frame: Frame) -> [MarkerObservation]
}

/// A stream of frames: camera, replay or synthetic.
public protocol FrameSource: AnyObject {
    var name: String { get }
    /// nil when the stream has ended.
    func next() throws -> Frame?
}
