import BaekARCore

/// A turn, a shift and a change of size: p -> s * R * p + t. It relates worlds
/// whose units differ, as those of odometry do.
struct Similarity: Sendable {
    var s = 1.0
    var r = Mat3.identity
    var t = Vec3.zero

    func apply(_ p: Vec3) -> Vec3 { r * p * s + t }
    var inverse: Similarity {
        let back = r.transpose
        return Similarity(s: 1 / s, r: back, t: -(back * t) * (1 / s))
    }
    static func * (a: Similarity, b: Similarity) -> Similarity { Similarity(s: a.s * b.s, r: a.r * b.r, t: a.apply(b.t)) }

    /// A camera seen from the world this leads to. Its distances grow with it.
    func apply(_ view: CameraView) -> CameraView {
        let turned = view.r * r.transpose
        return CameraView(r: turned, t: view.t * s - turned * t)
    }

    /// world_from_camera, with camera distances `scale` times too small.
    init(_ view: CameraView, scale: Double = 1) { self.init(s: scale, r: view.r.transpose, t: view.center) }
    init(s: Double = 1, r: Mat3 = .identity, t: Vec3 = .zero) {
        self.s = s
        self.r = r
        self.t = t
    }

    /// Part of the way from here to `other`.
    func mixed(with other: Similarity, _ amount: Double) -> Similarity {
        Similarity(s: s * pow(other.s / s, amount), r: r * Mat3(rotationVector: (r.transpose * other.r).rotationVector * amount),
                   t: t + (other.t - t) * amount)
    }
}
