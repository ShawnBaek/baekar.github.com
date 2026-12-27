import BaekARCore

/// A camera position: camera_from_world as plain values, which is quicker to
/// compute with than `Pose`.
struct CameraView: Sendable {
    var r = Mat3.identity
    var t = Vec3.zero

    func apply(_ p: Vec3) -> Vec3 { r * p + t }
    var center: Vec3 { -(r.transpose * t) }
    /// world_from_camera.
    var pose: Pose { Pose(r.transpose, center) }
}

/// How a camera moved between two pictures of an unknown scene, from the
/// directions in which the same points were seen. The length of the movement
/// cannot be known; it comes back as 1.
enum RelativePoseEstimator {
    struct Solution {
        /// second_from_first, with a translation of length 1.
        var motion: CameraView
        var inliers: [Int]
    }

    /// RANSAC, then least squares on the inliers. Several different movements can
    /// explain two pictures, above all of a flat wall; all that fit about equally
    /// well are returned, the best first. Another picture tells them apart.
    ///
    /// - Parameters:
    ///   - a: normalized image coordinates in the first picture.
    ///   - b: the same points in the second picture.
    ///   - rotation: second_from_first from motion sensors, if known.
    ///   - threshold: distance from the epipolar line, in normalized coordinates.
    static func solve(_ a: [Point2], _ b: [Point2], rotation: Mat3?, threshold: Double, iterations: Int = 200) -> [Solution] {
        let n = a.count
        guard n >= 8, b.count == n else { return [] }
        let first = a.map { Vec3($0.x, $0.y, 1) }, second = b.map { Vec3($0.x, $0.y, 1) }
        let start = rotation ?? turn(first, second)
        var random = SplitMix64(seed: 5)
        var pool: [(motion: CameraView, score: Double)] = []
        func score(_ m: CameraView) -> Double {
            var sum = 0.0
            for i in 0..<n {
                let e = abs(distance(m, first[i], second[i])) / threshold
                if e < 1 { sum += 1 - e * e }
            }
            return sum
        }
        for _ in 0..<iterations {
            var sample: [Int] = []
            while sample.count < 5 {
                let i = random.below(n)
                if !sample.contains(i) { sample.append(i) }
            }
            // With the rotation known, two points give the direction; five
            // points then correct both.
            func normal(_ i: Int) -> Vec3 { (start * first[i]).cross(second[i]) }
            let t = normal(sample[0]).cross(normal(sample[1]))
            guard t.length > 1e-12 else { continue }
            var candidate = CameraView(r: start, t: t.normalized)
            if rotation == nil {
                guard let better = refine(candidate, first, second, sample, width: nil, steps: 6) else { continue }
                candidate = better
            }
            let s = score(candidate)
            if let k = pool.firstIndex(where: { alike($0.motion, candidate) }) {
                if s > pool[k].score { pool[k] = (candidate, s) }
            } else {
                pool.append((candidate, s))
            }
        }
        pool.sort { $0.score > $1.score }
        var out: [Solution] = []
        for start in pool.prefix(8) where start.score * 2 > pool[0].score {
            guard let s = finish(start.motion, a, b, first, second, threshold), !out.contains(where: { alike($0.motion, s.motion) }) else { continue }
            out.append(s)
        }
        out.sort { $0.inliers.count > $1.inliers.count }
        return out.filter { $0.inliers.count * 10 >= out[0].inliers.count * 8 }
    }

    /// The same movement up to its sign, within a few degrees.
    private static func alike(_ a: CameraView, _ b: CameraView) -> Bool {
        abs(a.t.dot(b.t)) > 0.99 && (a.r.transpose * b.r).rotationAngleDegrees < 1.5
    }

    private static func finish(_ start: CameraView, _ a: [Point2], _ b: [Point2], _ first: [Vec3], _ second: [Vec3],
                               _ threshold: Double) -> Solution? {
        var motion = start
        func inliers(_ m: CameraView) -> [Int] { first.indices.filter { abs(distance(m, first[$0], second[$0])) < threshold } }
        for _ in 0..<4 {
            let set = inliers(motion)
            guard set.count >= 8, let better = refine(motion, first, second, set, width: threshold / 3, steps: 5) else { return nil }
            motion = better
        }
        // The epipolar lines are the same for +t and -t; the points are in front
        // of both cameras for one of them only.
        let set = inliers(motion), opposite = CameraView(r: motion.r, t: -motion.t)
        func inFront(_ m: CameraView) -> [Int] {
            set.filter { i in triangulate([(CameraView(), a[i]), (m, b[i])]) != nil }
        }
        let one = inFront(motion), other = inFront(opposite)
        let (m, front, back) = one.count >= other.count ? (motion, one, other) : (opposite, other, one)
        guard front.count > 2 * back.count else { return nil }
        return Solution(motion: m, inliers: front)
    }

