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
    private let shake: Double
    private let exposure: Double
    private var random = SplitMix64(seed: 7)

    /// - Parameters:
    ///   - noise: standard deviation of added sensor noise, grey levels.
    ///   - shake: how far the camera is swung around, in degrees: about twice a
    ///     second, so 10 means peaks of about 140 degrees per second.
    ///   - exposure: seconds the shutter is open while the camera is shaken.
    public init(markers: [RGBImage], width: Int = 640, height: Int = 480, noise: Double = 0, shake: Double = 0, exposure: Double = 0) {
        precondition(!markers.isEmpty)
        self.markers = markers
        self.noise = noise
        self.shake = shake
        self.exposure = exposure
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

    /// camera_from_rig: the shaking of the camera, whose rig moves smoothly.
    private func shaken(_ seconds: Double) -> Mat3 {
        let a = shake * Double.pi / 180
        return Mat3(rotationVector: Vec3(0.6 * a * sin(2 * Double.pi * 1.7 * seconds), a * sin(2 * Double.pi * 2.1 * seconds + 0.5),
                                         0.4 * a * sin(2 * Double.pi * 1.3 * seconds + 1)))
    }

    public func next() -> Frame? {
        let seconds = Double(index) / 30, time = Double(index) * 0.045
        index += 1
        var (image, truth, camera) = render(time, shaken(seconds))
        if shake > 0, exposure > 0 {
            // The mean of several moments while the shutter is open.
            let moments = 7
            var sum = [Int](repeating: 0, count: image.pixels.count)
            for m in 0..<moments {
                let offset = exposure * (Double(m) / Double(moments - 1) - 0.5)
                let pixels = m == moments / 2 ? image.pixels : render(time, shaken(seconds + offset)).0.pixels
                for i in pixels.indices { sum[i] += Int(pixels[i]) }
            }
            for i in sum.indices { image.pixels[i] = UInt8((sum[i] + moments / 2) / moments) }
        }
        if noise > 0 {
            for i in image.pixels.indices {
                image.pixels[i] = UInt8(max(0, min(255, Double(image.pixels[i]) + noise * random.gaussian() + 0.5)))
            }
        }
        // What a phone's gyroscope would say: right for a moment, but drifting
        // by about 2 degrees per second, off by up to 0.1 degree, 2 ms late
        // and with a turn during the exposure that is 7 % too large.
        let late = seconds - 0.002
        func error() -> Double { 0.0006 * random.gaussian() }
        let drift = Mat3(rotationVector: Vec3(0.02, -0.03, 0.01) * seconds + Vec3(error(), error(), error()))
        let turn = shaken(late - exposure / 2) * shaken(late + exposure / 2).transpose
        return Frame(image: image, sequence: UInt64(index), timestamp: seconds, intrinsics: intrinsics,
                     motion: CameraMotion(orientation: shaken(late).transpose * drift,
                                          turnDuringExposure: turn.rotationVector * 1.07), referencePose: camera, referenceMarkers: truth)
    }

    private func render(_ time: Double, _ cameraFromRig: Mat3) -> (RGBImage, [Quad], Pose?) {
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
            let pose = Pose(cameraFromRig, .zero) * Pose(rotation, Vec3(baseX + (single ? 0.52 : 0.14) * sin(time * 0.63 + phase),
                                           baseY + (single ? 0.34 : 0.10) * sin(time * 0.91 + 1 + phase),
                                           (single ? 5.10 : 5.65) + (single ? 1.05 : 0.35) * sin(time * 0.51 + phase)))
            let quad = Quad(Point2(-width / 2, -height / 2), Point2(width / 2, -height / 2),
                            Point2(width / 2, height / 2), Point2(-width / 2, height / 2))
                .map { intrinsics.project(pose.apply(Vec3($0.x, $0.y, 0))) }
            paint(marker, on: &image, at: quad)
            truth.append(quad)
            if i == 0 { camera = pose.inverse }
        }
        return (image, truth, camera)
    }
}
