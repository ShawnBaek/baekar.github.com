import BaekAR

/// Draws without a GPU or a window: for servers, tests and screenshots.
public enum SoftwareRenderer {
    public static func draw(_ commands: [DrawCommand], contents: [Int: RGBImage], on frame: RGBImage) -> RGBImage {
        var out = frame
        for command in commands {
            switch command {
            case .line(let a, let b, let color, let width):
                out.drawLine(a, b, color: (color.r, color.g, color.b), thickness: width)
            case .image(let id, let corners, _):
                if let image = contents[id] { draw(image, at: corners, on: &out) }
            }
        }
        return out
    }

    private static func draw(_ image: RGBImage, at q: Quad, on out: inout RGBImage) {
        guard image.width > 1, image.height > 1,
              let h = Homography.mapping(q, to: Quad(imageWidth: image.width, height: image.height)) else { return }
        let xs = q.points.map(\.x), ys = q.points.map(\.y)
        let x0 = Int(max(0, xs.min()!)), x1 = Int(min(Double(out.width - 1), xs.max()!))
        let y0 = Int(max(0, ys.min()!)), y1 = Int(min(Double(out.height - 1), ys.max()!))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let p = h.project(Point2(Double(x), Double(y)))
                guard p.x >= 0, p.y >= 0, p.x <= Double(image.width - 1), p.y <= Double(image.height - 1) else { continue }
                let s = (Int(p.y + 0.5) * image.width + Int(p.x + 0.5)) * 3, d = (y * out.width + x) * 3
                for c in 0..<3 { out.pixels[d + c] = image.pixels[s + c] }
            }
        }
    }
}