    /// The rotation that best explains the points on its own.
    static func turn(_ a: [Vec3], _ b: [Vec3]) -> Mat3 {
        var r = Mat3.identity
        let from = a.map { $0.normalized }, to = b.map { $0.normalized }
        for _ in 0..<8 {
            var ata = [Double](repeating: 0, count: 9), atb = [Double](repeating: 0, count: 3)
            for i in from.indices {
                let q = r * from[i], e = to[i] - q, weight = 1 / max(0.01, e.length)
                // d(w x q) / dw, by rows.
                for (row, value) in [([0, q.z, -q.y], e.x), ([-q.z, 0, q.x], e.y), ([q.y, -q.x, 0], e.z)] {
                    for j in 0..<3 {
                        for k in 0..<3 { ata[j * 3 + k] += weight * row[j] * row[k] }
                        atb[j] += weight * row[j] * value
                    }
                }
            }
            guard let w = solveLinearSystem(ata, atb) else { break }
            r = Mat3(rotationVector: Vec3(w[0], w[1], w[2])) * r
        }
        return r
    }

    /// Distance of a pair from its epipolar lines (Sampson), with sign.
    private static func distance(_ m: CameraView, _ a: Vec3, _ b: Vec3) -> Double {
        let q = m.r * a, line = m.t.cross(q), back = m.r.transpose * b.cross(m.t)
        let scale = (line.x * line.x + line.y * line.y + back.x * back.x + back.y * back.y).squareRoot()
        return scale > 1e-15 ? b.dot(line) / scale : 0
    }

    /// Gauss-Newton over rotation and direction. Errors above `width` count less.
    private static func refine(_ start: CameraView, _ a: [Vec3], _ b: [Vec3], _ indices: [Int], width: Double?, steps: Int) -> CameraView? {
        var m = start
        for _ in 0..<steps {
            let side = abs(m.t.x) < 0.8 ? Vec3(1, 0, 0) : Vec3(0, 1, 0)
            let u = m.t.cross(side).normalized, v = m.t.cross(u)
            var ata = [Double](repeating: 0, count: 25), atb = [Double](repeating: 0, count: 5)
            for i in indices {
                let q = m.r * a[i], line = m.t.cross(q), bt = b[i].cross(m.t), back = m.r.transpose * bt
                let scale = (line.x * line.x + line.y * line.y + back.x * back.x + back.y * back.y).squareRoot()
                guard scale > 1e-12 else { continue }
                let e = b[i].dot(line) / scale, k = 1 / scale
                let turn = q.cross(bt) * k, move = q.cross(b[i]) * k
                let row = [turn.x, turn.y, turn.z, move.dot(u), move.dot(v)]
                let weight = width.map { abs(e) > $0 ? $0 / abs(e) : 1 } ?? 1
                for j in 0..<5 {
                    for l in 0..<5 { ata[j * 5 + l] += weight * row[j] * row[l] }
                    atb[j] -= weight * row[j] * e
                }
            }
            for j in 0..<5 { ata[j * 6] *= 1 + 1e-6 }
            guard let s = solveLinearSystem(ata, atb), abs(s[0]) + abs(s[1]) + abs(s[2]) < 1 else { return nil }
            m.r = Mat3(rotationVector: Vec3(s[0], s[1], s[2])) * m.r
            m.t = (m.t + u * s[3] + v * s[4]).normalized
        }
        return m
    }
}

/// The point seen in these directions; nil when it is behind a camera or too
/// far away to tell (rays less than `minimumAngle` radians apart).
func triangulate(_ rays: [(view: CameraView, ray: Point2)], minimumAngle: Double = 0) -> Vec3? {
    guard let first = rays.first, let last = rays.last, rays.count >= 2 else { return nil }
    func direction(_ o: (view: CameraView, ray: Point2)) -> Vec3 { (o.view.r.transpose * Vec3(o.ray.x, o.ray.y, 1)).normalized }
    let angle = direction(first).cross(direction(last)).length
    guard angle > max(minimumAngle, 1e-6) else { return nil }
    // The point closest to all rays.
    var a = [Double](repeating: 0, count: 9), b = [Double](repeating: 0, count: 3)
    for o in rays {
        let d = direction(o), c = o.view.center, dv = [d.x, d.y, d.z], cv = [c.x, c.y, c.z]
        for i in 0..<3 {
            for j in 0..<3 {
                let m = (i == j ? 1.0 : 0) - dv[i] * dv[j]
                a[i * 3 + j] += m
                b[i] += m * cv[j]
            }
        }
    }
    guard let x = solveLinearSystem(a, b) else { return nil }
    let p = Vec3(x[0], x[1], x[2])
    return rays.allSatisfy { $0.view.apply(p).z > 1e-6 } ? p : nil
}
