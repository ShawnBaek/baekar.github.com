import BaekARCore
import BaekARVision
import Foundation

/// Finds and describes points with a trained network: XFeat (Potje et al., CVPR
/// 2024). Recognizes them from more directions and in worse light than
/// `FeatureDetector`, but takes several times as long and does not know pictures
/// that are turned by more than about 30 degrees. Only for measuring: in
/// `SpatialMemory` it recognized fewer places than `FeatureDetector` (README).
/// `tools/models/convert_xfeat.py` makes the network file.
public struct LearnedFeatureDetector: Sendable {
    public var maxFeatures: Int
    /// How sure the network must be that something is a point, 0 to 1.
    public var threshold: Float
    private let network: NeuralNetwork
    private static let length = 64

    /// Four sets of 64 directions at right angles to each other. The sides on which
    /// a description lies become its 256 bits: the share of bits in which two
    /// differ is the angle between them, as a part of half a turn (Charikar 2002).
    private static let directions: [Float] = {
        var random = SplitMix64(seed: 2024), out: [Float] = []
        for _ in 0..<4 {
            var set: [[Double]] = []
            while set.count < length {
                var v = (0..<length).map { _ in random.gaussian() }
                for u in set {
                    var dot = 0.0
                    for k in 0..<length { dot += u[k] * v[k] }
                    for k in 0..<length { v[k] -= dot * u[k] }
                }
                var sum = 0.0
                for x in v { sum += x * x }
                set.append(v.map { $0 / sum.squareRoot() })
            }
            for v in set { out += v.map { Float($0) } }
        }
        return out
    }()

    /// - Parameter network: of the file `convert_xfeat.py` writes.
    public init(network: NeuralNetwork, maxFeatures: Int = 1000, threshold: Float = 0.05) {
        self.network = network
        self.maxFeatures = maxFeatures
        self.threshold = threshold
    }

    /// Nil when the image is smaller than 32 pixels or the network is another one.
    public func detect(in image: GrayImage) -> Features? {
        // The network halves the picture five times.
        let w = image.width / 32 * 32, h = image.height / 32 * 32
        guard w > 0, h > 0 else { return nil }
        let full = Tensor(image), input = w == image.width && h == image.height ? full : full.resized(height: h, width: w)
        guard let out = network.run(input), out.count == 3, out[0].channels == Self.length, out[1].channels == 65, out[2].channels == 1,
              out.allSatisfy({ $0.width == w / 8 && $0.height == h / 8 }) else { return nil }
        let heat = Self.heat(out[1])
        var found: [(x: Int, y: Int, score: Float)] = []
        heat.withUnsafeBufferPointer { heat in
            for y in 0..<h {
                for x in 0..<w {
                    let v = heat[y * w + x]
                    guard v > threshold, Self.isPeak(heat, x, y, w, h) else { continue }
                    let score = v * Self.linear(out[2], Self.position(Double(x), w), Self.position(Double(y), h))
                    if score > 0 { found.append((x, y, score)) }
                }
            }
        }
        found.sort { $0.score > $1.score }
        let unit = Self.unit(out[0]), across = Double(image.width) / Double(w), down = Double(image.height) / Double(h)
        let all = found.prefix(maxFeatures).map { Point2(Double($0.x) * across, Double($0.y) * down) }
        let descriptors = all.map { Self.bits(Self.cubic(unit, Self.position($0.x / across, w), Self.position($0.y / down, h))) }
        return Features(points: all, descriptors: descriptors, scales: [Double](repeating: 1, count: all.count))
    }

    private static func bits(_ v: [Float]) -> Descriptor {
        func word(_ set: Int) -> UInt64 {
            var out: UInt64 = 0
            for d in 0..<length {
                var sum: Float = 0
                for k in 0..<length { sum += directions[(set * length + d) * length + k] * v[k] }
                out = out << 1 | (sum > 0 ? 1 : 0)
            }
            return out
        }
        return Descriptor(a: word(0), b: word(1), c: word(2), d: word(3))
    }

    /// Where a pixel lies in the eight times smaller map, as in training.
    private static func position(_ x: Double, _ size: Int) -> Float { Float(x / Double(size - 1) * Double(size / 8) - 0.5) }

