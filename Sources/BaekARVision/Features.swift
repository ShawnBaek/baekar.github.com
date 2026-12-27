// Scale- and rotation-invariant binary features: FAST-9 corners (Rosten and
// Drummond 2006) ranked by the Harris measure, oriented by the intensity
// centroid, described by 256 steered intensity comparisons (the approach of
// ORB, Rublee et al. 2011). Written from the papers. It replaces the 2012
// engine's BRISK.

import BaekARCore

public struct Descriptor: Equatable, Sendable {
    public var a: UInt64, b: UInt64, c: UInt64, d: UInt64

    public init(a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0, d: UInt64 = 0) {
        (self.a, self.b, self.c, self.d) = (a, b, c, d)
    }

    @inline(__always)
    public func distance(to o: Descriptor) -> Int {
        (a ^ o.a).nonzeroBitCount &+ (b ^ o.b).nonzeroBitCount &+ (c ^ o.c).nonzeroBitCount &+ (d ^ o.d).nonzeroBitCount
    }
}

public struct Features: Sendable {
    /// In pixels of the full-size image.
    public var points: [Point2] = []
    public var descriptors: [Descriptor] = []
    /// Pyramid scale each feature was found at (1 = full size).
    public var scales: [Double] = []
    public var count: Int { points.count }

    public init(points: [Point2] = [], descriptors: [Descriptor] = [], scales: [Double] = []) {
        self.points = points
        self.descriptors = descriptors
        self.scales = scales
    }
}

public struct FeatureDetector: Sendable {
    public var maxFeatures: Int
    public var levels: Int
    public var scaleFactor: Double
    public var threshold: Int

    public init(maxFeatures: Int = 1500, levels: Int = 8, scaleFactor: Double = 1.2, threshold: Int = 12) {
        self.maxFeatures = maxFeatures
        self.levels = levels
        self.scaleFactor = scaleFactor
        self.threshold = threshold
    }

    private static let patchRadius = 15
    private static let border = 20
    private static let angleSteps = 60

    /// 256 point pairs drawn from a Gaussian around the centre, rotated in
    /// advance for each angle step: x0, y0, x1, y1 per pair.
    private static let patterns: [Int32] = {
        var random = SplitMix64(seed: 2012)
        var pairs: [(Double, Double, Double, Double)] = []
        func coordinate() -> Double {
            while true {
                let v = random.gaussian() * 6.2
                if abs(v) <= 13 { return v }
            }
        }
        while pairs.count < 256 {
            let p = (coordinate(), coordinate(), coordinate(), coordinate())
            // Comparisons over a very short distance carry mostly noise.
            if hypot(p.0 - p.2, p.1 - p.3) > 3, hypot(p.0, p.1) <= 14, hypot(p.2, p.3) <= 14 { pairs.append(p) }
        }
        var out: [Int32] = []
        for step in 0..<angleSteps {
            let angle = 2 * Double.pi * Double(step) / Double(angleSteps), c = cos(angle), s = sin(angle)
            for p in pairs {
                for (x, y) in [(p.0, p.1), (p.2, p.3)] {
                    let rx: Double = c * x - s * y, ry: Double = s * x + c * y
                    out.append(Int32(rx.rounded()))
                    out.append(Int32(ry.rounded()))
                }
            }
        }
        return out
    }()

    /// Half-width of the circular patch at each row.
    private static let circle: [Int] = (0...patchRadius).map {
        Int((Double(patchRadius * patchRadius - $0 * $0)).squareRoot().rounded())
    }

