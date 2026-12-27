// Real sizes for odometry, as C functions (include/baekar.h).

import BaekARCore
import BaekARVision

private final class ScaleObject {
    var estimator = ScaleEstimator()
}

private func scale(_ handle: UnsafeMutableRawPointer) -> ScaleObject {
    Unmanaged<ScaleObject>.fromOpaque(handle).takeUnretainedValue()
}

@c(baekar_scale_create)
public func baekarScaleCreate() -> UnsafeMutableRawPointer { Unmanaged.passRetained(ScaleObject()).toOpaque() }

@c(baekar_scale_destroy)
public func baekarScaleDestroy(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<ScaleObject>.fromOpaque(handle).release() }
}

@c(baekar_scale_add)
public func baekarScaleAdd(_ handle: UnsafeMutableRawPointer, _ time: Double, _ x: Double, _ y: Double, _ z: Double) {
    scale(handle).estimator.add(acceleration: Vec3(x, y, z), at: time)
}

/// 1 with metres per unit, its relative error and the down direction in `out`,
/// 0 when the scale is not known.
@c(baekar_scale_update)
public func baekarScaleUpdate(_ handle: UnsafeMutableRawPointer, _ time: Double, _ worldFromCamera: UnsafePointer<Float>?,
                              _ out: UnsafeMutablePointer<Double>) -> Int32 {
    let object = scale(handle)
    var pose: Pose?
    if let m = worldFromCamera {
        func row(_ i: Int) -> Vec3 { Vec3(Double(m[4 * i]), Double(m[4 * i + 1]), Double(m[4 * i + 2])) }
        // Floats are not quite a rotation.
        let a = row(0).normalized, b = (row(1) - a * row(1).dot(a)).normalized
        pose = Pose(Mat3(rows: a, b, a.cross(b)), Vec3(Double(m[3]), Double(m[7]), Double(m[11])))
    }
    object.estimator.update(pose, at: time)
    guard let estimate = object.estimator.estimate else { return 0 }
    out[0] = estimate.metresPerUnit
    out[1] = estimate.uncertainty
    out[2] = estimate.down.x
    out[3] = estimate.down.y
    out[4] = estimate.down.z
    return 1
}
