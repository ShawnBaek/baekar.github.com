import BaekARCore

/// Keyframes and how they lie relative to each other. When a place is seen again,
/// the relations around the loop no longer add up; `optimize` spreads the
/// difference, including the change of scale that one camera cannot notice
/// (Strasdat et al. 2010).
struct PoseGraph {
    struct Edge: Sendable {
        var from: Int
        var to: Int
        /// from_from_to: where camera `to` is, seen from camera `from`.
        var relation: Similarity
    }

    /// map_from_camera.
    var nodes: [Similarity]
    var edges: [Edge]
    /// This node stays where it is.
    var fixed = 0

    /// Rotation, shift (relative to the edge's length) and size, each divided by
    /// how wrong odometry typically is over one edge.
    private func error(_ e: Edge, _ a: Similarity, _ b: Similarity) -> [Double] {
        let d = e.relation.inverse * (a.inverse * b), w = d.r.rotationVector * (1 / 0.003)
        let t = d.t * (e.relation.s / (0.02 * e.relation.t.length + 0.001)), s = log(d.s) / 0.01
        return [w.x, w.y, w.z, t.x, t.y, t.z, s]
    }

    private static func moved(_ n: Similarity, _ x: [Double], _ o: Int, _ size: Double) -> Similarity {
        n * Similarity(s: exponential(x[o + 6]), r: Mat3(rotationVector: Vec3(x[o], x[o + 1], x[o + 2])),
                       t: Vec3(x[o + 3], x[o + 4], x[o + 5]) * size)
    }

    private static func exponential(_ x: Double) -> Double { pow(2.718281828459045, max(-2, min(2, x))) }

    var cost: Double {
        edges.reduce(0) { sum, e in error(e, nodes[e.from], nodes[e.to]).reduce(sum) { $0 + $1 * $1 } }
    }

    /// Gauss-Newton with an exact sparse solution: keyframes are connected mostly
    /// to their neighbours, so each row of the matrix is short.
    mutating func optimize(iterations: Int = 8) {
        let n = nodes.count
        guard n > 1, !edges.isEmpty else { return }
        // Shifts in typical edge lengths keep the numbers of one size.
        let size = max(1e-9, edges.reduce(0) { $0 + $1.relation.t.length } / Double(edges.count))
        var first = Array(0..<n)
        for e in edges { first[max(e.from, e.to)] = min(first[max(e.from, e.to)], min(e.from, e.to)) }
        var current = cost
        for _ in 0..<iterations {
            var system = EnvelopeSystem(first: first.flatMap { f in [Int](repeating: 7 * f, count: 7) })
            for e in edges {
                let a = nodes[e.from], b = nodes[e.to], e0 = error(e, a, b)
                // Derivatives by small steps: 7 of each camera.
                var columns: [[Double]] = []
                columns.reserveCapacity(14)
                let h = 1e-6
                for k in 0..<14 {
                    var x = [Double](repeating: 0, count: 14)
                    x[k] = h
                    let moved = k < 7 ? error(e, Self.moved(a, x, 0, size), b) : error(e, a, Self.moved(b, x, 7, size))
                    columns.append((0..<7).map { (moved[$0] - e0[$0]) / h })
                }
                func index(_ k: Int) -> Int { k < 7 ? e.from * 7 + k : e.to * 7 + k - 7 }
                for i in 0..<14 {
                    var g = 0.0
                    for m in 0..<7 { g += columns[i][m] * e0[m] }
                    system.b[index(i)] -= g
                    for j in 0..<14 where index(j) <= index(i) {
                        var sum = 0.0
                        for m in 0..<7 { sum += columns[i][m] * columns[j][m] }
                        system.add(sum, index(i), index(j))
                    }
                }
            }
            for k in 0..<7 { system.add(1e12, fixed * 7 + k, fixed * 7 + k) }
            for i in 0..<7 * n { system.add(1e-6, i, i) }
            guard let x = system.solve() else { return }
            var next = self
            for i in 0..<n where i != fixed { next.nodes[i] = Self.moved(nodes[i], x, 7 * i, size) }
            let cost = next.cost
            guard cost < current else { return }
            nodes = next.nodes
            let done = current - cost < 1e-4 * current
            current = cost
            if done { return }
        }
    }
}

/// A symmetric, positive system of equations whose rows start at `first`.
/// Cholesky decomposition fills nothing outside of that.
struct EnvelopeSystem {
    private let first: [Int]
    private var start: [Int]
    private var values: [Double]
    var b: [Double]

    init(first: [Int]) {
        self.first = first
        start = []
        var total = 0
        for (i, f) in first.enumerated() {
            start.append(total - f)
            total += i - f + 1
        }
        values = [Double](repeating: 0, count: total)
        b = [Double](repeating: 0, count: first.count)
    }

    /// Adds to row i, column j <= i.
    mutating func add(_ v: Double, _ i: Int, _ j: Int) { values[start[i] + j] += v }

    /// nil when the system has no single solution. Uses up the values.
    mutating func solve() -> [Double]? {
        let n = first.count, first = first, start = start
        var x = b
        let ok = values.withUnsafeMutableBufferPointer { l -> Bool in
            for i in 0..<n {
                for j in first[i]...i {
                    var sum = l[start[i] + j]
                    let from = max(first[i], first[j])
                    var p = start[i] + from, q = start[j] + from
                    for _ in from..<max(from, j) {
                        sum -= l[p] * l[q]
                        p += 1
                        q += 1
                    }
                    if j < i {
                        l[start[i] + j] = sum / l[start[j] + j]
                    } else {
                        guard sum > 0, sum.isFinite else { return false }
                        l[start[i] + i] = sum.squareRoot()
                    }
                }
                var sum = x[i]
                for j in first[i]..<i { sum -= l[start[i] + j] * x[j] }
                x[i] = sum / l[start[i] + i]
            }
            for i in stride(from: n - 1, through: 0, by: -1) {
                x[i] /= l[start[i] + i]
                for j in first[i]..<i { x[j] -= l[start[i] + j] * x[i] }
            }
            return true
        }
        return ok ? x : nil
    }
}
