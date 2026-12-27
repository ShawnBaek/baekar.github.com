import BaekARCore

/// Camera pose from a flat target, by decomposing its homography and
/// minimizing the reprojection error.
///
/// A small or distant plane has two poses that look nearly the same (it can
/// lean toward or away from the camera). Both are refined, and the one that
/// fits better wins; when they fit about equally well, the one closer to
/// `previous` wins, so the pose does not flip from frame to frame.
public enum PlanarPoseEstimator {
    public struct Solution: Sendable {
        /// camera_from_target.
        public var pose: Pose
        /// RMS reprojection error in pixels.
        public var rmsError: Double
    }

    /// - Parameters:
    ///   - target: points on the plane z = 0, in target units.
    ///   - image: where they appear, in pixels.
    public static func solve(target: [Point2], image: [Point2], intrinsics k: Intrinsics,
                             previous: Pose? = nil) -> Solution? {
        guard target.count >= 4, target.count == image.count else { return nil }
        let rays = image.map { k.normalized($0) }
        let everything = Array(target.indices)
        let start: Mat3?
        if target.count == 4 {
            start = Homography.exact(target, rays)
        } else {
            start = Homography.fit(from: target, to: rays, threshold: 0.05)?.homography
        }
        guard let start else { return nil }
        let h = Homography.refine(start, target, rays, indices: everything)
        guard let first = decompose(h) else { return nil }

        // The other pose: the plane mirrored about the line of sight.
        let sight = first.t.normalized
        let normal = first.r.columns.2
        let mirrored = sight * (2 * sight.dot(normal)) - normal
        let axis = normal.cross(mirrored), sine = axis.length, cosine = normal.dot(mirrored)
        var candidates = [first]
        if sine > 1e-6 {
            candidates.append(Pose(Mat3(rotationVector: axis * (atan2(sine, cosine) / sine)) * first.r, first.t))
        }
        if let previous { candidates.append(previous) }

        let focal = (k.fx + k.fy) / 2
        let solutions = candidates.map { refine($0, target, rays) }
            .filter { $0.pose.t.z > 0 && $0.rmsError.isFinite }
            .map { Solution(pose: $0.pose, rmsError: $0.rmsError * focal) }
        guard let best = solutions.min(by: { $0.rmsError < $1.rmsError }) else { return nil }
        guard let previous else { return best }
        return solutions.filter { $0.rmsError <= best.rmsError * 1.5 + 0.15 }.min {
            angle($0.pose, previous) < angle($1.pose, previous)
        }
    }

    /// camera_from_marker for a marker image seen at `corners`. Marker units:
    /// height 1, origin at the centre, x right, y down, z into the marker.
    public static func marker(width: Int, height: Int, corners: Quad, intrinsics: Intrinsics, previous: Pose? = nil) -> Pose? {
        let w = Double(width - 1) / Double(height - 1) / 2
        return solve(target: [Point2(-w, -0.5), Point2(w, -0.5), Point2(w, 0.5), Point2(-w, 0.5)],
                     image: corners.points, intrinsics: intrinsics, previous: previous)?.pose
    }

    private static func angle(_ a: Pose, _ b: Pose) -> Double { (a.r.transpose * b.r).rotationAngleDegrees }

    private static func decompose(_ h: Mat3) -> Pose? {
        var (a, b, t) = h.columns
        let scale = 2 / (a.length + b.length)
        guard scale.isFinite else { return nil }
        a = a * scale
        b = b * scale
        t = t * scale
        if t.z < 0 { a = -a; b = -b; t = -t }
        // Nearest orthonormal pair, treating both axes alike.
        let sum = (a + b).normalized
        let difference = a - b
        let across = (difference - sum * difference.dot(sum)).normalized
        guard sum.length > 0.5, across.length > 0.5 else { return nil }
        let s = 0.5.squareRoot(), x = (sum + across) * s, y = (sum - across) * s
        return Pose(Mat3(columns: x, y, x.cross(y)), t)
    }