    /// The chance of a point at every pixel. Channel 64 means "none in this square".
    private static func heat(_ a: Tensor) -> [Float] {
        let w = a.width * 8
        var out = [Float](repeating: 0, count: a.width * a.height * 64)
        for y in 0..<a.height {
            for x in 0..<a.width {
                let k = (y * a.width + x) * 65
                var top = a.values[k]
                for c in 1..<65 { top = max(top, a.values[k + c]) }
                // Nearly every square is empty or has one point: skip what cannot matter.
                var sum: Float = 0, e = [Float](repeating: 0, count: 65)
                for c in 0..<65 where a.values[k + c] > top - 12 {
                    e[c] = exp(a.values[k + c] - top)
                    sum += e[c]
                }
                for c in 0..<64 { out[(y * 8 + c / 8) * w + x * 8 + c % 8] = e[c] / sum }
            }
        }
        return out
    }

    /// The largest value within two pixels.
    @inline(__always)
    private static func isPeak(_ heat: UnsafeBufferPointer<Float>, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> Bool {
        let v = heat[y * w + x]
        for j in max(0, y - 2)...min(h - 1, y + 2) { for i in max(0, x - 2)...min(w - 1, x + 2) where heat[j * w + i] > v { return false } }
        return true
    }

    private static func linear(_ a: Tensor, _ x: Float, _ y: Float) -> Float {
        let x = max(0, min(Float(a.width - 1), x)), y = max(0, min(Float(a.height - 1), y)), i = Int(x), j = Int(y)
        let u = x - Float(i), v = y - Float(j), right = min(a.width - 1, i + 1), below = min(a.height - 1, j + 1) * a.width
        let top = a.values[j * a.width + i] * (1 - u) + a.values[j * a.width + right] * u
        let bottom = a.values[below + i] * (1 - u) + a.values[below + right] * u
        return top * (1 - v) + bottom * v
    }

    /// Every position's channels made length 1.
    private static func unit(_ a: Tensor) -> Tensor {
        var out = a
        out.values.withUnsafeMutableBufferPointer { v in
            for i in stride(from: 0, to: v.count, by: length) { scaleToUnit(v.baseAddress! + i) }
        }
        return out
    }

    private static func scaleToUnit(_ v: UnsafeMutablePointer<Float>) {
        var sum: Float = 0
        for k in 0..<length { sum += v[k] * v[k] }
        let scale = 1 / max(1e-12, sum.squareRoot())
        for k in 0..<length { v[k] *= scale }
    }

    private static func cubic(_ a: Tensor, _ x: Float, _ y: Float) -> [Float] {
        func weights(_ t: Float) -> [Float] {
            func near(_ d: Float) -> Float { ((1.25 * d - 2.25) * d) * d + 1 }
            func far(_ d: Float) -> Float { ((-0.75 * d + 3.75) * d - 6) * d + 3 }
            return [far(1 + t), near(t), near(1 - t), far(2 - t)]
        }
        let i = Int(x.rounded(.down)), j = Int(y.rounded(.down)), wx = weights(x - Float(i)), wy = weights(y - Float(j))
        var out = [Float](repeating: 0, count: length)
        out.withUnsafeMutableBufferPointer { out in
            let o = out.baseAddress!
            a.values.withUnsafeBufferPointer { v in
                for n in 0..<4 {
                    for m in 0..<4 {
                        let row = max(0, min(a.height - 1, j - 1 + n)), column = max(0, min(a.width - 1, i - 1 + m))
                        let p = v.baseAddress! + (row * a.width + column) * length, weight = wx[m] * wy[n]
                        for k in 0..<length { o[k] += p[k] * weight }
                    }
                }
            }
        }
        return out
    }
}

/// Pairs that are each other's nearest, within `maxDistance` bits. For learned
/// features, where the second nearest tells little.
func matchMutually(_ query: Features, _ train: Features, maxDistance: Int = 50) -> [Match] {
    var nearest = [(index: Int, distance: Int)](repeating: (-1, 257), count: train.count), out: [Match] = []
    for i in 0..<query.count {
        var best = 257, index = -1
        for j in 0..<train.count {
            let d = query.descriptors[i].distance(to: train.descriptors[j])
            if d < best { (best, index) = (d, j) }
            if d < nearest[j].distance { nearest[j] = (i, d) }
        }
        if index >= 0, best <= maxDistance { out.append(Match(query: i, train: index, distance: best)) }
    }
    return out.filter { nearest[$0.train].index == $0.query }
}
