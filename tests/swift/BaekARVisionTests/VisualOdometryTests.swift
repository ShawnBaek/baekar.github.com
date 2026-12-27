import BaekARCore
import BaekAREvaluation
@testable import BaekARVision
import XCTest

final class VisualOdometryTests: XCTestCase {
    /// Turns on the spot in front of the scene of `room`.
    private final class Still: FrameSource {
        let name = "still camera"
        private let room = SyntheticRoomSource(path: .orbit)
        private var frame: Frame?
        func next() -> Frame? {
            frame = frame ?? room.next()
            return frame
        }
    }

    private func check(_ path: SyntheticRoomSource.Path, usesMotion: Bool, line: UInt = #line) throws {
        let b = try OdometryBenchmark.run(source: SyntheticRoomSource(path: path, noise: 4), frames: 150, usesMotion: usesMotion)
        XCTAssertLessThan(b.startFrames, 30, line: line)
        XCTAssertEqual(b.losses, 0, line: line)
        XCTAssertEqual(b.trackedRate, 1, line: line)
        XCTAssertLessThan(b.comparison.ate.rmse, 0.01 * b.length, line: line)
    }

    func testOrbit() throws { try check(.orbit, usesMotion: true) }
    func testWalkingWithoutSensors() throws { try check(.walk, usesMotion: false) }
    /// Two pictures of a flat wall allow two different movements.
    func testFlatWallWithoutSensors() throws { try check(.wall, usesMotion: false) }

    /// Without sideways movement there is no depth, and none may be invented.
    func testDoesNotStartOnTheSpot() throws {
        let still = try OdometryBenchmark.run(source: Still(), frames: 20)
        XCTAssertEqual(still.startFrames, 20)

        // A camera that only turns: the picture moves as a whole.
        let room = SyntheticRoomSource(path: .orbit), image = room.next()!.image.gray, k = room.intrinsics
        let odometry = VisualOdometry()
        for i in 0..<30 {
            let turn = Mat3(rotationVector: Vec3(0, Double(i) * 0.01, 0))
            let warp = k.warp(from: turn, to: .identity)!
            var turned = GrayImage(width: 640, height: 480, fill: 0)
            for y in 0..<480 { for x in 0..<640 {
                let p = warp.project(Point2(Double(x), Double(y)))
                guard p.x >= 0, p.y >= 0, p.x < 639, p.y < 479 else { continue }
                let ix = Int(p.x), iy = Int(p.y), a = p.x - Double(ix), b = p.y - Double(iy)
                let top = Double(image[ix, iy]) * (1 - a) + Double(image[ix + 1, iy]) * a
                let bottom = Double(image[ix, iy + 1]) * (1 - a) + Double(image[ix + 1, iy + 1]) * a
                turned[x, y] = UInt8(top * (1 - b) + bottom * b + 0.5)
            } }
            XCTAssertEqual(odometry.update(turned, camera: k).state, .starting, "frame \(i)")
        }
    }

    func testStartsAgainAfterItWasLost() throws {
        let room = SyntheticRoomSource(path: .orbit), odometry = VisualOdometry()
        func run(_ frames: Int) -> [VisualOdometry.Position] {
            (0..<frames).map { _ in
                let f = room.next()!
                return odometry.update(f.image.gray, camera: room.intrinsics, motion: f.motion)
            }
        }
        let before = try XCTUnwrap(run(40).last)
        XCTAssertEqual(before.state, .tracking)
        XCTAssertGreaterThan(before.points.count, 50)
        let dark = GrayImage(width: 640, height: 480, fill: 20)
        let covered = odometry.update(dark, camera: room.intrinsics)
        XCTAssertEqual(covered.state, .lost)
        XCTAssertNil(covered.pose)
        XCTAssertEqual(odometry.update(dark, camera: room.intrinsics).state, .starting)
        let after = try XCTUnwrap(run(40).last)
        XCTAssertEqual(after.state, .tracking)
        XCTAssertNotEqual(after.world, before.world)
    }

    func testSmallAndChangingImages() {
        let odometry = VisualOdometry()
        for (w, h) in [(1, 1), (20, 20), (64, 40), (0, 0), (320, 240)] {
            let k = Intrinsics(fx: 300, fy: 300, cx: 10, cy: 10, width: w, height: h)
            for _ in 0..<2 { XCTAssertEqual(odometry.update(GrayImage(width: w, height: h, fill: 9), camera: k).state, .starting) }
        }
    }

    /// Points on one plane, two views, one third of the matches wrong.
    func testRelativePoseOfAPlane() throws {
        var random = SplitMix64(seed: 3)
        let truth = CameraView(r: Mat3(rotationVector: Vec3(0.03, -0.12, 0.05)), t: Vec3(0.8, 0.1, 0.2).normalized)
        var a: [Point2] = [], b: [Point2] = []
        for i in 0..<120 {
            let x = Double(random.below(4000)) / 1000 - 2, y = Double(random.below(3000)) / 1000 - 1.5
            let p = Vec3(x, y, 4 + 0.3 * x), q = truth.apply(p)
            a.append(Point2(p.x / p.z, p.y / p.z))
            b.append(i % 3 == 0 ? Point2(Double(random.below(1000)) / 1000 - 0.5, Double(random.below(1000)) / 1000 - 0.5) : Point2(q.x / q.z, q.y / q.z))
        }
        let found = RelativePoseEstimator.solve(a, b, rotation: nil, threshold: 0.002)
        XCTAssertTrue(found.contains { ($0.motion.r.transpose * truth.r).rotationAngleDegrees < 0.2 && $0.motion.t.dot(truth.t) > 0.9999 })
    }
}
