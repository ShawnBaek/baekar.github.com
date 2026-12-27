import BaekARCore
import Foundation

extension GrayImage {
    /// Separable [1 4 6 4 1] / 16 smoothing with replicated borders.
    func smoothed() -> GrayImage {
        let w = width, h = height
        guard w > 0, h > 0 else { return self }
        var rows = [UInt16](repeating: 0, count: w * h)
        var out = [UInt8](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { p in
            rows.withUnsafeMutableBufferPointer { r in
                for y in 0..<h {
                    let o = y * w
                    @inline(__always) func at(_ x: Int) -> UInt16 { UInt16(p[o + max(0, min(w - 1, x))]) }
                    @inline(__always) func edge(_ x: Int) -> UInt16 {
                        at(x - 2) + at(x + 2) + 4 * (at(x - 1) + at(x + 1)) + 6 * at(x)
                    }
                    for x in 0..<min(2, w) { r[o + x] = edge(x) }
                    if w > 4 {
                        for x in 2..<(w - 2) {
                            let i = o + x
                            let far: UInt16 = UInt16(p[i &- 2]) &+ UInt16(p[i &+ 2])
                            let near: UInt16 = UInt16(p[i &- 1]) &+ UInt16(p[i &+ 1])
                            r[i] = far &+ 4 &* near &+ 6 &* UInt16(p[i])
                        }
                    }
                    for x in max(0, w - 2)..<w { r[o + x] = edge(x) }
                }
                out.withUnsafeMutableBufferPointer { q in
                    for y in 0..<h {
                        let a = max(0, y - 2) * w, b = max(0, y - 1) * w, c = y * w
                        let d = min(h - 1, y + 1) * w, e = min(h - 1, y + 2) * w
                        for x in 0..<w {
                            let outer = UInt32(r[a + x]) &+ UInt32(r[e + x])
                            let inner = UInt32(r[b + x]) &+ UInt32(r[d + x])
                            q[c + x] = UInt8(truncatingIfNeeded: (outer &+ 4 &* inner &+ 6 &* UInt32(r[c + x]) &+ 128) >> 8)
                        }
                    }
                }
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// Smoothed and subsampled by two; pixel (x, y) is pixel (2x, 2y) here.
    func halved() -> GrayImage {
        let s = smoothed()
        let w = (width + 1) / 2, h = (height + 1) / 2
        let out = [UInt8](unsafeUninitializedCapacity: w * h) { out, count in
            s.pixels.withUnsafeBufferPointer { p in
                for y in 0..<h { for x in 0..<w { out[y * w + x] = p[2 * y * s.width + 2 * x] } }
            }
            count = w * h
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// Bilinear resize; pixel (x, y) of the result is (x * scale, y * scale) here.
    func shrunk(by scale: Double) -> GrayImage {
        let w = max(1, Int(Double(width - 1) / scale) + 1), h = max(1, Int(Double(height - 1) / scale) + 1)
        let columns = (0..<w).map { x -> (Int, Int, Int) in
            let s = Double(x) * scale, i = min(width - 1, Int(s))
            return (i, min(width - 1, i + 1), Int((s - Double(i)) * 256))
        }
        let out = [UInt8](unsafeUninitializedCapacity: w * h) { out, count in
            pixels.withUnsafeBufferPointer { p in
                columns.withUnsafeBufferPointer { columns in
                    for y in 0..<h {
                        let s = Double(y) * scale, i = min(height - 1, Int(s)), fy = Int((s - Double(i)) * 256)
                        let a = i * width, b = min(height - 1, i + 1) * width
                        for x in 0..<w {
                            let (l, r, fx) = columns[x]
                            let top = Int(p[a + l]) &* (256 &- fx) &+ Int(p[a + r]) &* fx
                            let bottom = Int(p[b + l]) &* (256 &- fx) &+ Int(p[b + r]) &* fx
                            out[y * w + x] = UInt8(truncatingIfNeeded: (top &* (256 &- fy) &+ bottom &* fy &+ 32768) >> 16)
                        }
                    }
                }
            }
            count = w * h
        }
        return GrayImage(width: w, height: h, pixels: out)
    }
}

/// Images halved repeatedly; level 0 is the original.
public struct ImagePyramid: Sendable {
    public let levels: [GrayImage]

    public init(_ image: GrayImage, levels count: Int) {
        var levels = [image]
        while levels.count < count, levels.last!.width >= 32, levels.last!.height >= 32 {
            levels.append(levels.last!.halved())
        }
        self.levels = levels
    }
}
