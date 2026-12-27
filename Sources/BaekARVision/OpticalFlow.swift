import BaekARCore
import Foundation

/// Pyramidal Lucas-Kanade tracking (Bouguet's inverse formulation). Patches
/// are compared after removing their mean, so brightness changes do not move
/// points.
public struct OpticalFlow: Sendable {
    public var radius: Int
    public var iterations: Int
    /// Mean absolute difference allowed between the patches, in grey levels.
    public var maxResidual: Float

    public init(radius: Int = 7, iterations: Int = 15, maxResidual: Float = 20) {
        self.radius = radius
        self.iterations = iterations
        self.maxResidual = maxResidual
    }

    /// Where each of `points` in `previous` is in `next`; nil when lost.
    /// `guesses` are starting positions in `next`.
    public func track(_ points: [Point2], from previous: ImagePyramid, to next: ImagePyramid,
                      guesses: [Point2]? = nil) -> [Point2?] {
        let levels = min(previous.levels.count, next.levels.count)
        let start = guesses ?? points
        let chunk = 32, chunks = (points.count + chunk - 1) / chunk
        return parallelMap(chunks) { c in
            let size = (2 * radius + 1) * (2 * radius + 1)
            var patch = [Float](repeating: 0, count: size * 3)
            return ((c * chunk)..<min(points.count, (c + 1) * chunk)).map { i -> Point2? in
                var position: Point2? = start[i]
                for level in stride(from: levels - 1, through: 0, by: -1) {
                    guard let p = position else { break }
                    let scale = 1 / Double(1 << level)
                    let r = step(points[i] * scale, p * scale, previous.levels[level], next.levels[level], &patch)
                    // A point that cannot be placed on a coarse level (too
                    // close to its edge) starts from the guess below it.
                    if let r { position = r * (1 / scale) } else if level == 0 { position = nil }
                }
                return position
            }
        }.flatMap { $0 }
    }

    private func step(_ from: Point2, _ guess: Point2, _ a: GrayImage, _ b: GrayImage, _ patch: inout [Float]) -> Point2? {
        let r = radius, side = 2 * r + 1, size = side * side
        func inside(_ p: Point2, _ i: GrayImage) -> Bool {
            p.x >= Double(r + 1) && p.y >= Double(r + 1) && p.x < Double(i.width - r - 2) && p.y < Double(i.height - r - 2)
        }
        guard from.x.isFinite, from.y.isFinite, guess.x.isFinite, guess.y.isFinite, inside(from, a), inside(guess, b) else { return nil }
        return patch.withUnsafeMutableBufferPointer { patch -> Point2? in
            // Template values and gradients.
            var gxx: Float = 0, gxy: Float = 0, gyy: Float = 0, mean: Float = 0, meanX: Float = 0, meanY: Float = 0
            a.pixels.withUnsafeBufferPointer { p in
                let w = a.width, ix = Int(from.x), iy = Int(from.y)
                let fx = Float(from.x - Double(ix)), fy = Float(from.y - Double(iy))
                let w00 = (1 - fx) * (1 - fy), w01 = fx * (1 - fy), w10 = (1 - fx) * fy, w11 = fx * fy
                @inline(__always) func at(_ o: Int) -> Float {
                    Float(p[o]) * w00 + Float(p[o &+ 1]) * w01 + Float(p[o &+ w]) * w10 + Float(p[o &+ w &+ 1]) * w11
                }
                var k = 0
                for v in -r...r {
                    var o = (iy + v) * w + ix - r
                    for _ in 0..<side {
                        let value = at(o)
                        let gx = (at(o &+ 1) - at(o &- 1)) * 0.5, gy = (at(o &+ w) - at(o &- w)) * 0.5
                        patch[k] = value
                        patch[size + k] = gx
                        patch[2 * size + k] = gy
                        mean += value
                        meanX += gx
                        meanY += gy
                        gxx += gx * gx
                        gxy += gx * gy
                        gyy += gy * gy
                        o &+= 1
                        k &+= 1
                    }
                }
            }
            let n = Float(size)
            mean /= n
            // Removing each patch's mean removes the gradients' mean as well.
            gxx -= meanX * meanX / n
            gxy -= meanX * meanY / n
            gyy -= meanY * meanY / n
            let determinant = gxx * gyy - gxy * gxy
            let minimum = (gxx + gyy - ((gxx - gyy) * (gxx - gyy) + 4 * gxy * gxy).squareRoot()) / (2 * n)
            guard minimum > 1, determinant > 0 else { return nil }  // flat or edge-like patch

            return b.pixels.withUnsafeBufferPointer { p -> Point2? in
                let w = b.width
                var position = guess
                var residual: Float = 0
                for _ in 0..<iterations {
                    guard inside(position, b) else { return nil }
                    let ix = Int(position.x), iy = Int(position.y)
                    let fx = Float(position.x - Double(ix)), fy = Float(position.y - Double(iy))
                    let w00 = (1 - fx) * (1 - fy), w01 = fx * (1 - fy), w10 = (1 - fx) * fy, w11 = fx * fy
                    var sumX: Float = 0, sumY: Float = 0, sum: Float = 0
                    var k = 0
                    residual = 0
                    for v in -r...r {
                        var o = (iy + v) * w + ix - r
                        for _ in 0..<side {
                            let value = Float(p[o]) * w00 + Float(p[o &+ 1]) * w01 + Float(p[o &+ w]) * w10 + Float(p[o &+ w &+ 1]) * w11
                            let d = patch[k] - value
                            sum += d
                            residual += abs(d)
                            sumX += d * patch[size + k]
                            sumY += d * patch[2 * size + k]
                            o &+= 1
                            k &+= 1
                        }
                    }
                    let bx = sumX - sum * meanX / n, by = sumY - sum * meanY / n
                    let dx = (gyy * bx - gxy * by) / determinant, dy = (gxx * by - gxy * bx) / determinant
                    position = Point2(position.x + Double(dx), position.y + Double(dy))
                    residual = max(0, residual - abs(sum)) / n  // lower bound without the mean shift
                    if dx * dx + dy * dy < 1e-4 { break }
                }
                guard inside(position, b), residual <= maxResidual, position.distance(to: guess) < Double(4 * r) else { return nil }
                return position
            }
        }
    }
}
