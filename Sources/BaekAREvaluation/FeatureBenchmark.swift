import BaekARCore
import BaekARVision
import Foundation

/// How well points are found again when the view changes. The second picture of
/// each pair is made from the first, so the right place of every point is known;
/// pairs of a recording are checked against its true camera path.
public struct FeatureBenchmark: Sendable {
    /// Finds points in both pictures and pairs them.
    public typealias Matcher = (_ a: GrayImage, _ b: GrayImage) -> [(Point2, Point2)]

    /// The features the engine uses for tracking and maps.
    public static func binary(_ detector: FeatureDetector = FeatureDetector(maxFeatures: 1000)) -> Matcher {
        { a, b in
            let f = detector.detect(in: a), g = detector.detect(in: b)
            return matchFeatures(f, g).map { (f.points[$0.query], g.points[$0.train]) }
        }
    }

    public static func learned(_ detector: LearnedFeatureDetector) -> Matcher {
        { a, b in
            guard let f = detector.detect(in: a), let g = detector.detect(in: b) else { return [] }
            return matchMutually(f, g).map { (f.points[$0.query], g.points[$0.train]) }
        }
    }

    public struct Change: Sendable {
        public var name: String
        /// Degrees about the picture's vertical axis, and in its plane.
        var tilt = 0.0, roll = 0.0
        /// Larger is nearer.
        var zoom = 1.0
        var light = 1.0, noise = 2.0
        /// Pixels the camera moves while the picture is taken.
        var blur = 1
    }

    public static let changes: [Change] = [
        .init(name: "tilt 30 degrees", tilt: 30), .init(name: "tilt 45 degrees", tilt: 45), .init(name: "tilt 60 degrees", tilt: 60),
        .init(name: "roll 15 degrees", roll: 15), .init(name: "roll 30 degrees", roll: 30), .init(name: "roll 45 degrees", roll: 45),
        .init(name: "roll 90 degrees", roll: 90), .init(name: "2 x farther", zoom: 0.5), .init(name: "2 x nearer", zoom: 2),
        .init(name: "light 1/4, noise", light: 0.25, noise: 6), .init(name: "light 1/8, noise", light: 0.125, noise: 6),
        .init(name: "motion blur 9 px", blur: 9), .init(name: "motion blur 15 px", blur: 15),
        .init(name: "tilt 45, light 1/4", tilt: 45, light: 0.25, noise: 6),
    ]

    public struct Row: Sendable {
        public var name: String
        public var pairs = 0
        /// Pairs from whose matches the right mapping follows.
        public var solved = 0
        /// Sums over all pairs.
        public var matches = 0, correct = 0
    }

    public static func run(images: [GrayImage], matcher: Matcher) -> [Row] {
        var random = SplitMix64(seed: 5)
        let pictures = images.map(fitted)
        return changes.map { change in
            var row = Row(name: change.name)
            for a in pictures {
                let (b, map) = warped(a, change, &random)
                let found = matcher(a, b)
                row.pairs += 1
                row.matches += found.count
                row.correct += found.count { map.project($0.0).distance(to: $0.1) < 3 }
                if let h = Homography.fit(from: found.map { $0.0 }, to: found.map { $0.1 }, threshold: 3)?.homography {
                    let corners = [Point2(160, 120), Point2(480, 120), Point2(480, 360), Point2(160, 360)]
                    if corners.allSatisfy({ h.project($0).distance(to: map.project($0)) < 6 }) { row.solved += 1 }
                }
            }
            return row
        }
    }