    public func detect(in image: GrayImage) -> Features {
        var levelImages: [(image: GrayImage, scale: Double)] = []
        for level in 0..<levels {
            let scale = pow(scaleFactor, Double(level))
            guard Double(min(image.width, image.height)) / scale > Double(2 * Self.border + 8) else { break }
            if level == 0 {
                levelImages.append((image, 1))
            } else {
                // Each level is resampled from the previous one.
                let previous = levelImages[level - 1]
                levelImages.append((previous.image.shrunk(by: scale / previous.scale), scale))
            }
        }
        let pyramid = levelImages
        let areas = pyramid.map { 1 / ($0.scale * $0.scale) }, total = areas.reduce(0, +)
        let parts = parallelMap(pyramid.count) { i in
            let quota = max(20, Int(Double(maxFeatures) * areas[i] / total))
            return detect(level: pyramid[i].image, scale: pyramid[i].scale, quota: quota)
        }
        return parts.reduce(into: Features()) {
            $0.points += $1.points
            $0.descriptors += $1.descriptors
            $0.scales += $1.scales
        }
    }

    /// Describes given corners as they would look from here and from farther
    /// away: at the levels `levels` of the pyramid. Leaves out what is too close to
    /// the edge. `index` tells which point each feature belongs to.
    func describe(_ points: [Point2], in image: GrayImage, levels: [Int]) -> (features: Features, index: [Int]) {
        var out = Features(), index: [Int] = []
        for level in levels {
            let scale = pow(scaleFactor, Double(level)), small = level == 0 ? image : image.shrunk(by: scale)
            var corners: [Corner] = []
            for (i, p) in points.enumerated() {
                let q = p * (1 / scale), x = Int(q.x.rounded()), y = Int(q.y.rounded())
                guard x >= Self.border, y >= Self.border, x < small.width - Self.border, y < small.height - Self.border else { continue }
                corners.append(Corner(x: x, y: y, score: 0, dx: q.x - Double(x), dy: q.y - Double(y)))
                index.append(i)
            }
            let part = describe(corners, in: small, scale: scale)
            out.points += part.points
            out.descriptors += part.descriptors
            out.scales += part.scales
        }
        return (out, index)
    }

    /// Like `detect`, after doubling the image. A descriptor then covers half
    /// the area, which tells apart far more places on a marker that is small in
    /// the frame. About four times the work.
    public func detectSmall(in image: GrayImage) -> Features {
        var detector = self
        detector.maxFeatures = 2 * maxFeatures
        var features = detector.detect(in: image.doubled())
        // Pixel centres: position p of the image is at 2p + 0.5 in the double.
        features.points = features.points.map { Point2(($0.x - 0.5) / 2, ($0.y - 0.5) / 2) }
        features.scales = features.scales.map { $0 / 2 }
        return features
    }

    private func detect(level image: GrayImage, scale: Double, quota: Int) -> Features {
        let corners = Self.fastCorners(image, threshold: threshold, border: Self.border)
        return describe(Self.spread(corners, quota: quota, width: image.width, height: image.height), in: image, scale: scale)
    }

    private func describe(_ selected: [Corner], in image: GrayImage, scale: Double) -> Features {
        let smooth = image.smoothed()
        var out = Features()
        out.points.reserveCapacity(selected.count)
        out.descriptors.reserveCapacity(selected.count)
        let w = image.width
        image.pixels.withUnsafeBufferPointer { p in
            smooth.pixels.withUnsafeBufferPointer { s in
                Self.patterns.withUnsafeBufferPointer { patterns in
                    for corner in selected {
                        let centre = corner.y * w + corner.x
                        // Direction from the corner to its patch's intensity centroid.
                        var mx = 0, my = 0
                        for v in -Self.patchRadius...Self.patchRadius {
                            let half = Self.circle[abs(v)]
                            var sum = 0
                            for u in -half...half {
                                let value = Int(p[centre + v * w + u])
                                mx &+= u &* value
                                sum &+= value
                            }
                            my += v * sum
                        }
                        let turn = atan2(Double(my), Double(mx)) / (2 * Double.pi)
                        var step = Int((turn * Double(Self.angleSteps)).rounded())
                        step = (step + Self.angleSteps) % Self.angleSteps
                        out.descriptors.append(Self.describe(s, centre, w, patterns, step * 1024))
                        out.points.append(Point2((Double(corner.x) + corner.dx) * scale, (Double(corner.y) + corner.dy) * scale))
                        out.scales.append(scale)
                    }
                }
            }
        }
        return out
    }

