import BaekARCore
import Foundation

/// A virtual 640x480 camera looking at moving marker images. It knows where
/// every marker is, so trackers can be scored without a camera. The motion is
/// the same as in the C++ engine's synthetic source.
public final class SyntheticFrameSource: FrameSource {
    public let name: String
    public let intrinsics: Intrinsics
    private let markers: [RGBImage]
    private let background: RGBImage
    private var index = 0
    private let noise: Double
    private var random = SplitMix64(seed: 7)

    /// - Parameter noise: standard deviation of added sensor noise, grey levels.
    public init(markers: [RGBImage], width: Int = 640, height: Int = 480, noise: Double = 0) {
        precondition(!markers.isEmpty)
        self.markers = markers
        self.noise = noise
        name = "synthetic camera (\(markers.count) marker\(markers.count == 1 ? "" : "s"))"
        intrinsics = Intrinsics(fx: 0.9 * Double(width), fy: 0.9 * Double(width), cx: Double(width) / 2, cy: Double(height) / 2,
                                width: width, height: height)
        var b = RGBImage(width: width, height: height, gray: 207)
        for x in stride(from: 0, to: width, by: 40) {
            b.drawLine(Point2(Double(x), 0), Point2(Double(x), Double(height - 1)), color: (194, 194, 194))
        }
        for y in stride(from: 0, to: height, by: 40) {
            b.drawLine(Point2(0, Double(y)), Point2(Double(width - 1), Double(y)), color: (194, 194, 194))
        }
        background = b
    }

    public func next() -> Frame? {
        let time = Double(index) * 0.045
        index += 1
        var image = background
        var truth: [Quad] = [], camera: Pose?
        let count = markers.count, single = count == 1
        let columns = single ? 1 : Int((Double(count) * 4 / 3).squareRoot().rounded(.up))
        let rows = (count + columns - 1) / columns
        let columnSpacing = single ? 0 : 5.20 / Double(columns), rowSpacing = single ? 0 : 4.00 / Double(rows)
        let tallest = single ? 1.70 : min(1.45, rowSpacing * 0.78)
        for (i, marker) in markers.enumerated() {
            let n = Double(i), phase = n * 1.73, aspect = Double(marker.width) / Double(marker.height)
            let height = single ? tallest : min(tallest, columnSpacing * 0.88 / aspect), width = height * aspect
            let baseX = (Double(i % columns) - Double(columns - 1) / 2) * columnSpacing
            let baseY = (Double(i / columns) - Double(rows - 1) / 2) * rowSpacing
            let roll = 0.34 * sin(time * (0.72 + n * 0.03) + phase)
            let pitch = 0.24 * sin(time * (0.94 + n * 0.04) + 0.4 + phase)
            let yaw = 0.28 * cos(time * (0.61 + n * 0.05) + phase)
            let rotation = Mat3(rotationVector: Vec3(0, 0, roll)) * Mat3(rotationVector: Vec3(0, yaw, 0))
                * Mat3(rotationVector: Vec3(pitch, 0, 0))
            let pose = Pose(rotation, Vec3(baseX + (single ? 0.52 : 0.14) * sin(time * 0.63 + phase),
                                           baseY + (single ? 0.34 : 0.10) * sin(time * 0.91 + 1 + phase),
                                           (single ? 5.10 : 5.65) + (single ? 1.05 : 0.35) * sin(time * 0.51 + phase)))
            let quad = Quad(Point2(-width / 2, -height / 2), Point2(width / 2, -height / 2),
                            Point2(width / 2, height / 2), Point2(-width / 2, height / 2))
                .map { intrinsics.project(pose.apply(Vec3($0.x, $0.y, 0))) }
            paint(marker, on: &image, at: quad)
            truth.append(quad)
            if i == 0 { camera = pose.inverse }
        }
        if noise > 0 {
            for i in image.pixels.indices {
                image.pixels[i] = UInt8(max(0, min(255, Double(image.pixels[i]) + noise * random.gaussian() + 0.5)))
            }
        }
        return Frame(image: image, sequence: UInt64(index), timestamp: Double(index - 1) / 30, intrinsics: intrinsics,
                     referencePose: camera, referenceMarkers: truth)
    }
}
