import BaekARCore

/// Finds the 21 joints of one hand in camera pictures, where the system has no
/// hand detection of its own: on Android and Linux. Runs the networks of MediaPipe
/// Hands (Zhang et al. 2020) on the CPU.
///
///     let tracker = HandTracker(model)          // the file convert_hand.py writes
///     let hand = tracker?.update(image)         // nil while there is no hand
///
/// A palm is searched in the whole picture only while no hand is known; after
/// that the joints of the last picture say where to look. Use an instance from
/// one thread at a time.
public final class HandTracker {
    /// How sure the networks must be, 0 to 1.
    public var threshold = 0.5
    private let palms: NeuralNetwork, joints: NeuralNetwork
    private var area: Area?

    /// A square part of the picture, turned so that the fingers point up.
    struct Area {
        var centre: Point2
        var size: Double
        /// Clockwise, in radians.
        var angle: Double

        /// From the square, 0 to 1 each way, to pixels.
        func pixel(_ x: Double, _ y: Double) -> Point2 {
            let u = (x - 0.5) * size, v = (y - 0.5) * size, c = cos(angle), s = sin(angle)
            return Point2(centre.x + u * c - v * s, centre.y + u * s + v * c)
        }
    }

    /// Nil when the bytes are not the two networks.
    public init?(_ model: [UInt8]) {
        var at = 0
        guard let palms = NeuralNetwork(model, at: &at), let joints = NeuralNetwork(model, at: &at), at == model.count,
              palms.inputChannels == 3, joints.inputChannels == 3 else { return nil }
        self.palms = palms
        self.joints = joints
    }

    public func update(_ image: RGBImage) -> HandLandmarks? {
        guard image.width > 1, image.height > 1 else { return nil }
        if let known = area {
            area = nil
            if let hand = locate(known, image) { return hand }
        }
        guard let palm = findPalm(image) else { return nil }
        return locate(palm, image)
    }

    /// Forget the hand, for example when the camera was switched.
    public func reset() { area = nil }

    // MARK: Palm

    private static let palmSide = 192

    private func findPalm(_ image: RGBImage) -> Area? {
        let side = Double(max(image.width, image.height)), centre = Point2(Double(image.width) / 2 - 0.5, Double(image.height) / 2 - 0.5)
        let whole = Area(centre: centre, size: side, angle: 0)
        // Scores and boxes of two grids: 24 x 24 with 2 guesses each, 12 x 12 with 6.
        guard let out = palms.run(Self.cut(whole, from: image, side: Self.palmSide)), out.count == 4 else { return nil }
        let grids = [(boxes: out[0], scores: out[2]), (boxes: out[1], scores: out[3])]
        var best = -Float.infinity, found: (numbers: [Double], x: Double, y: Double)?
        for grid in grids {
            guard grid.boxes.channels == grid.scores.channels * 18, grid.boxes.width == grid.scores.width, grid.boxes.height == grid.scores.height else { return nil }
            for (i, score) in grid.scores.values.enumerated() where score > best {
                best = score
                let cell = i / grid.scores.channels, w = grid.scores.width
                found = (grid.boxes.values[i * 18..<i * 18 + 18].map { Double($0) / Double(Self.palmSide) },
                         (Double(cell % w) + 0.5) / Double(w), (Double(cell / w) + 0.5) / Double(grid.scores.height))
            }
        }
        guard let (n, x, y) = found, 1 / (1 + exponential(-best)) > Float(threshold) else { return nil }
        // Box: middle and size; then seven points, first the wrist, third the
        // joint where the middle finger starts.
        let wrist = whole.pixel(x + n[4], y + n[5]), finger = whole.pixel(x + n[8], y + n[9])
        let size = max(n[2], n[3]) * side, angle = Self.angle(from: wrist, to: finger)
        // The palm is in the lower half of the hand.
        return Area(centre: Self.moved(whole.pixel(x + n[0], y + n[1]), up: 0.5 * size, angle), size: 2.6 * size, angle: angle)
    }

    // MARK: Joints

