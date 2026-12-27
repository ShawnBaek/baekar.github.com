import BaekARCore
import BaekARVision
import Foundation

/// A virtual camera carried through a furnished room, 6 x 5 x 2.6 metres. It
/// knows where it is, so odometry can be scored without a recording.
public final class SyntheticRoomSource: FrameSource {
    public enum Path: String, CaseIterable, Sendable {
        /// Once around the room, looking outwards.
        case orbit
        /// Walking and looking ahead, the harder direction.
        case walk
        /// Moving sideways in front of one flat wall.
        case wall
    }

    /// A textured rectangle.
    private struct Surface {
        var corner: Vec3, right: Vec3, down: Vec3, normal: Vec3
        var width: Double, height: Double
        var texture: ImagePyramid
    }

    public static let texelsPerMetre = 160.0
    public let name: String
    public let intrinsics: Intrinsics
    private let path: Path
    private let noise: Double, brightness: Double, start: Double
    private var surfaces: [Surface] = []
    private var index = 0
    private var random = SplitMix64(seed: 11)
    private var sensorNoise = SplitMix64(seed: 12)
    private var readings = 0
    /// Seconds for one round.
    private let round = 24.0

    /// - Parameters:
    ///   - brightness: 1 as painted; other values are other light or exposure.
    ///   - start: seconds into the path.
    public init(path: Path = .orbit, width: Int = 640, height: Int = 480, noise: Double = 0,
                brightness: Double = 1, start: Double = 0) {
        self.path = path
        self.brightness = brightness
        self.start = start
        readings = Int(start * 100)
        self.noise = noise
        name = "synthetic room, \(path.rawValue)"
        intrinsics = Intrinsics(fx: 0.9 * Double(width), fy: 0.9 * Double(width), cx: Double(width) / 2, cy: Double(height) / 2,
                                width: width, height: height)
        // y points down; the floor is at 1.4, eye height is 0.
        addBox(from: Vec3(-3, -1.2, -2.5), to: Vec3(3, 1.4, 2.5))
        if path != .wall {
            addBox(from: Vec3(2.2, 0.5, -1.6), to: Vec3(2.9, 1.4, -0.2))
            addBox(from: Vec3(-2.9, -0.4, 0.8), to: Vec3(-2.3, 1.4, 2.0))
            addBox(from: Vec3(-0.6, 0.6, 1.9), to: Vec3(0.9, 1.4, 2.4))
            addBox(from: Vec3(-1.5, 0.1, -2.4), to: Vec3(-0.6, 1.4, -2.0))
        }
    }

    private func addBox(from a: Vec3, to b: Vec3) {
        let d = b - a, x = Vec3(d.x, 0, 0), y = Vec3(0, d.y, 0), z = Vec3(0, 0, d.z)
        for (corner, u, v) in [(a, x, y), (a + z, x, y), (a, z, y), (a + x, z, y), (a, x, z), (a + y, x, z)] {
            let right = u.normalized, down = v.normalized
            surfaces.append(Surface(corner: corner, right: right, down: down, normal: right.cross(down), width: u.length, height: v.length,
                                    texture: ImagePyramid(texture(u.length, v.length), levels: 5)))
        }
    }

    /// Rectangles of many sizes and greys, slightly blurred.
    private func texture(_ width: Double, _ height: Double) -> GrayImage {
        let w = Int(width * Self.texelsPerMetre) + 1, h = Int(height * Self.texelsPerMetre) + 1
        var image = GrayImage(width: w, height: h, fill: 150)
        for _ in 0..<(w * h / 700) {
            let size = 5 + random.below(5) * random.below(9), x0 = random.below(w), y0 = random.below(h)
            let grey = UInt8(50 + random.below(180))
            for y in y0..<min(h, y0 + size) { for x in x0..<min(w, x0 + size * 3 / 2) { image[x, y] = grey } }
        }
        return image
    }

    /// world_from_camera at a time in seconds.
    public func pose(at time: Double) -> Pose {
        let a = 2 * Double.pi * time / round
        func sway(_ size: Double, _ frequency: Double, _ phase: Double) -> Double { size * sin(2 * Double.pi * frequency * time + phase) }
        let position: Vec3, heading: Double
        switch path {
        case .orbit:
            position = Vec3(1.1 * cos(a), 0, 0.8 * sin(a))
            heading = a
        case .walk:
            position = Vec3(1.5 * cos(a), 0, 1.1 * sin(a))
            heading = a + Double.pi / 2 - 0.35
        case .wall:
            position = Vec3(1.2 * sin(2 * a), 0, -0.2 + 0.4 * sin(a))
            heading = Double.pi / 2
        }
        // Steps and an unsteady hand.
        let hand = Mat3(rotationVector: Vec3(sway(0.02, 0.9, 0), sway(0.025, 0.7, 1), sway(0.015, 0.5, 2)))
        let forward = Vec3(cos(heading), 0, sin(heading)), down = Vec3(0, 1, 0)
        return Pose(Mat3(columns: down.cross(forward), down, forward) * hand,
                    position + Vec3(sway(0.01, 1.1, 0), sway(0.03, 1.8, 0), sway(0.01, 1.3, 1)))
    }

