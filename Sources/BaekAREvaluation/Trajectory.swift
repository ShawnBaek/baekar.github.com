import BaekARCore
import Foundation

public struct TimedPose: Equatable, Sendable {
    public var timestamp: Double
    /// world_from_camera.
    public var pose: Pose
    public init(timestamp: Double, pose: Pose) {
        self.timestamp = timestamp
        self.pose = pose
    }
}

public struct TrajectoryError: Error, CustomStringConvertible {
    public var description: String
}

/// TUM text format: "timestamp tx ty tz qx qy qz qw" per line, # comments.
public enum TUMTrajectory {
    public static func parse(_ text: String, name: String = "trajectory") throws -> [TimedPose] {
        var out: [TimedPose] = []
        for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," || $0 == "\r" })
            guard let first = fields.first, !first.hasPrefix("#") else { continue }
            let v = fields.prefix(8).compactMap { Double($0) }
            guard v.count == 8, v.allSatisfy(\.isFinite) else {
                throw TrajectoryError(description: "\(name):\(number + 1): expected 8 numbers")
            }
            out.append(TimedPose(timestamp: v[0], pose: Pose(quaternion: (v[4], v[5], v[6], v[7]), translation: Vec3(v[1], v[2], v[3]))))
        }
        return out.sorted { $0.timestamp < $1.timestamp }
    }

    public static func read(_ path: String) throws -> [TimedPose] {
        try parse(String(contentsOfFile: path, encoding: .utf8), name: path)
    }

    public static func format(_ trajectory: [TimedPose]) -> String {
        trajectory.reduce(into: "# timestamp tx ty tz qx qy qz qw\n") { text, p in
            let q = p.pose.quaternion, t = p.pose.t
            text += [p.timestamp, t.x, t.y, t.z, q.x, q.y, q.z, q.w].map { fixed($0, 9) }.joined(separator: " ") + "\n"
        }
    }
}

