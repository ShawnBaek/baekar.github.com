// The engine as a small set of C functions, described in include/baekar.h.
// Android's JNI entry points (JNI.swift) are built on the same type.

import BaekARCore
import BaekARVision

/// Values written per marker: found (0, 1, or 2 when only placed by motion
/// sensors), the four corners in pixels
/// (x, y, clockwise from the marker's top left), then camera_from_marker as a
/// 3x4 row-major matrix. Marker units: marker height 1, origin at its centre,
/// x right, y down, z into the marker.
let valuesPerMarker = 1 + 8 + 12

/// One tracker and its markers. Not thread-safe: use from one thread at a time.
final class NativeEngine {
    private var markers: [MarkerTracker.Marker] = []
    private var tracker: MarkerTracker?
    private var poses: [Pose?] = []
    private var sequence: UInt64 = 0

    var count: Int { markers.count }

    func add(_ image: GrayImage) {
        markers.append(.init(name: "\(markers.count)", image: image))
        poses.append(nil)
        tracker = nil
    }

    /// nil on success, otherwise why these markers cannot be tracked.
    func start() -> MarkerTrackerError? {
        do throws(MarkerTrackerError) {
            tracker = try MarkerTracker(markers: markers)
            return nil
        } catch {
            return error
        }
    }

    /// The number of markers found, or nil before `start`.
    func process(_ gray: GrayImage, _ camera: Intrinsics, _ motion: CameraMotion?, out: UnsafeMutablePointer<Float>) -> Int? {
        guard let tracker else { return nil }
        sequence += 1
        var found = 0
        for (i, o) in tracker.process(gray: gray, sequence: sequence, camera: camera, motion: motion).enumerated() {
            let values = out + i * valuesPerMarker
            for k in 0..<valuesPerMarker { values[k] = 0 }
            let image = markers[i].image
            poses[i] = o.found ? PlanarPoseEstimator.marker(width: image.width, height: image.height, corners: o.corners,
                                                   intrinsics: camera, previous: poses[i]) : nil
            guard let pose = poses[i] else { continue }
            found += 1
            values[0] = o.mode == .predicted ? 2 : 1
            for (k, p) in o.corners.points.enumerated() {
                values[1 + 2 * k] = Float(p.x)
                values[2 + 2 * k] = Float(p.y)
            }
            for row in 0..<3 {
                for column in 0..<3 { values[9 + 4 * row + column] = Float(pose.rotation[3 * row + column]) }
                values[12 + 4 * row] = Float(pose.translation[row])
            }
        }
        return found
    }
}

extension GrayImage {
    /// Copies rows that may have padding between them. nil for a bad layout.
    init?(copying base: UnsafePointer<UInt8>?, width: Int, height: Int, stride: Int) {
        guard let base, width > 0, height > 0, width <= 16384, height <= 16384, stride >= width else { return nil }
        self.init(width: width, height: height, pixels: [UInt8](unsafeUninitializedCapacity: width * height) { out, count in
            for y in 0..<height { (out.baseAddress! + y * width).initialize(from: base + y * stride, count: width) }
            count = width * height
        })
    }
}

extension CameraMotion {
    /// From world_from_camera (3x3, row-major) and the turn during the exposure.
    /// nil unless the matrix is a rotation.
    init?(_ v: UnsafePointer<Double>) {
        let r = Mat3((0..<9).map { v[$0] }), turn = Vec3(v[9], v[10], v[11]), e = r * r.transpose
        guard abs(e.trace - 3) < 0.01, abs(r.determinant - 1) < 0.01, turn.length < 1 else { return nil }
        self.init(orientation: r, turnDuringExposure: turn)
    }
}

private func engine(_ handle: UnsafeMutableRawPointer) -> NativeEngine {
    Unmanaged<NativeEngine>.fromOpaque(handle).takeUnretainedValue()
}

@c(baekar_create)
public func baekarCreate() -> UnsafeMutableRawPointer { Unmanaged.passRetained(NativeEngine()).toOpaque() }

@c(baekar_destroy)
public func baekarDestroy(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<NativeEngine>.fromOpaque(handle).release() }
}

@c(baekar_add_marker)
public func baekarAddMarker(_ handle: UnsafeMutableRawPointer, _ gray: UnsafePointer<UInt8>?, _ width: Int32,
                            _ height: Int32, _ stride: Int32) -> Int32 {
    guard let image = GrayImage(copying: gray, width: Int(width), height: Int(height), stride: Int(stride)) else { return -1 }
    engine(handle).add(image)
    return Int32(engine(handle).count - 1)
}

@c(baekar_start)
public func baekarStart(_ handle: UnsafeMutableRawPointer) -> Int32 { status(engine(handle).start()) }

func status(_ error: MarkerTrackerError?) -> Int32 {
    switch error {
    case nil: 0
    case .noMarkers: 1
    case .tooFewFeatures: 2
    case .ambiguous: 3
    }
}

@c(baekar_process)
public func baekarProcess(_ handle: UnsafeMutableRawPointer, _ gray: UnsafePointer<UInt8>?, _ width: Int32, _ height: Int32,
                          _ stride: Int32, _ fx: Double, _ fy: Double, _ cx: Double, _ cy: Double,
                          _ motion: UnsafePointer<Double>?, _ out: UnsafeMutablePointer<Float>) -> Int32 {
    guard let image = GrayImage(copying: gray, width: Int(width), height: Int(height), stride: Int(stride)), fx > 0, fy > 0
    else { return -1 }
    let camera = Intrinsics(fx: fx, fy: fy, cx: cx, cy: cy, width: Int(width), height: Int(height))
    return Int32(engine(handle).process(image, camera, motion.flatMap(CameraMotion.init), out: out) ?? -1)
}
