// Small fixed-size linear algebra. Plain Swift (no simd) so it builds on Linux.

import Foundation

public struct Point2: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static func + (a: Point2, b: Point2) -> Point2 { Point2(a.x + b.x, a.y + b.y) }
    public static func - (a: Point2, b: Point2) -> Point2 { Point2(a.x - b.x, a.y - b.y) }
    public static func * (a: Point2, s: Double) -> Point2 { Point2(a.x * s, a.y * s) }
    public var length: Double { (x * x + y * y).squareRoot() }
    public func distance(to other: Point2) -> Double { (self - other).length }
}

public struct Vec3: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(_ x: Double, _ y: Double, _ z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    public static let zero = Vec3(0, 0, 0)
    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public static prefix func - (a: Vec3) -> Vec3 { Vec3(-a.x, -a.y, -a.z) }
    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: Vec3) -> Vec3 {
        Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x)
    }
    public var length: Double { dot(self).squareRoot() }
    public var normalized: Vec3 {
        let l = length
        return l > 0 ? self * (1 / l) : self
    }
}

/// Row-major 3x3 matrix; also used for homographies.
public struct Mat3: Equatable, Sendable {
    public var r0: Vec3
    public var r1: Vec3
    public var r2: Vec3

    public init(rows r0: Vec3, _ r1: Vec3, _ r2: Vec3) {
        self.r0 = r0
        self.r1 = r1
        self.r2 = r2
    }

    public init(columns a: Vec3, _ b: Vec3, _ c: Vec3) {
        self.init(rows: Vec3(a.x, b.x, c.x), Vec3(a.y, b.y, c.y), Vec3(a.z, b.z, c.z))
    }

    /// From nine row-major values.
    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.init(rows: Vec3(m[0], m[1], m[2]), Vec3(m[3], m[4], m[5]), Vec3(m[6], m[7], m[8]))
    }

    public static let identity = Mat3(rows: Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1))
    public var rowMajor: [Double] { [r0.x, r0.y, r0.z, r1.x, r1.y, r1.z, r2.x, r2.y, r2.z] }
    public var transpose: Mat3 { Mat3(columns: r0, r1, r2) }
    public var columns: (Vec3, Vec3, Vec3) {
        (Vec3(r0.x, r1.x, r2.x), Vec3(r0.y, r1.y, r2.y), Vec3(r0.z, r1.z, r2.z))
    }
    public var determinant: Double { r0.dot(r1.cross(r2)) }
    public var trace: Double { r0.x + r1.y + r2.z }

    /// nil when singular.
    public var inverse: Mat3? {
        let d = determinant
        guard d.isFinite, abs(d) > 1e-300 else { return nil }
        let s = 1 / d
        return Mat3(columns: r1.cross(r2) * s, r2.cross(r0) * s, r0.cross(r1) * s)
    }

    public static func * (a: Mat3, v: Vec3) -> Vec3 { Vec3(a.r0.dot(v), a.r1.dot(v), a.r2.dot(v)) }
    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        let (c0, c1, c2) = b.columns
        return Mat3(columns: a * c0, a * c1, a * c2)
    }
    public static func * (a: Mat3, s: Double) -> Mat3 { Mat3(rows: a.r0 * s, a.r1 * s, a.r2 * s) }

    /// Applies the matrix as a homography.
    @inline(__always)
    public func project(_ p: Point2) -> Point2 {
        let w = r2.x * p.x + r2.y * p.y + r2.z
        return Point2((r0.x * p.x + r0.y * p.y + r0.z) / w, (r1.x * p.x + r1.y * p.y + r1.z) / w)
    }

    /// Rotation by the axis-angle vector `v` (Rodrigues).
    public init(rotationVector v: Vec3) {
        let angle = v.length
        guard angle > 1e-12 else {
            self.init(rows: Vec3(1, -v.z, v.y), Vec3(v.z, 1, -v.x), Vec3(-v.y, v.x, 1))
            return
        }
        let a = v * (1 / angle), c = cos(angle), s = sin(angle), t = 1 - c
        self.init(rows: Vec3(c + a.x * a.x * t, a.x * a.y * t - a.z * s, a.x * a.z * t + a.y * s),
                  Vec3(a.y * a.x * t + a.z * s, c + a.y * a.y * t, a.y * a.z * t - a.x * s),
                  Vec3(a.z * a.x * t - a.y * s, a.z * a.y * t + a.x * s, c + a.z * a.z * t))
    }

    /// Rotation angle in degrees. atan2 stays accurate near 0 and 180
    /// degrees, where acos((trace - 1) / 2) does not.
    public var rotationAngleDegrees: Double {
        let sine = 0.5 * Vec3(r2.y - r1.z, r0.z - r2.x, r1.x - r0.y).length
        return atan2(sine, (trace - 1) / 2) * 180 / Double.pi
    }
}

