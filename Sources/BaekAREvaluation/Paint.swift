import BaekARCore
import BaekARVision

/// Draws `source` so that its corner pixels land on `quad`. Bilinear.
public func paint(_ source: RGBImage, on target: inout RGBImage, at quad: Quad) {
    let outline = Quad(imageWidth: source.width, height: source.height)
    guard let inverse = Homography.mapping(quad, to: outline) else { return }
    let xs = quad.points.map(\.x), ys = quad.points.map(\.y)
    let x0 = Int(max(0, xs.min()!.rounded(.down))), x1 = Int(min(Double(target.width - 1), xs.max()!.rounded(.up)))
    let y0 = Int(max(0, ys.min()!.rounded(.down))), y1 = Int(min(Double(target.height - 1), ys.max()!.rounded(.up)))
    guard x0 <= x1, y0 <= y1 else { return }
    let maxX = Double(source.width - 1), maxY = Double(source.height - 1), tw = target.width, sw = source.width
    source.pixels.withUnsafeBufferPointer { s in
        target.pixels.withUnsafeMutableBufferPointer { t in
            for y in y0...y1 {
                for x in x0...x1 {
                    let p = inverse.project(Point2(Double(x), Double(y)))
                    guard p.x >= 0, p.y >= 0, p.x <= maxX, p.y <= maxY else { continue }
                    let ix = min(sw - 2, Int(p.x)), iy = min(source.height - 2, Int(p.y))
                    let a = p.x - Double(ix), b = p.y - Double(iy)
                    let o = (iy * sw + ix) * 3, q = (y * tw + x) * 3
                    for c in 0..<3 {
                        let top = Double(s[o + c]) * (1 - a) + Double(s[o + 3 + c]) * a
                        let bottom = Double(s[o + 3 * sw + c]) * (1 - a) + Double(s[o + 3 * sw + 3 + c]) * a
                        t[q + c] = UInt8(top * (1 - b) + bottom * b + 0.5)
                    }
                }
            }
        }
    }
}