    private func locate(_ area: Area, _ image: RGBImage) -> HandLandmarks? {
        guard let out = joints.run(Self.cut(area, from: image, side: 224)), out.count == 4, out[0].values.count == 63, let sure = out[1].values.first,
              sure > Float(threshold) else { return nil }
        let points = (0..<21).map { area.pixel(Double(out[0].values[3 * $0]) / 224, Double(out[0].values[3 * $0 + 1]) / 224) }
        self.area = Self.next(points)
        var hand = HandLandmarks(joints: [:])
        for (i, p) in points.enumerated() { hand.joints[HandJoint(rawValue: i)!] = .init(position: p, confidence: Double(sure)) }
        return hand
    }

    /// Where the hand will be in the next picture: around the palm and the lower
    /// parts of the fingers, which move less than the tips.
    static func next(_ p: [Point2]) -> Area {
        let middle = (p[6] + p[14]) * 0.25 + p[10] * 0.5, angle = angle(from: p[0], to: middle), c = cos(angle), s = sin(angle)
        var low = Point2(.infinity, .infinity), high = Point2(-.infinity, -.infinity)
        for i in [0, 1, 2, 3, 5, 6, 9, 10, 13, 14, 17, 18] {
            let x = p[i].x * c + p[i].y * s, y = p[i].y * c - p[i].x * s
            low = Point2(min(low.x, x), min(low.y, y))
            high = Point2(max(high.x, x), max(high.y, y))
        }
        let x = (low.x + high.x) / 2, y = (low.y + high.y) / 2, size = max(high.x - low.x, high.y - low.y)
        return Area(centre: moved(Point2(x * c - y * s, x * s + y * c), up: 0.1 * (high.y - low.y), angle), size: 2 * size, angle: angle)
    }

    /// The turn after which `b` is straight above `a`.
    private static func angle(from a: Point2, to b: Point2) -> Double { atan2(b.x - a.x, a.y - b.y) }

    private static func moved(_ p: Point2, up distance: Double, _ angle: Double) -> Point2 {
        Point2(p.x + distance * sin(angle), p.y - distance * cos(angle))
    }

    /// The square as the networks expect it: red, green, blue from 0 to 1, black
    /// outside the picture.
    private static func cut(_ area: Area, from image: RGBImage, side: Int) -> Tensor {
        let step = 1 / Double(side), w = image.width, h = image.height
        // Several samples per pixel when it gets much smaller.
        let n = max(1, min(4, Int((area.size * step).rounded())))
        return Tensor(side, side, 3) { out in
            image.pixels.withUnsafeBufferPointer { p in
                let start = area.pixel(0, 0), right = area.pixel(1, 0) - start, down = area.pixel(0, 1) - start
                let share = Float(1) / Float(255 * n * n), part = step / Double(n)
                for y in 0..<side {
                    for x in 0..<side {
                        var sum = SIMD4<Float>.zero
                        for j in 0..<n {
                            for i in 0..<n {
                                let u = Double(x) * step + (Double(i) + 0.5) * part, v = Double(y) * step + (Double(j) + 0.5) * part
                                let q = start + right * u + down * v
                                guard q.x > -0.5, q.y > -0.5, q.x < Double(w) - 0.5, q.y < Double(h) - 0.5 else { continue }
                                let qx = max(0, min(Double(w) - 1.001, q.x)), qy = max(0, min(Double(h) - 1.001, q.y))
                                let x0 = Int(qx), y0 = Int(qy), fx = Float(qx - Double(x0)), fy = Float(qy - Double(y0)), o = 3 * (y0 * w + x0)
                                @inline(__always) func at(_ o: Int) -> SIMD4<Float> { SIMD4(Float(p[o]), Float(p[o + 1]), Float(p[o + 2]), 0) }
                                let top = at(o) + (at(o + 3) - at(o)) * fx, bottom = at(o + 3 * w) + (at(o + 3 * w + 3) - at(o + 3 * w)) * fx
                                sum += top + (bottom - top) * fy
                            }
                        }
                        let k = 3 * (y * side + x)
                        out[k] = sum.x * share
                        out[k + 1] = sum.y * share
                        out[k + 2] = sum.z * share
                    }
                }
            }
        }
    }
}
