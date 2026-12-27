import BaekARCore
import BaekARVision
import XCTest

final class GeometryFitTests: XCTestCase {
    private let truth = Mat3([0.8, -0.2, 120, 0.15, 0.9, 60, 0.0004, -0.0002, 1])

    func testHomographyWithOutliers() throws {
        var random = SplitMix64(seed: 11)
        var source: [Point2] = [], target: [Point2] = []
        for i in 0..<120 {
            let p = Point2(Double(random.below(300)), Double(random.below(300)))
            source.append(p)
            target.append(i % 5 < 2 ? Point2(Double(random.below(640)), Double(random.below(480)))
                          : truth.project(p) + Point2(random.gaussian(), random.gaussian()) * 0.3)
        }
        let fit = try XCTUnwrap(Homography.fit(from: source, to: target, threshold: 2))
        XCTAssertGreaterThanOrEqual(fit.inliers.count, 70)
        for p in Quad(imageWidth: 300, height: 300).points {
            XCTAssertLessThan(fit.homography.project(p).distance(to: truth.project(p)), 0.6)
        }
    }

    func testDegenerateInputGivesNoHomography() {
        let line = (0..<20).map { Point2(Double($0), 2 * Double($0)) }
        XCTAssertNil(Homography.fit(from: line, to: line, threshold: 2))
        XCTAssertNil(Homography.fit(from: Array(line.prefix(3)), to: Array(line.prefix(3)), threshold: 2))
    }

    func testPlanarPoseIsExactForExactCorners() throws {
        let k = Intrinsics(fx: 600, fy: 610, cx: 315, cy: 245, width: 640, height: 480, distortion: [0.1, -0.05, 0.001, -0.001, 0])
        let target = [Point2(-0.4, -0.5), Point2(0.4, -0.5), Point2(0.4, 0.5), Point2(-0.4, 0.5)]
        for v in [Vec3(0, 0, 0), Vec3(0.5, 0, 0), Vec3(-0.3, 0.6, 0.2), Vec3(0.1, -0.7, 2.5), Vec3(0.05, 0.02, 0)] {
            let pose = Pose(Mat3(rotationVector: v), Vec3(0.3, -0.2, 3))
            let image = target.map { k.project(pose.apply(Vec3($0.x, $0.y, 0))) }
            let s = try XCTUnwrap(PlanarPoseEstimator.solve(target: target, image: image, intrinsics: k))
            XCTAssertLessThan(s.rmsError, 1e-3)
            XCTAssertLessThan((s.pose.t - pose.t).length, 1e-3, "\(v)")
            XCTAssertLessThan((s.pose.r.transpose * pose.r).rotationAngleDegrees, 0.1, "\(v)")
        }
    }

    /// A far marker leaning slightly has two near-identical solutions. With
    /// noisy corners the pose must not jump between them.
    func testPoseDoesNotFlip() throws {
        let k = Intrinsics(fx: 576, fy: 576, cx: 320, cy: 240, width: 640, height: 480)
        let target = [Point2(-0.5, -0.5), Point2(0.5, -0.5), Point2(0.5, 0.5), Point2(-0.5, 0.5)]
        let pose = Pose(Mat3(rotationVector: Vec3(0.25, 0, 0)), Vec3(0, 0, 8))
        var random = SplitMix64(seed: 2), previous: Pose? = pose
        for _ in 0..<200 {
            let image = target.map { k.project(pose.apply(Vec3($0.x, $0.y, 0))) + Point2(random.gaussian(), random.gaussian()) * 0.1 }
            previous = try XCTUnwrap(PlanarPoseEstimator.solve(target: target, image: image, intrinsics: k, previous: previous)).pose
            XCTAssertLessThan((previous!.r.transpose * pose.r).rotationAngleDegrees, 15)
        }
    }
}
