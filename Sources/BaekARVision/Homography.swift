import BaekARCore
import Foundation

public struct HomographyFit: Sendable {
    public var homography: Mat3
    /// Indices of the point pairs that agree with `homography`.
    public var inliers: [Int]
    /// RMS transfer error of the inliers, in target pixels.
    public var rmsError: Double
}

public enum Homography {
    /// The homography that maps `source` corners exactly onto `target`.
    public static func mapping(_ source: Quad, to target: Quad) -> Mat3? {
        exact(source.points, target.points)
    }

    static func exact(_ s: [Point2], _ t: [Point2]) -> Mat3? {
        guard let (sn, tn, sp, tp) = normalize(s, t) else { return nil }
        var a: [Double] = [], b: [Double] = []
        a.reserveCapacity(64)
        for i in 0..<4 {
            let p = sp[i], q = tp[i]
            a += [p.x, p.y, 1, 0, 0, 0, -q.x * p.x, -q.x * p.y]
            a += [0, 0, 0, p.x, p.y, 1, -q.y * p.x, -q.y * p.y]
            b += [q.x, q.y]
        }
        guard let h = solveLinearSystem(a, b) else { return nil }
        return denormalize(Mat3(h + [1]), sn, tn)
    }

    /// Similarity transforms that centre the points and scale them to unit
    /// size (Hartley).
    private static func normalize(_ s: [Point2], _ t: [Point2]) -> (Mat3, Mat3, [Point2], [Point2])? {
        func transform(_ p: [Point2]) -> Mat3? {
            let n = Double(p.count)
            let c = p.reduce(Point2(0, 0), +) * (1 / n)
            let spread = p.reduce(0) { $0 + $1.distance(to: c) } / n
            guard spread > 1e-9, spread.isFinite else { return nil }
            let k = 2.0.squareRoot() / spread
            return Mat3(rows: Vec3(k, 0, -k * c.x), Vec3(0, k, -k * c.y), Vec3(0, 0, 1))
        }
        guard let sn = transform(s), let tn = transform(t) else { return nil }
        return (sn, tn, s.map(sn.project), t.map(tn.project))
    }

    private static func denormalize(_ h: Mat3, _ sn: Mat3, _ tn: Mat3) -> Mat3? {
        guard let inverse = tn.inverse else { return nil }
        let m = inverse * h * sn
        guard abs(m.r2.z) > 1e-12 else { return nil }
        return m * (1 / m.r2.z)
    }

    /// Minimizes the transfer error in the target with Gauss-Newton steps
    /// from `initial`. With `huberWidth`, larger errors count linearly.
    public static func refine(_ initial: Mat3, _ source: [Point2], _ target: [Point2], indices: [Int],
                              huberWidth: Double? = nil, iterations: Int = 8) -> Mat3 {
        guard indices.count >= 4 else { return initial }
        guard let (sn, tn, sp, tp) = normalize(indices.map { source[$0] }, indices.map { target[$0] }),
              let snInverse = sn.inverse else { return initial }
        var h = tn * initial * snInverse
        guard abs(h.r2.z) > 1e-12 else { return initial }
        h = h * (1 / h.r2.z)
        let huber = huberWidth.map { $0 * tn.r0.x }

        func cost(_ h: Mat3) -> Double {
            var sum = 0.0
            for i in 0..<sp.count {
                let e = h.project(sp[i]).distance(to: tp[i])
                if let k = huber, e > k { sum += k * (2 * e - k) } else { sum += e * e }
            }
            return sum
        }
        var current = cost(h), damping = 1e-6
        var ata = [Double](repeating: 0, count: 64), atb = [Double](repeating: 0, count: 8)
        for _ in 0..<iterations {
            for i in 0..<64 { ata[i] = 0 }
            for i in 0..<8 { atb[i] = 0 }
            for i in 0..<sp.count {
                let p = sp[i], w = 1 / (h.r2.x * p.x + h.r2.y * p.y + h.r2.z)
                let q = h.project(p), e = tp[i] - q
                var weight = 1.0
                if let k = huber { let l = e.length; if l > k { weight = k / l } }
                let jx = [p.x * w, p.y * w, w, 0, 0, 0, -q.x * p.x * w, -q.x * p.y * w]
                let jy = [0, 0, 0, p.x * w, p.y * w, w, -q.y * p.x * w, -q.y * p.y * w]
                for r in 0..<8 {
                    for c in r..<8 { ata[r * 8 + c] += weight * (jx[r] * jx[c] + jy[r] * jy[c]) }
                    atb[r] += weight * (jx[r] * e.x + jy[r] * e.y)
                }
            }
            for r in 1..<8 { for c in 0..<r { ata[r * 8 + c] = ata[c * 8 + r] } }
            var improved = false
            for _ in 0..<4 {
                var damped = ata
                for i in 0..<8 { damped[i * 9] *= 1 + damping }
                if let step = solveLinearSystem(damped, atb) {
                    let m = h.rowMajor
                    let candidate = Mat3((0..<8).map { m[$0] + step[$0] } + [1])
                    let next = cost(candidate)
                    if next < current {
                        improved = current - next > 1e-10 * current
                        h = candidate
                        current = next
                        damping = max(1e-9, damping * 0.1)
                        break
                    }
                }
                damping = max(1e-6, damping * 100)
            }
            if !improved { break }
        }
        return denormalize(h, sn, tn) ?? initial
    }

