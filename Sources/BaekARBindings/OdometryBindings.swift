// Camera motion without a marker, as C functions (include/baekar.h).

import BaekARCore
import BaekARVision

private func odometry(_ handle: UnsafeMutableRawPointer) -> VisualOdometry {
    Unmanaged<VisualOdometry>.fromOpaque(handle).takeUnretainedValue()
}

@c(baekar_odometry_create)
public func baekarOdometryCreate() -> UnsafeMutableRawPointer { Unmanaged.passRetained(VisualOdometry()).toOpaque() }

@c(baekar_odometry_destroy)
public func baekarOdometryDestroy(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<VisualOdometry>.fromOpaque(handle).release() }
}

/// 0 while starting, 1 with world_from_camera (3x4, row-major) in `out`, 2 when
/// lost, -1 for bad input.
@c(baekar_odometry_update)
public func baekarOdometryUpdate(_ handle: UnsafeMutableRawPointer, _ gray: UnsafePointer<UInt8>?, _ width: Int32, _ height: Int32,
                                 _ stride: Int32, _ fx: Double, _ fy: Double, _ cx: Double, _ cy: Double,
                                 _ motion: UnsafePointer<Double>?, _ out: UnsafeMutablePointer<Float>) -> Int32 {
    guard let image = GrayImage(copying: gray, width: Int(width), height: Int(height), stride: Int(stride)), fx > 0, fy > 0
    else { return -1 }
    let camera = Intrinsics(fx: fx, fy: fy, cx: cx, cy: cy, width: Int(width), height: Int(height))
    let position = odometry(handle).update(image, camera: camera, motion: motion.flatMap(CameraMotion.init))
    guard let pose = position.pose else { return position.state == .lost ? 2 : 0 }
    for row in 0..<3 {
        for column in 0..<3 { out[4 * row + column] = Float(pose.rotation[3 * row + column]) }
        out[4 * row + 3] = Float(pose.translation[row])
    }
    return 1
}