func fixed(_ value: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", value) }

public struct ErrorStats: Equatable, Sendable {
    public var count = 0
    public var rmse = 0.0, mean = 0.0, median = 0.0, p95 = 0.0, max = 0.0

    public init(_ values: [Double]) {
        guard !values.isEmpty else { return }
        let v = values.sorted(), n = v.count
        count = n
        mean = v.reduce(0, +) / Double(n)
        rmse = (v.reduce(0) { $0 + $1 * $1 } / Double(n)).squareRoot()
        median = n % 2 == 1 ? v[n / 2] : (v[n / 2 - 1] + v[n / 2]) / 2
        p95 = v[min(n - 1, Int((0.95 * Double(n)).rounded(.up)) - 1)]
        max = v[n - 1]
    }

    public func description(unit: String) -> String {
        guard count > 0 else { return "n/a" }
        return "RMSE \(fixed(rmse, 3)) \(unit), mean \(fixed(mean, 3)), median \(fixed(median, 3)), p95 \(fixed(p95, 3)), max \(fixed(max, 3)) (n=\(count))"
    }
}

/// Similarity transform (rigid when `scale` is 1).
public struct Alignment: Sendable {
    public var pose = Pose()
    public var scale = 1.0
    public func apply(_ p: Vec3) -> Vec3 { pose.r * p * scale + pose.t }

    /// Least-squares fit of `estimate` onto `reference`. The rotation is
    /// Horn's quaternion solution; the scale is Umeyama's.
    public init(estimate: [Vec3], reference: [Vec3], withScale: Bool) {
        let n = min(estimate.count, reference.count)
        guard n >= 3 else { return }
        let meanE = estimate.prefix(n).reduce(.zero, +) * (1 / Double(n))
        let meanR = reference.prefix(n).reduce(.zero, +) * (1 / Double(n))
        var s = [Double](repeating: 0, count: 9)  // sum of e * r^T
        var variance = 0.0
        for i in 0..<n {
            let e = estimate[i] - meanE, r = reference[i] - meanR
            let a = [e.x, e.y, e.z], b = [r.x, r.y, r.z]
            for j in 0..<3 { for k in 0..<3 { s[3 * j + k] += a[j] * b[k] } }
            variance += e.dot(e)
        }
        let q = dominantEigenvector(symmetric: [
            [s[0] + s[4] + s[8], s[5] - s[7], s[6] - s[2], s[1] - s[3]],
            [s[5] - s[7], s[0] - s[4] - s[8], s[1] + s[3], s[6] + s[2]],
            [s[6] - s[2], s[1] + s[3], s[4] - s[0] - s[8], s[5] + s[7]],
            [s[1] - s[3], s[6] + s[2], s[5] + s[7], s[8] - s[0] - s[4]],
        ])
        let rotation = Pose(quaternion: (q[1], q[2], q[3], q[0]), translation: .zero).r
        if withScale, variance > 0 {
            let m = rotation.rowMajor
            // trace(R * sum(e r^T)) = sum(r . R e)
            var trace = 0.0
            for i in 0..<3 { for k in 0..<3 { trace += m[3 * i + k] * s[3 * k + i] } }
            scale = trace / variance
        }
        pose = Pose(rotation, meanR - rotation * meanE * scale)
    }
}

public struct TrajectoryComparison: Sendable {
    public var matchedPoses = 0
    public var alignment: Alignment
    /// Absolute trajectory error, metres.
    public var ate = ErrorStats([])
    /// Relative pose error per step, metres and degrees.
    public var rpeTranslation = ErrorStats([])
    public var rpeRotation = ErrorStats([])
    public var timestamps: [Double] = []
    public var atePerPose: [Double] = []
    public var alignedEstimate: [TimedPose] = []

    /// Aligns with Sim(3) (`withScale`, for monocular estimates) or SE(3).
    public init(estimate: [TimedPose], reference: [TimedPose], withScale: Bool, maxTimeDifference: Double = 0.02, step: Int = 1) {
        let pairs = Self.associate(estimate, reference, maxTimeDifference)
        matchedPoses = pairs.count
        let usable = pairs.count >= 3 ? pairs : []
        alignment = Alignment(estimate: usable.map { estimate[$0.0].pose.t }, reference: usable.map { reference[$0.1].pose.t },
                              withScale: withScale)
        guard !usable.isEmpty else { return }
        for (e, r) in pairs {
            let aligned = alignment.apply(estimate[e].pose.t)
            atePerPose.append((aligned - reference[r].pose.t).length)
            timestamps.append(reference[r].timestamp)
            alignedEstimate.append(TimedPose(timestamp: estimate[e].timestamp, pose: Pose(alignment.pose.r * estimate[e].pose.r, aligned)))
        }
        ate = ErrorStats(atePerPose)
        var translation: [Double] = [], rotation: [Double] = []
        for k in 0..<max(0, pairs.count - step) {
            let (ea, ra) = pairs[k], (eb, rb) = pairs[k + step]
            let moved = estimate[ea].pose.inverse * estimate[eb].pose
            let scaled = Pose(moved.r, moved.t * alignment.scale)
            let error = (reference[ra].pose.inverse * reference[rb].pose).inverse * scaled
            translation.append(error.t.length)
            rotation.append(error.r.rotationAngleDegrees)
        }
        rpeTranslation = ErrorStats(translation)
        rpeRotation = ErrorStats(rotation)
    }

    /// Pairs the poses closest in time, each used at most once.
    static func associate(_ a: [TimedPose], _ b: [TimedPose], _ limit: Double) -> [(Int, Int)] {
        var candidates: [(gap: Double, a: Int, b: Int)] = []
        var first = 0
        for i in a.indices {
            while first < b.count, b[first].timestamp < a[i].timestamp - limit { first += 1 }
            var j = first
            while j < b.count, b[j].timestamp <= a[i].timestamp + limit {
                candidates.append((abs(a[i].timestamp - b[j].timestamp), i, j))
                j += 1
            }
        }
        candidates.sort { ($0.gap, $0.a, $0.b) < ($1.gap, $1.a, $1.b) }
        var usedA = Set<Int>(), usedB = Set<Int>(), pairs: [(Int, Int)] = []
        for c in candidates where !usedA.contains(c.a) && !usedB.contains(c.b) {
            usedA.insert(c.a)
            usedB.insert(c.b)
            pairs.append((c.a, c.b))
        }
        return pairs.sorted { $0.0 < $1.0 }
    }
}