    /// Robust fit: RANSAC over 4-point samples, then least squares on the
    /// inliers. Deterministic for the same input.
    public static func fit(from source: [Point2], to target: [Point2], threshold: Double,
                           maxIterations: Int = 1500, confidence: Double = 0.999, seed: UInt64 = 1) -> HomographyFit? {
        precondition(source.count == target.count)
        let n = source.count
        guard n >= 4 else { return nil }
        var random = SplitMix64(seed: seed)
        let limit = threshold * threshold

        func inliers(_ h: Mat3) -> [Int] {
            (0..<n).filter { i in
                let w = h.r2.x * source[i].x + h.r2.y * source[i].y + h.r2.z
                guard w > 1e-9 else { return false }
                let d = h.project(source[i]) - target[i]
                return d.x * d.x + d.y * d.y <= limit
            }
        }
        func orientation(_ p: [Point2], _ a: Int, _ b: Int, _ c: Int) -> Double {
            let u = p[b] - p[a], v = p[c] - p[a]
            return u.x * v.y - u.y * v.x
        }

        var best: (h: Mat3, inliers: [Int])?
        var needed = maxIterations, iteration = 0
        while iteration < needed {
            iteration += 1
            var sample: [Int] = []
            while sample.count < 4 {
                let i = random.below(n)
                if !sample.contains(i) { sample.append(i) }
            }
            // A plane seen from its front keeps the orientation of every
            // point triple; this also rejects collinear samples.
            let triples = [(0, 1, 2), (0, 1, 3), (0, 2, 3), (1, 2, 3)]
            guard triples.allSatisfy({ t in
                let s = orientation(source, sample[t.0], sample[t.1], sample[t.2])
                let q = orientation(target, sample[t.0], sample[t.1], sample[t.2])
                return abs(s) > 1 && abs(q) > 1 && (s > 0) == (q > 0)
            }) else { continue }
            guard let h = exact(sample.map { source[$0] }, sample.map { target[$0] }) else { continue }
            let set = inliers(h)
            if set.count > (best?.inliers.count ?? 3) {
                best = (h, set)
                let share = Double(set.count) / Double(n), miss = 1 - pow(share, 4)
                if miss <= 1e-12 { break }
                needed = min(maxIterations, iteration + Int((log(1 - confidence) / log(miss)).rounded(.up)))
            }
        }
        guard var result = best else { return nil }
        for _ in 0..<3 {
            let h = refine(result.h, source, target, indices: result.inliers)
            let set = inliers(h)
            guard set.count >= result.inliers.count else { break }
            let same = set == result.inliers
            result = (h, set)
            if same { break }
        }
        let sum = result.inliers.reduce(0.0) {
            let d = result.h.project(source[$1]).distance(to: target[$1])
            return $0 + d * d
        }
        return HomographyFit(homography: result.h, inliers: result.inliers,
                             rmsError: (sum / Double(max(1, result.inliers.count))).squareRoot())
    }
}
