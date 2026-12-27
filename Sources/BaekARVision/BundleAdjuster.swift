import BaekARCore

/// Moves cameras and points together until the points land where they were seen.
/// Points are eliminated first (Schur complement), so the cost depends mostly on
/// the number of cameras. Errors are in normalized image coordinates.
struct BundleAdjuster {
    struct Observation {
        var point: Int
        var view: Int
        var ray: Point2
    }

    /// Views before `firstFree` stay where they are; at least one must.
    var views: [CameraView]
    var firstFree: Int
    var points: [Vec3]
    /// Grouped by point.
    var observations: [Observation]
    /// Errors above this count linearly instead of quadratically.
    var huberWidth: Double

    mutating func run(iterations: Int) {
        let cameras = views.count - firstFree, size = 6 * cameras
        guard cameras > 0, !points.isEmpty else { return }
        var current = cost(views, points), damping = 1e-4
        var ranges: [Range<Int>] = []
        var start = 0
        while start < observations.count {
            var end = start + 1
            while end < observations.count, observations[end].point == observations[start].point { end += 1 }
            ranges.append(start..<end)
            start = end
        }
        for _ in 0..<iterations {
            // The normal equations: cameras, points, and what couples them.
            var cc = [Double](repeating: 0, count: 36 * cameras), cb = [Double](repeating: 0, count: size)
            var pp = [Mat3](repeating: Mat3(rows: .zero, .zero, .zero), count: points.count)
            var pb = [Vec3](repeating: .zero, count: points.count)
            var coupling = [Double](repeating: 0, count: 18 * observations.count)
            for (k, o) in observations.enumerated() {
                let view = views[o.view], q = view.r * points[o.point], p = q + view.t
                guard p.z > 1e-9 else { continue }
                let z = 1 / p.z, u = p.x * z, v = p.y * z
                let ex = o.ray.x - u, ey = o.ray.y - v
                let e = (ex * ex + ey * ey).squareRoot(), weight = e > huberWidth ? huberWidth / e : 1
                let px = (view.r.r0 - view.r.r2 * u) * z, py = (view.r.r1 - view.r.r2 * v) * z
                func outer(_ a: Vec3, _ b: Vec3) -> (Vec3, Vec3, Vec3) { (b * a.x, b * a.y, b * a.z) }
                let (x0, x1, x2) = outer(px, px * weight), (y0, y1, y2) = outer(py, py * weight)
                pp[o.point].r0 = pp[o.point].r0 + x0 + y0
                pp[o.point].r1 = pp[o.point].r1 + x1 + y1
                pp[o.point].r2 = pp[o.point].r2 + x2 + y2
                pb[o.point] = pb[o.point] + px * (weight * ex) + py * (weight * ey)
                guard o.view >= firstFree else { continue }
                let c = o.view - firstFree
                withViewJacobian(q, u, v, z) { jx, jy in
                    for a in 0..<6 {
                        for b in 0..<6 { cc[c * 36 + a * 6 + b] += weight * (jx[a] * jx[b] + jy[a] * jy[b]) }
                        cb[c * 6 + a] += weight * (jx[a] * ex + jy[a] * ey)
                        let w = (px * jx[a] + py * jy[a]) * weight
                        coupling[k * 18 + a * 3] = w.x
                        coupling[k * 18 + a * 3 + 1] = w.y
                        coupling[k * 18 + a * 3 + 2] = w.z
                    }
                }
            }

            var improved = false
            for _ in 0..<4 {
                guard let (nextViews, nextPoints) = step(damping, ranges, cc, cb, pp, pb, coupling) else {
                    damping *= 10
                    continue
                }
                let next = cost(nextViews, nextPoints)
                if next < current {
                    improved = current - next > 1e-4 * current
                    views = nextViews
                    points = nextPoints
                    current = next
                    damping = max(1e-8, damping * 0.1)
                    break
                }
                damping *= 10
            }
            if !improved { break }
        }
    }

    private func step(_ damping: Double, _ ranges: [Range<Int>], _ cc: [Double], _ cb: [Double], _ pp: [Mat3], _ pb: [Vec3],
                      _ coupling: [Double]) -> ([CameraView], [Vec3])? {
        let cameras = views.count - firstFree, size = 6 * cameras
        var s = [Double](repeating: 0, count: size * size), b = cb
        for c in 0..<cameras {
            for i in 0..<6 {
                for j in 0..<6 { s[(c * 6 + i) * size + c * 6 + j] = cc[c * 36 + i * 6 + j] }
                s[(c * 6 + i) * (size + 1)] = cc[c * 36 + i * 7] * (1 + damping) + 1e-12
            }
        }
        var inverses = [Mat3](repeating: .identity, count: points.count)
        s.withUnsafeMutableBufferPointer { s in
            coupling.withUnsafeBufferPointer { w in
                for range in ranges {
                    let point = observations[range.lowerBound].point
                    var h = pp[point]
                    h.r0.x = h.r0.x * (1 + damping) + 1e-12
                    h.r1.y = h.r1.y * (1 + damping) + 1e-12
                    h.r2.z = h.r2.z * (1 + damping) + 1e-12
                    guard let inverse = h.inverse else { continue }
                    inverses[point] = inverse
                    for k in range where observations[k].view >= firstFree {
                        let c = (observations[k].view - firstFree) * 6
                        for i in 0..<6 {
                            let row = Vec3(w[k * 18 + i * 3], w[k * 18 + i * 3 + 1], w[k * 18 + i * 3 + 2])
                            let y = inverse * row  // the inverse is symmetric
                            b[c + i] -= y.dot(pb[point])
                            for l in range where observations[l].view >= firstFree {
                                let d = (observations[l].view - firstFree) * 6
                                for j in 0..<6 {
                                    let o = l * 18 + j * 3
                                    s[(c + i) * size + d + j] -= y.x * w[o] + y.y * w[o + 1] + y.z * w[o + 2]
                                }
                            }
                        }
                    }
                }
            }
        }
        guard let x = solveLinearSystem(s, b) else { return nil }
        var nextViews = views, nextPoints = points
        for c in 0..<cameras { nextViews[firstFree + c] = moved(views[firstFree + c], x, c * 6) }
        for range in ranges {
            let point = observations[range.lowerBound].point
            var r = pb[point]
            for k in range where observations[k].view >= firstFree {
                let c = (observations[k].view - firstFree) * 6
                for i in 0..<6 {
                    r = r - Vec3(coupling[k * 18 + i * 3], coupling[k * 18 + i * 3 + 1], coupling[k * 18 + i * 3 + 2]) * x[c + i]
                }
            }
            nextPoints[point] = points[point] + inverses[point] * r
        }
        return (nextViews, nextPoints)
    }

