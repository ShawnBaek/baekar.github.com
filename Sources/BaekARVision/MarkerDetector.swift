import BaekARCore

/// A reference image prepared for tracking.
struct ReferenceMarker: Sendable {
    var name: String
    var outline: Quad
    var features: Features
    /// The marker at full size and halved repeatedly.
    var pyramid: ImagePyramid
    /// Well-textured points on the marker, strongest first.
    var points: [Point2]
}

struct TrackState: Sendable {
    var homography: Mat3
    var inliers: Int
    /// Frames since the marker was last seen.
    var unseen = 0
    /// The part of the marker, 0...1, that its matched points span. Corners far
    /// outside that part are extrapolated and can be badly off.
    var coverage = 1.0
    /// Middle of the matched points, in marker pixels.
    var center = Point2(0, 0)
}

/// Finds one marker in one frame. Holds no state, so markers can be searched
/// for in parallel.
struct MarkerDetector: Sendable {
    var minimumMatches: Int
    var minimumInliers: Int
    private let alignment = OpticalFlow(radius: 5, iterations: 10, maxResidual: 28)

    init(minimumMatches: Int, minimumInliers: Int) {
        self.minimumMatches = minimumMatches
        self.minimumInliers = minimumInliers
    }

    func detect(_ reference: ReferenceMarker, _ features: Features, _ gray: GrayImage, blur: [Mat3]) -> TrackState? {
        let matches = matchFeatures(reference.features, features)
        guard matches.count >= minimumMatches,
              let fit = Homography.fit(from: matches.map { reference.features.points[$0.query] },
                                       to: matches.map { features.points[$0.train] }, threshold: 3),
              fit.inliers.count >= minimumInliers,
              isPlausible(reference.outline.map(fit.homography.project), gray) else { return nil }
        // The marker image has the last word on whether this is the marker.
        return align(reference, fit.homography, gray, blur: blur, passes: 3)
    }

