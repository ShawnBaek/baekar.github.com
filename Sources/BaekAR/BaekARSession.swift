// The front door of the SDK: images in, marker poses and interaction out.
//
//     import BaekAR
//
//     let session = try BaekARSession(markers: [.init(name: "poster", image: posterGray)])
//     let result = session.update(GrayImage(width: 640, height: 480, pixels: cameraPixels))
//     if let poster = result["poster"] { print(poster.corners, poster.pose) }

@_exported import BaekARCore
@_exported import BaekARInteraction
@_exported import BaekARLanguage
@_exported import BaekARVision

/// A marker found in one frame.
public struct TrackedMarker: Equatable, Sendable {
    public var index: Int
    public var name: String
    /// Pixels, clockwise from the marker image's top left.
    public var corners: Quad
    /// camera_from_marker. The marker is 1 high, its origin is the centre, x
    /// runs right, y down and z into the marker. The camera looks along z.
    public var pose: Pose
    /// Marker width in the same units (its height is 1).
    public var aspect: Double
    /// Not seen in this frame (covered, blurred), but placed by the motion
    /// sensors where it was a moment ago. Good for drawing, not for measuring.
    public var isPredicted: Bool
}

/// Everything known about one frame. All parts belong to the same frame.
public struct FrameResult: Sendable {
    public var frameSequence: UInt64
    public var camera: Intrinsics
    /// Found markers, in the order they were given to the session.
    public var markers: [TrackedMarker]
    public var hand: HandLandmarks?
    /// Where the user points: the pressed mouse or touch, else the gaze, else the index fingertip.
    public var pointer: Point2?
    public var isPressed: Bool
    /// Content on the first marker.
    public var scene: PlaneScene

    public subscript(name: String) -> TrackedMarker? { markers.first { $0.name == name } }
}

/// Tracks markers and lets the user pick and drag content on the first one.
/// Everything runs on the device. Use a session from one thread at a time;
/// `LatestFrameWorker` runs one in the background for live video.
public final class BaekARSession {
    public typealias Marker = MarkerTracker.Marker

    /// Content placed on the first marker.
    public var scene = PlaneScene()

    private let markers: [Marker]
    private let tracker: MarkerTracker
    private var poses: [Pose?]
    private var pinch = PinchGesture()
    private var interaction = DragController()
    private var sequence: UInt64 = 0

    /// Throws when a marker image cannot be tracked; the error says why and
    /// what to use instead.
    public init(markers: [Marker]) throws(MarkerTrackerError) {
        self.markers = markers
        tracker = try MarkerTracker(markers: markers)
        poses = markers.map { _ in nil }
    }

    /// - Parameters:
    ///   - camera: intrinsics of `gray`; without them a typical camera is assumed,
    ///     which gives right outlines and roughly right distances.
    ///   - motion: what the motion sensors say about the camera, from
    ///     `OrientationHistory`. Keeps markers through fast turns, motion blur
    ///     and short occlusion. Needs the right `camera`.
    ///   - hand: joints from a hand detector, in pixels of `gray`. A pinch drags.
    ///   - gaze: where the user looks, for example from `HeadPointer`. A pinch
    ///     then drags what is looked at, wherever the hand is.
    ///   - press: position of a mouse button or finger that is held down.
    public func update(_ gray: GrayImage, camera: Intrinsics? = nil, motion: CameraMotion? = nil,
                       hand: HandLandmarks? = nil, gaze: Point2? = nil, press: Point2? = nil) -> FrameResult {
        sequence += 1
        let camera = camera ?? .typical(width: gray.width, height: gray.height)
        var found: [TrackedMarker] = []
        for (i, o) in tracker.process(gray: gray, sequence: sequence, camera: camera, motion: motion).enumerated() {
            let image = markers[i].image
            poses[i] = o.found ? PlanarPoseEstimator.marker(width: image.width, height: image.height, corners: o.corners,
                                                   intrinsics: camera, previous: poses[i]) : nil
            guard let pose = poses[i] else { continue }
            found.append(TrackedMarker(index: i, name: o.name, corners: o.corners, pose: pose,
                                       aspect: Double(image.width - 1) / Double(image.height - 1),
                                       isPredicted: o.mode == .predicted))
        }

        let pinching = pinch.update(hand)
        let pointer = press ?? gaze ?? hand?.joints[.indexTip].flatMap { $0.confidence >= pinch.minimumConfidence ? $0.position : nil }
        let ray = pointer.map { p -> Vec3 in
            let n = camera.normalized(p)
            return Vec3(n.x, n.y, 1)
        }
        let isPressed = press != nil || pinching
        interaction.update(scene: &scene, isDown: isPressed, ray: ray, cameraFromMarker: poses[0])
        return FrameResult(frameSequence: sequence, camera: camera, markers: found, hand: hand, pointer: pointer,
                             isPressed: isPressed, scene: scene)
    }
}

extension Intrinsics {
    /// A camera with a horizontal field of view of 58 degrees and no lens distortion.
    public static func typical(width: Int, height: Int) -> Intrinsics {
        let f = 0.9 * Double(max(width, height))
        return Intrinsics(fx: f, fy: f, cx: Double(width - 1) / 2, cy: Double(height - 1) / 2, width: width, height: height)
    }
}