    /// Pairs of frames of a recording with a known camera path. A match is correct
    /// within 2 pixels of its epipolar line; a pair is solved with at least 25
    /// correct matches that are at least half of all.
    public static func run(frames: [Frame], pairs: [(name: String, a: Int, b: Int)], matcher: Matcher) -> [Row] {
        var rows: [Row] = []
        for (name, i, j) in pairs {
            guard let p = frames[i].referencePose, let q = frames[j].referencePose, let k = frames[i].intrinsics else { continue }
            let found = matcher(frames[i].image.gray, frames[j].image.gray), m = q.inverse * p
            let correct = found.count { a, b in
                let u = k.normalized(a), v = k.normalized(b), line = m.t.cross(m.r * Vec3(u.x, u.y, 1))
                return abs(line.dot(Vec3(v.x, v.y, 1))) / max(1e-12, hypot(line.x, line.y)) * k.fx < 2
            }
            let r = rows.firstIndex { $0.name == name } ?? rows.count
            if r == rows.count { rows.append(Row(name: name)) }
            rows[r].pairs += 1
            rows[r].solved += correct >= 25 && 2 * correct >= found.count ? 1 : 0
            rows[r].matches += found.count
            rows[r].correct += correct
        }
        return rows
    }

    private static let width = 640, height = 480

    private static func sample(_ image: GrayImage, _ x: Double, _ y: Double) -> Double {
        let x = max(0, min(Double(image.width) - 1.001, x)), y = max(0, min(Double(image.height) - 1.001, y))
        let i = Int(x), j = Int(y), u = x - Double(i), v = y - Double(j)
        let top = Double(image[i, j]) * (1 - u) + Double(image[i + 1, j]) * u
        let bottom = Double(image[i, j + 1]) * (1 - u) + Double(image[i + 1, j + 1]) * u
        return top * (1 - v) + bottom * v
    }

    /// The middle of the picture, 640 x 480.
    private static func fitted(_ image: GrayImage) -> GrayImage {
        let scale = min(Double(image.width) / Double(width), Double(image.height) / Double(height)), n = max(1, Int(scale.rounded(.up)))
        let x0 = (Double(image.width) - scale * Double(width)) / 2, y0 = (Double(image.height) - scale * Double(height)) / 2
        var out = GrayImage(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                var sum = 0.0
                for j in 0..<n { for i in 0..<n {
                    sum += sample(image, x0 + scale * (Double(x) + Double(i) / Double(n)), y0 + scale * (Double(y) + Double(j) / Double(n)))
                } }
                out[x, y] = UInt8(sum / Double(n * n) + 0.5)
            }
        }
        return out
    }

    private static func warped(_ a: GrayImage, _ change: Change, _ random: inout SplitMix64) -> (GrayImage, Mat3) {
        // The picture hangs one focal length in front of the camera.
        let f = 576.0, cx = 320.0, cy = 240.0, radians = Double.pi / 180
        let turn = Mat3(rotationVector: Vec3(0, 0, change.roll * radians)) * Mat3(rotationVector: Vec3(0, change.tilt * radians, 0))
        let (x, y, _) = turn.columns
        let camera = Mat3([f, 0, cx, 0, f, cy, 0, 0, 1]), flat = Mat3([1 / f, 0, -cx / f, 0, 1 / f, -cy / f, 0, 0, 1])
        let map = camera * Mat3(columns: x, y, Vec3(0, 0, 1 / change.zoom)) * flat, back = map.inverse!
        var out = GrayImage(width: width, height: height)
        for v in 0..<height {
            for u in 0..<width {
                var sum = 0.0
                for s in 0..<change.blur {
                    // Four samples per pixel, as a lens would.
                    for (dx, dy) in [(-0.25, -0.25), (0.25, -0.25), (-0.25, 0.25), (0.25, 0.25)] {
                        let p = back.project(Point2(Double(u) + dx + Double(s) - Double(change.blur - 1) / 2, Double(v) + dy))
                        let isInside = p.x >= 0 && p.y >= 0 && p.x <= Double(width - 1) && p.y <= Double(height - 1)
                        sum += isInside ? sample(a, p.x, p.y) : 110
                    }
                }
                let value = sum / Double(4 * change.blur) * change.light
                out[u, v] = UInt8(max(0, min(255, value + change.noise * random.gaussian() + 0.5)))
            }
        }
        return (out, map)
    }
}