    func isPlausible(_ q: Quad, _ gray: GrayImage) -> Bool {
        let w = Double(gray.width), h = Double(gray.height)
        return q.points.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.x > -w && $0.x < 2 * w && $0.y > -h && $0.y < 2 * h }
            && q.isConvex && q.signedArea > 400
    }

    /// Marker points that land inside the frame, at least a few pixels apart
    /// there, strongest first.
    func visible(_ reference: ReferenceMarker, _ h: Mat3, _ gray: GrayImage, limit: Int, margin: Double) -> [Point2] {
        var taken = Set<Int>(), out: [Point2] = []
        for p in reference.points {
            let q = h.project(p)
            guard q.x >= margin, q.y >= margin, q.x < Double(gray.width) - margin, q.y < Double(gray.height) - margin else { continue }
            if taken.insert(Int(q.y / 5) * 65536 + Int(q.x / 5)).inserted {
                out.append(p)
                if out.count == limit { break }
            }
        }
        return out
    }

    /// Improves `h` by comparing the frame with the marker drawn under `h`.
    /// nil when the frame does not show the marker there.
    ///
    /// - Parameters:
    ///   - blur: moments of the exposure (`Intrinsics.blur`); the marker is
    ///     drawn with the same motion blur as the frame.
    ///   - levels: more of them find the marker from further away.
    func align(_ reference: ReferenceMarker, _ h: Mat3, _ gray: GrayImage, blur: [Mat3], passes: Int, levels: Int = 1) -> TrackState? {
        var h = h
        var used: [Point2] = []
        for _ in 0..<passes {
            let q = reference.outline.map(h.project), margin = 8.0
            let x0 = Int(max(0, (q.points.map { $0.x }.min()! - margin).rounded(.down)))
            let y0 = Int(max(0, (q.points.map { $0.y }.min()! - margin).rounded(.down)))
            let x1 = Int(min(Double(gray.width), q.points.map { $0.x }.max()! + margin))
            let y1 = Int(min(Double(gray.height), q.points.map { $0.y }.max()! + margin))
            guard x1 - x0 >= 24, y1 - y0 >= 24, let inverse = h.inverse else { return nil }
            let drawn = blur.isEmpty ? renderMarker(reference, inverse, x0, y0, x1 - x0, y1 - y0)
                : renderBlurred(reference, blur.compactMap { ($0 * h).inverse }, x0, y0, x1 - x0, y1 - y0)
            let seen = crop(gray, x0, y0, x1 - x0, y1 - y0)
            let origin = Point2(Double(x0), Double(y0))

            let points = visible(reference, h, gray, limit: 100, margin: 7)
            guard points.count >= minimumMatches else { return nil }
            let positions = points.map { h.project($0) - origin }
            let moved = alignment.track(positions, from: ImagePyramid(drawn, levels: levels), to: ImagePyramid(seen, levels: levels))
            var source: [Point2] = [], found: [Point2] = []
            for (point, position) in zip(points, moved) {
                if let position { source.append(point); found.append(position + origin) }
            }
            guard source.count >= minimumMatches, source.count * 3 >= points.count,
                  let fit = Homography.fit(from: source, to: found, threshold: 1.5, maxIterations: 300),
                  fit.inliers.count >= minimumMatches, fit.inliers.count * 2 >= source.count,
                  isPlausible(reference.outline.map(fit.homography.project), gray) else { return nil }
            h = Homography.refine(fit.homography, source, found, indices: fit.inliers, huberWidth: 0.4)
            used = fit.inliers.map { source[$0] }
        }
        guard isPlausible(reference.outline.map(h.project), gray), let first = used.first else { return nil }
        var low = first, high = first
        for p in used {
            low = Point2(min(low.x, p.x), min(low.y, p.y))
            high = Point2(max(high.x, p.x), max(high.y, p.y))
        }
        return TrackState(homography: h, inliers: used.count,
                          coverage: (high.x - low.x) * (high.y - low.y) / max(1, reference.outline.signedArea),
                          center: (low + high) * 0.5)
    }

    private func crop(_ g: GrayImage, _ x0: Int, _ y0: Int, _ w: Int, _ h: Int) -> GrayImage {
        var out = [UInt8]()
        out.reserveCapacity(w * h)
        for y in y0..<(y0 + h) { out += g.pixels[(y * g.width + x0)..<(y * g.width + x0 + w)] }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// The mean of the marker's pictures at several moments.
    private func renderBlurred(_ reference: ReferenceMarker, _ inverses: [Mat3], _ x0: Int, _ y0: Int, _ w: Int, _ h: Int) -> GrayImage {
        let pictures = parallelMap(inverses.count) { renderMarker(reference, inverses[$0], x0, y0, w, h).pixels }
        var sum = [UInt16](repeating: UInt16(pictures.count / 2), count: w * h)
        for p in pictures { for i in 0..<(w * h) { sum[i] &+= UInt16(p[i]) } }
        let count = UInt16(max(1, pictures.count))
        return GrayImage(width: w, height: h, pixels: sum.map { UInt8($0 / count) })
    }

    /// The marker as it appears in the frame region, from the pyramid level
    /// whose size is closest. Outside the marker the edge pixels repeat.
    private func renderMarker(_ reference: ReferenceMarker, _ inverse: Mat3, _ x0: Int, _ y0: Int, _ w: Int, _ h: Int) -> GrayImage {
        // Marker pixels per frame pixel, from the areas.
        let area = reference.outline.map { inverse.inverse?.project($0) ?? $0 }.signedArea
        let shrink = max(1, (reference.outline.signedArea / max(1, area)).squareRoot())
        let level = min(reference.pyramid.levels.count - 1, max(0, Int(log2(shrink).rounded())))
        let image = reference.pyramid.levels[level], scale = 1 / Double(1 << level)
        let m = Mat3(rows: Vec3(scale, 0, 0), Vec3(0, scale, 0), Vec3(0, 0, 1)) * inverse
        let maxX = Double(image.width - 1), maxY = Double(image.height - 1), iw = image.width
        let out = [UInt8](unsafeUninitializedCapacity: w * h) { out, count in
            image.pixels.withUnsafeBufferPointer { p in
                for y in 0..<h {
                    let fy = Double(y + y0)
                    var u = m.r0.x * Double(x0) + m.r0.y * fy + m.r0.z
                    var v = m.r1.x * Double(x0) + m.r1.y * fy + m.r1.z
                    var d = m.r2.x * Double(x0) + m.r2.y * fy + m.r2.z
                    for x in 0..<w {
                        let k = 1 / d
                        // max/min in this order also turn NaN into 0.
                        let sx = min(maxX, max(0, u * k)), sy = min(maxY, max(0, v * k))
                        let ix = min(image.width - 2, Int(sx)), iy = min(image.height - 2, Int(sy))
                        let a = Float(sx - Double(ix)), b = Float(sy - Double(iy))
                        let o = iy * iw + ix
                        let top = Float(p[o]) * (1 - a) + Float(p[o + 1]) * a
                        let bottom = Float(p[o + iw]) * (1 - a) + Float(p[o + iw + 1]) * a
                        out[y * w + x] = UInt8(top * (1 - b) + bottom * b + 0.5)
                        u += m.r0.x
                        v += m.r1.x
                        d += m.r2.x
                    }
                }
            }
            count = w * h
        }
        return GrayImage(width: w, height: h, pixels: out)
    }
}