    /// Levenberg-Marquardt on the reprojection error in normalized image
    /// coordinates.
    private static func refine(_ start: Pose, _ target: [Point2], _ rays: [Point2]) -> Solution {
        var r = start.r, t = start.t
        func cost(_ r: Mat3, _ t: Vec3) -> Double {
            var sum = 0.0
            for i in target.indices {
                let p = r * Vec3(target[i].x, target[i].y, 0) + t
                guard p.z > 1e-9 else { return .infinity }
                let dx = p.x / p.z - rays[i].x, dy = p.y / p.z - rays[i].y
                sum += dx * dx + dy * dy
            }
            return sum
        }
        var current = cost(r, t), damping = 1e-4
        guard current.isFinite else { return Solution(pose: start, rmsError: .infinity) }
        for _ in 0..<30 {
            var ata = [Double](repeating: 0, count: 36), atb = [Double](repeating: 0, count: 6)
            for i in target.indices {
                let q = r * Vec3(target[i].x, target[i].y, 0), p = q + t, z = 1 / p.z
                let u = p.x * z, v = p.y * z
                // Rotation about the target origin, then translation.
                let jx = [-u * z * q.y, z * q.z + u * z * q.x, -z * q.y, z, 0, -u * z]
                let jy = [-z * q.z - v * z * q.y, v * z * q.x, z * q.x, 0, z, -v * z]
                let ex = rays[i].x - u, ey = rays[i].y - v
                for a in 0..<6 {
                    for b in 0..<6 { ata[a * 6 + b] += jx[a] * jx[b] + jy[a] * jy[b] }
                    atb[a] += jx[a] * ex + jy[a] * ey
                }
            }
            var improved = false
            for _ in 0..<6 {
                var damped = ata
                for i in 0..<6 { damped[i * 7] *= 1 + damping }
                if let s = solveLinearSystem(damped, atb) {
                    let nr = Mat3(rotationVector: Vec3(s[0], s[1], s[2])) * r, nt = t + Vec3(s[3], s[4], s[5])
                    let next = cost(nr, nt)
                    if next < current {
                        improved = current - next > 1e-12 * current
                        r = nr
                        t = nt
                        current = next
                        damping = max(1e-9, damping * 0.1)
                        break
                    }
                }
                damping *= 10
            }
            if !improved { break }
        }
        // Remove rounding drift from the accumulated rotation.
        let (a, b, _) = r.columns, x = a.normalized, y = (b - x * b.dot(x)).normalized
        return Solution(pose: Pose(Mat3(columns: x, y, x.cross(y)), t),
                        rmsError: (current / Double(target.count)).squareRoot())
    }
}

extension Intrinsics {
    /// Pixel to normalized image coordinates, undoing the lens distortion.
    public func normalized(_ p: Point2) -> Point2 {
        let x0 = (p.x - cx) / fx, y0 = (p.y - cy) / fy
        guard distortion.contains(where: { $0 != 0 }) else { return Point2(x0, y0) }
        var x = x0, y = y0
        for _ in 0..<20 {
            let (radial, tx, ty) = lens(x, y)
            x = (x0 - tx) / radial
            y = (y0 - ty) / radial
        }
        return Point2(x, y)
    }

    /// Camera-space point to pixels, with lens distortion.
    public func project(_ p: Vec3) -> Point2 {
        let x = p.x / p.z, y = p.y / p.z
        let (radial, tx, ty) = lens(x, y)
        return Point2(fx * (x * radial + tx) + cx, fy * (y * radial + ty) + cy)
    }

    private func lens(_ x: Double, _ y: Double) -> (Double, Double, Double) {
        func k(_ i: Int) -> Double { i < distortion.count ? distortion[i] : 0 }
        let r2 = x * x + y * y
        return (1 + r2 * (k(0) + r2 * (k(1) + r2 * k(4))),
                2 * k(2) * x * y + k(3) * (r2 + 2 * x * x),
                k(2) * (r2 + 2 * y * y) + 2 * k(3) * x * y)
    }
}
