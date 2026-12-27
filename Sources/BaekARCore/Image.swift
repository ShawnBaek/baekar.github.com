import Foundation

/// 8-bit greyscale image, row-major, no padding.
public struct GrayImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width >= 0 && height >= 0 && pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: fill, count: width * height))
    }

    public subscript(x: Int, y: Int) -> UInt8 {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }
}

/// 8-bit RGB image, row-major, no padding.
public struct RGBImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width >= 0 && height >= 0 && pixels.count == width * height * 3)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, gray: UInt8 = 0) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: gray, count: width * height * 3))
    }

    public init(_ g: GrayImage) {
        var out = [UInt8]()
        out.reserveCapacity(g.pixels.count * 3)
        for v in g.pixels { out.append(v); out.append(v); out.append(v) }
        self.init(width: g.width, height: g.height, pixels: out)
    }

    /// BT.601 luma, the weights OpenCV and JPEG use.
    public var gray: GrayImage {
        let count = width * height
        let out = [UInt8](unsafeUninitializedCapacity: count) { out, initialized in
            pixels.withUnsafeBufferPointer { p in
                for i in 0..<count {
                    let r = Int(p[3 * i]), g = Int(p[3 * i + 1]), b = Int(p[3 * i + 2])
                    let sum: Int = r &* 19595 &+ g &* 38470 &+ b &* 7471
                    out[i] = UInt8(truncatingIfNeeded: (sum &+ 32768) >> 16)
                }
            }
            initialized = count
        }
        return GrayImage(width: width, height: height, pixels: out)
    }

    /// Area-averaging when shrinking, bilinear when enlarging.
    public func resized(width w: Int, height h: Int) -> RGBImage {
        if w == width && h == height { return self }
        let sx = Double(width) / Double(w), sy = Double(height) / Double(h)
        let columns = RGBImage.weights(source: width, target: w, scale: sx)
        let rows = RGBImage.weights(source: height, target: h, scale: sy)
        var out = [UInt8](repeating: 0, count: w * h * 3)
        var line = [Float](repeating: 0, count: w * 3)
        // Rows are resampled horizontally once and cached while in use.
        var cache: [Int: [Float]] = [:]
        pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                for i in 0..<line.count { line[i] = 0 as Float }
                let first = rows[y].first!.index
                cache = cache.filter { $0.key >= first }
                for (sourceY, weight) in rows[y] {
                    if cache[sourceY] == nil {
                        var r = [Float](repeating: 0, count: w * 3)
                        for x in 0..<w {
                            for (sourceX, wx) in columns[x] {
                                let s = (sourceY * width + sourceX) * 3
                                r[3 * x] += Float(p[s]) * wx
                                r[3 * x + 1] += Float(p[s + 1]) * wx
                                r[3 * x + 2] += Float(p[s + 2]) * wx
                            }
                        }
                        cache[sourceY] = r
                    }
                    let r = cache[sourceY]!
                    for i in 0..<line.count { line[i] += r[i] * weight }
                }
                for i in 0..<line.count { out[y * w * 3 + i] = UInt8(max(0, min(255, line[i] + 0.5))) }
            }
        }
        return RGBImage(width: w, height: h, pixels: out)
    }

    private static func weights(source: Int, target: Int, scale: Double) -> [[(index: Int, weight: Float)]] {
        (0..<target).map { i -> [(index: Int, weight: Float)] in
            if scale > 1 {
                let low = Double(i) * scale, high = min(Double(source), low + scale)
                return (Int(low)..<max(Int(low) + 1, min(source, Int(high.rounded(.up))))).map { s -> (index: Int, weight: Float) in
                    let cover = min(high, Double(s + 1)) - max(low, Double(s))
                    return (s, Float(cover / (high - low)))
                }
            }
            let c = max(0, min(Double(source - 1), (Double(i) + 0.5) * scale - 0.5))
            let a = Int(c), b = min(source - 1, a + 1), f = Float(c - Double(a))
            if a == b { return [(index: a, weight: Float(1))] }
            return [(index: a, weight: 1 - f), (index: b, weight: f)]
        }
    }

    public mutating func drawLine(_ a: Point2, _ b: Point2, color: (UInt8, UInt8, UInt8), thickness: Int = 1) {
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return }
        let steps = max(1, min(8192, Int(max(abs(a.x - b.x), abs(a.y - b.y)).rounded(.up))))
        let low = -(thickness - 1) / 2, high = thickness / 2
        for i in 0...steps {
            let p = a + (b - a) * (Double(i) / Double(steps))
            guard abs(p.x) < 1e6, abs(p.y) < 1e6 else { continue }
            let px = Int(p.x.rounded()), py = Int(p.y.rounded())
            for y in (py + low)...(py + high) where y >= 0 && y < height {
                for x in (px + low)...(px + high) where x >= 0 && x < width {
                    let o = (y * width + x) * 3
                    pixels[o] = color.0
                    pixels[o + 1] = color.1
                    pixels[o + 2] = color.2
                }
            }
        }
    }
}

extension GrayImage {
    /// Twice the size, interpolated between pixel centres.
    public func doubled() -> GrayImage {
        let w = width, h = height
        guard w > 0, h > 0 else { return self }
        let out = [UInt8](unsafeUninitializedCapacity: 4 * w * h) { out, count in
            pixels.withUnsafeBufferPointer { p in
                for y in 0..<(2 * h) {
                    // Weights 3:1 towards the nearer row and column.
                    let near = (y / 2) * w, far = min(h - 1, max(0, y & 1 == 0 ? y / 2 - 1 : y / 2 + 1)) * w
                    for x in 0..<w {
                        let left = max(0, x - 1), right = min(w - 1, x + 1)
                        let centre = 3 * (3 * Int(p[near + x]) + Int(p[far + x])) + 8
                        out[(y * w + x) * 2] = UInt8((centre + 3 * Int(p[near + left]) + Int(p[far + left])) >> 4)
                        out[(y * w + x) * 2 + 1] = UInt8((centre + 3 * Int(p[near + right]) + Int(p[far + right])) >> 4)
                    }
                }
            }
            count = 4 * w * h
        }
        return GrayImage(width: 2 * w, height: 2 * h, pixels: out)
    }
}
