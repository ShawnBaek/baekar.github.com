import BaekARCore
import XCTest

final class MathTests: XCTestCase {
    func testMatrixInverseAndRotation() throws {
        let m = Mat3(rows: Vec3(2, 1, 0), Vec3(-1, 3, 4), Vec3(0.5, 0, 1))
        let i = m * (try XCTUnwrap(m.inverse))
        for (a, b) in zip(i.rowMajor, Mat3.identity.rowMajor) { XCTAssertEqual(a, b, accuracy: 1e-12) }
        XCTAssertNil(Mat3(rows: Vec3(1, 2, 3), Vec3(2, 4, 6), Vec3(0, 0, 1)).inverse)

        let r = Mat3(rotationVector: Vec3(0, 0, Double.pi / 2))
        XCTAssertEqual((r * Vec3(1, 0, 0) - Vec3(0, 1, 0)).length, 0, accuracy: 1e-12)
        XCTAssertEqual(r.rotationAngleDegrees, 90, accuracy: 1e-9)
    }

    func testPoseQuaternionAndInverse() {
        for v in [Vec3(0.1, -0.4, 0.3), Vec3(3.1, 0, 0), Vec3(0, 3.1, 0.1), Vec3(0.2, 0, -3.1)] {
            let p = Pose(Mat3(rotationVector: v), Vec3(1, -2, 3))
            let again = Pose(quaternion: p.quaternion, translation: p.t)
            XCTAssertEqual((again.r.transpose * p.r).rotationAngleDegrees, 0, accuracy: 1e-6)
            let identity = p * p.inverse
            XCTAssertEqual(identity.t.length, 0, accuracy: 1e-12)
            XCTAssertEqual(identity.r.rotationAngleDegrees, 0, accuracy: 1e-6)
        }
    }

    func testLinearSystem() throws {
        let x = try XCTUnwrap(solveLinearSystem([0, 2, 1, 1, 0, 1, 3, 1, 0], [7, 4, 5]))
        for (a, b) in zip(x, [1.0, 2, 3]) { XCTAssertEqual(a, b, accuracy: 1e-12) }
        XCTAssertNil(solveLinearSystem([1, 2, 2, 4], [1, 2]))
    }

    func testRandomNumbersStayInRange() {
        var random = SplitMix64(seed: 1), seen = Set<Int>()
        for _ in 0..<1000 { seen.insert(random.below(7)) }
        XCTAssertEqual(seen, Set(0..<7))
    }
}
