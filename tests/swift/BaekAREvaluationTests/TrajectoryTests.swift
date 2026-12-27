import BaekARCore
@testable import BaekAREvaluation
import XCTest

final class TrajectoryTests: XCTestCase {
    private func path(_ n: Int) -> [TimedPose] {
        (0..<n).map { i in
            let t = Double(i) * 0.1
            return TimedPose(timestamp: t, pose: Pose(Mat3(rotationVector: Vec3(0.1 * t, 0.2 * sin(t), 0)), Vec3(cos(t), sin(t), 0.3 * t)))
        }
    }

    func testSim3Recovered() {
        let reference = path(60), move = Pose(Mat3(rotationVector: Vec3(0.4, -1.1, 0.7)), Vec3(3, -1, 2))
        // The same path seen from another origin at a third of the size.
        let estimate = reference.map { p -> TimedPose in
            let q = move * p.pose
            return TimedPose(timestamp: p.timestamp + 0.004, pose: Pose(q.r, q.t * (1.0 / 3)))
        }
        let c = TrajectoryComparison(estimate: estimate, reference: reference, withScale: true)
        XCTAssertEqual(c.matchedPoses, 60)
        XCTAssertEqual(c.alignment.scale, 3, accuracy: 1e-6)
        XCTAssertLessThan(c.ate.max, 1e-6)
        XCTAssertLessThan(c.rpeTranslation.max, 1e-6)
        XCTAssertLessThan(c.rpeRotation.max, 1e-4)
        XCTAssertGreaterThan(TrajectoryComparison(estimate: estimate, reference: reference, withScale: false).ate.rmse, 0.1)
    }

    func testAssociationUsesEachPoseOnce() {
        func at(_ t: [Double]) -> [TimedPose] { t.map { TimedPose(timestamp: $0, pose: Pose()) } }
        let pairs = TrajectoryComparison.associate(at([0, 0.011, 0.5]), at([0.010, 0.9]), 0.02)
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].0, 1)
    }

    func testTUMFormat() throws {
        let p = path(5)
        let again = try TUMTrajectory.parse(TUMTrajectory.format(p))
        XCTAssertEqual(again.count, 5)
        XCTAssertLessThan((again[4].pose.t - p[4].pose.t).length, 1e-8)
        XCTAssertThrowsError(try TUMTrajectory.parse("1 2 3\n"))
        XCTAssertThrowsError(try TUMTrajectory.parse("1 2 3 4 0 0 zero 1\n"))
        XCTAssertEqual(try TUMTrajectory.parse("# nothing\n\n").count, 0)
    }

    func testStats() {
        let s = ErrorStats([4, 1, 3, 2])
        XCTAssertEqual([s.mean, s.median, s.p95, s.max], [2.5, 2.5, 4, 4])
        XCTAssertEqual(ErrorStats([]).count, 0)
    }
}