    @inline(__always)
    private static func describe(_ s: UnsafeBufferPointer<UInt8>, _ centre: Int, _ w: Int,
                                 _ patterns: UnsafeBufferPointer<Int32>, _ offset: Int) -> Descriptor {
        @inline(__always) func word(_ index: Int) -> UInt64 {
            var bits: UInt64 = 0
            var o = offset + index * 256
            for _ in 0..<64 {
                let first = s[centre &+ Int(patterns[o + 1]) &* w &+ Int(patterns[o])]
                let second = s[centre &+ Int(patterns[o + 3]) &* w &+ Int(patterns[o + 2])]
                bits = bits << 1 | (first < second ? 1 : 0)
                o &+= 4
            }
            return bits
        }
        return Descriptor(a: word(0), b: word(1), c: word(2), d: word(3))
    }

    struct Corner {
        var x: Int
        var y: Int
        var score: Float
        var dx = 0.0
        var dy = 0.0
    }

    /// Corners where nine contiguous pixels on the radius-3 circle are all
    /// brighter or all darker than the centre, local maxima of the Harris
    /// measure in 3x3, with sub-pixel offsets.
    static func fastCorners(_ image: GrayImage, threshold: Int, border: Int) -> [Corner] {
        let w = image.width, h = image.height
        guard w > 2 * border, h > 2 * border else { return [] }
        let circle: [(Int, Int)] = [(0, -3), (1, -3), (2, -2), (3, -1), (3, 0), (3, 1), (2, 2), (1, 3),
                    (0, 3), (-1, 3), (-2, 2), (-3, 1), (-3, 0), (-3, -1), (-2, -2), (-1, -3)]
        let ring: [Int] = circle.map { $0.1 * w + $0.0 }
        var scores = [Float](repeating: 0, count: w * h)
        var found: [Int] = []
        image.pixels.withUnsafeBufferPointer { p in
            ring.withUnsafeBufferPointer { ring in
                scores.withUnsafeMutableBufferPointer { scores in
                    for y in border..<(h - border) {
                        for x in border..<(w - border) {
                            let i = y &* w &+ x
                            let high = Int(p[i]) &+ threshold, low = Int(p[i]) &- threshold
                            // Nine contiguous pixels always cover two of the four
                            // compass points, and at least one of any opposite pair.
                            let n = Int(p[i &+ ring[0]]), s = Int(p[i &+ ring[8]])
                            if n <= high && n >= low && s <= high && s >= low { continue }
                            let e = Int(p[i &+ ring[4]]), o = Int(p[i &+ ring[12]])
                            if e <= high && e >= low && o <= high && o >= low { continue }
                            var bright: UInt32 = 0, dark: UInt32 = 0
                            for k in 0..<16 {
                                let v = Int(p[i &+ ring[k]])
                                if v > high { bright |= 1 << UInt32(k) } else if v < low { dark |= 1 << UInt32(k) }
                            }
                            if hasNine(bright) || hasNine(dark) {
                                let score = harris(p, i, w)
                                if score > 0 {
                                    scores[i] = score
                                    found.append(i)
                                }
                            }
                        }
                    }
                }
            }
        }
        return scores.withUnsafeBufferPointer { s in
            image.pixels.withUnsafeBufferPointer { p in
                found.compactMap { i in
                    let v = s[i]
                    guard v > s[i - w - 1], v > s[i - w], v > s[i - w + 1], v > s[i - 1],
                          v >= s[i + 1], v >= s[i + w - 1], v >= s[i + w], v >= s[i + w + 1] else { return nil }
                    // Parabola through the measure on either side.
                    func offset(_ step: Int) -> Double {
                        let a = Double(harris(p, i - step, w)), b = Double(v), c = Double(harris(p, i + step, w))
                        let curve = a - 2 * b + c
                        return curve < 0 ? max(-0.5, min(0.5, 0.5 * (a - c) / curve)) : 0
                    }
                    return Corner(x: i % w, y: i / w, score: v, dx: offset(1), dy: offset(w))
                }
            }
        }
    }