    /// What a phone's accelerometer measures: 100 times a second, 4 cm beside
    /// the camera, with noise and a constant error.
    private func acceleration(at time: Double) -> AccelerationReading {
        let h = 1e-3, beside = Vec3(0.03, -0.025, 0.005)
        func position(_ t: Double) -> Vec3 { pose(at: t).apply(beside) }
        let change = (position(time + h) + position(time - h) - position(time) * 2) * (1 / (h * h))
        let noise = Vec3(sensorNoise.gaussian(), sensorNoise.gaussian(), sensorNoise.gaussian()) * 0.03
        let value = pose(at: time).r.transpose * (change - Vec3(0, 9.80665, 0)) + Vec3(0.06, -0.04, 0.05) + noise
        return AccelerationReading(time: time, value: value)
    }

    public func next() -> Frame? {
        let time = start + Double(index) / 30, pose = pose(at: time)
        index += 1
        var image = render(pose)
        if brightness != 1 {
            for i in image.pixels.indices { image.pixels[i] = UInt8(min(255, Double(image.pixels[i]) * brightness)) }
        }
        if noise > 0 {
            for i in image.pixels.indices {
                image.pixels[i] = UInt8(max(0, min(255, Double(image.pixels[i]) + noise * random.gaussian() + 0.5)))
            }
        }
        // As in SyntheticFrameSource: drifting, noisy and 2 ms late.
        func error() -> Double { 0.0006 * random.gaussian() }
        let drift = Mat3(rotationVector: Vec3(0.02, -0.03, 0.01) * time + Vec3(error(), error(), error()))
        var accelerations: [AccelerationReading] = []
        while Double(readings - 1) / 100 < time {
            accelerations.append(acceleration(at: Double(readings) / 100))
            readings += 1
        }
        return Frame(image: RGBImage(image), sequence: UInt64(index), timestamp: time, intrinsics: intrinsics,
                     motion: CameraMotion(orientation: drift.transpose * self.pose(at: time - 0.002).r),
                     accelerations: accelerations, referencePose: pose)
    }

    private func render(_ pose: Pose) -> GrayImage {
        let w = intrinsics.width, h = intrinsics.height, r = pose.r, eye = pose.t, k = intrinsics, surfaces = surfaces
        // Distance of each surface's plane from the eye, along its normal.
        let distances = surfaces.map { ($0.corner - eye).dot($0.normal) }
        return GrayImage(width: w, height: h, pixels: [UInt8](unsafeUninitializedCapacity: w * h) { buffer, count in
            // Every iteration writes its own row.
            nonisolated(unsafe) let out = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    let d = r * Vec3((Double(x) - k.cx) / k.fx, (Double(y) - k.cy) / k.fy, 1)
                    var nearest = Double.infinity, hit = -1, u = 0.0, v = 0.0
                    for (i, s) in surfaces.enumerated() {
                        let t = distances[i] / s.normal.dot(d)
                        guard t > 0.05, t < nearest else { continue }
                        let p = eye + d * t - s.corner, a = p.dot(s.right), b = p.dot(s.down)
                        if a >= 0, b >= 0, a <= s.width, b <= s.height { nearest = t; hit = i; u = a; v = b }
                    }
                    guard hit >= 0 else { out[y * w + x] = 0; continue }
                    // From the texture level whose texels are about one pixel.
                    let s = surfaces[hit], texels = nearest / k.fx * Self.texelsPerMetre
                    let level = min(s.texture.levels.count - 1, max(0, Int(log2(max(1, texels)).rounded())))
                    let image = s.texture.levels[level], scale = Self.texelsPerMetre / Double(1 << level)
                    let tx = min(Double(image.width) - 1.001, u * scale), ty = min(Double(image.height) - 1.001, v * scale)
                    let ix = Int(tx), iy = Int(ty), fx = tx - Double(ix), fy = ty - Double(iy)
                    let top = Double(image[ix, iy]) * (1 - fx) + Double(image[ix + 1, iy]) * fx
                    let bottom = Double(image[ix, iy + 1]) * (1 - fx) + Double(image[ix + 1, iy + 1]) * fx
                    out[y * w + x] = UInt8(top * (1 - fy) + bottom * fy + 0.5)
                }
            }
            count = w * h
        })
    }
}