    /// Per observation, squared normalized coordinates.
    var meanCost: Double { cost(views, points) / Double(max(1, observations.count)) }

    private func cost(_ views: [CameraView], _ points: [Vec3]) -> Double {
        observations.reduce(0) { $0 + robust(views[$1.view], points[$1.point], $1.ray, huberWidth) }
    }

    /// Only the camera moves; the points are known. Returns nil when they do
    /// not fix it.
    static func pose(_ start: CameraView, _ points: [Vec3], _ rays: [Point2], huberWidth: Double, iterations: Int = 10) -> CameraView? {
        func cost(_ v: CameraView) -> Double {
            points.indices.reduce(0) { $0 + robust(v, points[$1], rays[$1], huberWidth) }
        }
        var view = start, current = cost(start), damping = 1e-5
        for _ in 0..<iterations {
            var ata = [Double](repeating: 0, count: 36), atb = [Double](repeating: 0, count: 6)
            for i in points.indices {
                let q = view.r * points[i], p = q + view.t
                guard p.z > 1e-9 else { continue }
                let z = 1 / p.z, u = p.x * z, v = p.y * z, ex = rays[i].x - u, ey = rays[i].y - v
                let e = (ex * ex + ey * ey).squareRoot(), weight = e > huberWidth ? huberWidth / e : 1
                withViewJacobian(q, u, v, z) { jx, jy in
                    for a in 0..<6 {
                        for b in 0..<6 { ata[a * 6 + b] += weight * (jx[a] * jx[b] + jy[a] * jy[b]) }
                        atb[a] += weight * (jx[a] * ex + jy[a] * ey)
                    }
                }
            }
            var improved = false
            for _ in 0..<5 {
                var damped = ata
                for i in 0..<6 { damped[i * 7] *= 1 + damping }
                if let x = solveLinearSystem(damped, atb) {
                    let candidate = moved(view, x, 0), next = cost(candidate)
                    if next < current {
                        improved = current - next > 1e-6 * current
                        view = candidate
                        current = next
                        damping = max(1e-9, damping * 0.1)
                        break
                    }
                }
                damping *= 10
            }
            if !improved { break }
        }
        return current.isFinite ? view : nil
    }
}

/// How the image of a point moves with the camera: turns about the world's
/// origin (`q` is the turned point), then shifts.
@inline(__always)
private func withViewJacobian(_ q: Vec3, _ u: Double, _ v: Double, _ z: Double,
                              _ body: (UnsafeBufferPointer<Double>, UnsafeBufferPointer<Double>) -> Void) {
    withUnsafeTemporaryAllocation(of: Double.self, capacity: 12) { j in
        j[0] = -u * z * q.y
        j[1] = z * q.z + u * z * q.x
        j[2] = -z * q.y
        j[3] = z
        j[4] = 0
        j[5] = -u * z
        j[6] = -z * q.z - v * z * q.y
        j[7] = v * z * q.x
        j[8] = z * q.x
        j[9] = 0
        j[10] = z
        j[11] = -v * z
        body(UnsafeBufferPointer(rebasing: j[0..<6]), UnsafeBufferPointer(rebasing: j[6..<12]))
    }
}

private func moved(_ view: CameraView, _ x: [Double], _ o: Int) -> CameraView {
    let r = Mat3(rotationVector: Vec3(x[o], x[o + 1], x[o + 2])) * view.r
    // Remove the rounding drift of many small turns.
    let a = r.r0.normalized, b = (r.r1 - a * r.r1.dot(a)).normalized
    return CameraView(r: Mat3(rows: a, b, a.cross(b)), t: view.t + Vec3(x[o + 3], x[o + 4], x[o + 5]))
}

/// Squared error, growing only linearly above `width`.
private func robust(_ view: CameraView, _ point: Vec3, _ ray: Point2, _ width: Double) -> Double {
    let p = view.apply(point)
    // A point behind the camera costs as much as one far outside the image.
    guard p.z > 1e-9 else { return width * 20 }
    let dx = p.x / p.z - ray.x, dy = p.y / p.z - ray.y, e = (dx * dx + dy * dy).squareRoot()
    return e > width ? width * (2 * e - width) : e * e
}