extension Pose {
    public init(_ r: Mat3, _ t: Vec3) {
        self.init(rotation: r.rowMajor, translation: [t.x, t.y, t.z])
    }

    /// From a quaternion of any non-zero length.
    public init(quaternion q: (x: Double, y: Double, z: Double, w: Double), translation t: Vec3) {
        let n = (q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w).squareRoot()
        guard n > 0 else { self.init(.identity, t); return }
        let x = q.x / n, y = q.y / n, z = q.z / n, w = q.w / n
        self.init(Mat3(rows: Vec3(1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)),
                       Vec3(2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)),
                       Vec3(2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y))), t)
    }

    public var r: Mat3 { Mat3(rotation) }
    public var t: Vec3 { Vec3(translation[0], translation[1], translation[2]) }
    public var inverse: Pose {
        let rt = r.transpose
        return Pose(rt, -(rt * t))
    }
    public func apply(_ p: Vec3) -> Vec3 { r * p + t }
    public static func * (a: Pose, b: Pose) -> Pose { Pose(a.r * b.r, a.r * b.t + a.t) }
}

/// Solves A x = b for a dense n x n system (Gaussian elimination with partial
/// pivoting). `a` is row-major. Returns nil when A is singular.
public func solveLinearSystem(_ a: [Double], _ b: [Double]) -> [Double]? {
    let n = b.count
    precondition(a.count == n * n)
    var a = a, b = b
    let ok = a.withUnsafeMutableBufferPointer { a -> Bool in
        b.withUnsafeMutableBufferPointer { b -> Bool in
            for column in 0..<n {
                var pivot = column
                for row in (column + 1)..<max(n, column + 1) where abs(a[row * n + column]) > abs(a[pivot * n + column]) {
                    pivot = row
                }
                let p = a[pivot * n + column]
                guard p.isFinite, abs(p) > 1e-12 else { return false }
                if pivot != column {
                    for k in column..<n { a.swapAt(pivot * n + k, column * n + k) }
                    b.swapAt(pivot, column)
                }
                for row in (column + 1)..<max(n, column + 1) {
                    let f = a[row * n + column] / p
                    if f == 0 { continue }
                    for k in column..<n { a[row * n + k] -= f * a[column * n + k] }
                    b[row] -= f * b[column]
                }
            }
            for row in stride(from: n - 1, through: 0, by: -1) {
                var sum = b[row]
                for k in (row + 1)..<max(n, row + 1) { sum -= a[row * n + k] * b[k] }
                b[row] = sum / a[row * n + row]
            }
            return true
        }
    }
    return ok && b.allSatisfy(\.isFinite) ? b : nil
}

/// Eigenvector of the largest eigenvalue of a symmetric matrix (Jacobi).
public func dominantEigenvector(symmetric matrix: [[Double]]) -> [Double] {
    var a = matrix
    let n = a.count
    var v = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
    for _ in 0..<64 {
        var off = 0.0, scale = 0.0
        for i in 0..<n { for j in 0..<n { if i == j { scale += a[i][j] * a[i][j] } else { off += a[i][j] * a[i][j] } } }
        if off <= 1e-28 * scale || off == 0 { break }
        for p in 0..<(n - 1) {
            for q in (p + 1)..<n where a[p][q] != 0 {
                let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                let t = (theta >= 0 ? 1.0 : -1.0) / (abs(theta) + (theta * theta + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<n { (a[k][p], a[k][q]) = (c * a[k][p] - s * a[k][q], s * a[k][p] + c * a[k][q]) }
                for k in 0..<n { (a[p][k], a[q][k]) = (c * a[p][k] - s * a[q][k], s * a[p][k] + c * a[q][k]) }
                for k in 0..<n { (v[k][p], v[k][q]) = (c * v[k][p] - s * v[k][q], s * v[k][p] + c * v[k][q]) }
            }
        }
    }
    let best = (0..<n).max { a[$0][$0] < a[$1][$1] }!
    return (0..<n).map { v[$0][best] }
}

/// Deterministic random numbers, so results are the same on every run and
/// platform.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in 0..<bound.
    @inline(__always)
    public mutating func below(_ bound: Int) -> Int { Int(((next() >> 32) &* UInt64(bound)) >> 32) }
    /// Standard normal (Box-Muller).
    public mutating func gaussian() -> Double {
        let u = (Double(next() >> 11) + 1) / 9007199254740993.0, v = Double(next() >> 11) / 9007199254740992.0
        return (-2 * log(u)).squareRoot() * cos(2 * Double.pi * v)
    }
}