    @inline(__always)
    private static func hasNine(_ bits: UInt32) -> Bool {
        guard bits.nonzeroBitCount >= 9 else { return false }
        var m = bits | bits << 16
        m &= m >> 1  // runs of 2
        m &= m >> 2  // 4
        m &= m >> 4  // 8
        // Runs of 9 = a run of 8 followed by one more bit.
        return m & ((bits | bits << 16) >> 8) != 0
    }

    /// Harris corner measure over a 7x7 window.
    @inline(__always)
    private static func harris(_ p: UnsafeBufferPointer<UInt8>, _ centre: Int, _ w: Int) -> Float {
        var xx = 0, yy = 0, xy = 0
        for v in -3...3 {
            var i = centre &+ v &* w &- 3
            for _ in 0..<7 {
                let nw = Int(p[i &- w &- 1]), ne = Int(p[i &- w &+ 1]), sw = Int(p[i &+ w &- 1]), se = Int(p[i &+ w &+ 1])
                let across: Int = Int(p[i &+ 1]) &- Int(p[i &- 1]), down: Int = Int(p[i &+ w]) &- Int(p[i &- w])
                let gx: Int = across &* 2 &+ (ne &- nw) &+ (se &- sw)
                let gy: Int = down &* 2 &+ (sw &- nw) &+ (se &- ne)
                xx &+= gx &* gx
                yy &+= gy &* gy
                xy &+= gx &* gy
                i &+= 1
            }
        }
        let a = Float(xx) * 1e-4, b = Float(yy) * 1e-4, c = Float(xy) * 1e-4
        return a * b - c * c - 0.04 * (a + b) * (a + b)
    }

    /// The strongest corners, spread over the image: each round takes the
    /// next strongest corner of every grid cell.
    static func spread(_ corners: [Corner], quota: Int, width: Int, height: Int) -> [Corner] {
        guard corners.count > quota else { return corners }
        let cell = 32, columns = width / cell + 1
        var cells = [[Corner]](repeating: [], count: columns * (height / cell + 1))
        for c in corners { cells[c.y / cell * columns + c.x / cell].append(c) }
        for i in cells.indices { cells[i].sort { $0.score > $1.score } }
        var out: [Corner] = [], round = 0
        while out.count < quota {
            let candidates = cells.compactMap { round < $0.count ? $0[round] : nil }.sorted { $0.score > $1.score }
            if candidates.isEmpty { break }
            out += candidates.prefix(quota - out.count)
            round += 1
        }
        return out
    }
}

public struct Match: Equatable, Sendable {
    public var query: Int
    public var train: Int
    public var distance: Int

    public init(query: Int, train: Int, distance: Int) {
        self.query = query
        self.train = train
        self.distance = distance
    }
}

/// For each query descriptor the nearest train descriptor, kept when it is
/// clearly nearer than the second nearest at a different place and within
/// `maxDistance` bits.
public func matchFeatures(_ query: Features, _ train: Features, ratio: Double = 0.8, maxDistance: Int = 70) -> [Match] {
    var out: [Match] = []
    query.descriptors.withUnsafeBufferPointer { q in
        train.descriptors.withUnsafeBufferPointer { t in
            train.points.withUnsafeBufferPointer { points in
                for i in 0..<q.count {
                    let d = q[i]
                    var best = 257, second = 257, index = -1
                    for j in 0..<t.count {
                        let distance = d.distance(to: t[j])
                        if distance < best {
                            // The same corner found at the neighbouring scale is
                            // not a competing match.
                            if index < 0 || points[index].distance(to: points[j]) > 4 { second = best }
                            best = distance
                            index = j
                        } else if distance < second, points[index].distance(to: points[j]) > 4 {
                            second = distance
                        }
                    }
                    if index >= 0, best <= maxDistance, Double(best) < ratio * Double(second) {
                        out.append(Match(query: i, train: index, distance: best))
                    }
                }
            }
        }
    }
    return out
}
