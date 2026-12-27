import BaekARCore
import BaekARInteraction
import XCTest

final class MotionTests: XCTestCase {
    private func assertEqual(_ a: Mat3, _ b: Mat3, accuracy: Double = 1e-9, line: UInt = #line) {
        for (x, y) in zip(a.rowMajor, b.rowMajor) { XCTAssertEqual(x, y, accuracy: accuracy, line: line) }
    }

    func testRotationVector() {
        for v in [Vec3(0, 0, 0), Vec3(1e-9, 0, 0), Vec3(0.3, -0.2, 0.9), Vec3(-1, 2, 0.5)] {
            XCTAssertLessThan((Mat3(rotationVector: v).rotationVector - v).length, 1e-9)
        }
    }

    /// A steady turn, asked for between two readings.
    func testGyroIsIntegrated() throws {
        var history = OrientationHistory()
        let rate = Vec3(0.5, -1, 0.2)
        for i in 0...400 { history.add(gyro: rate, at: Double(i) * 0.005) }
        let a = try XCTUnwrap(history.orientation(at: 1.0013)), b = try XCTUnwrap(history.orientation(at: 1.5021))
        assertEqual(a.transpose * b, Mat3(rotationVector: rate * 0.5008))
        let motion = try XCTUnwrap(history.motion(at: 1.2, exposure: 0.02))
        XCTAssertLessThan((motion.turnDuringExposure - rate * 0.02).length, 1e-9)
    }

    func testNoAnswerWithoutReadings() {
        var history = OrientationHistory(duration: 1)
        XCTAssertNil(history.motion(at: 0))
        history.add(orientation: .identity, at: 1)
        history.add(orientation: .identity, at: 0.5)  // out of order: ignored
        XCTAssertNil(history.orientation(at: 0.7))
        XCTAssertNotNil(history.orientation(at: 1))
        XCTAssertNil(history.orientation(at: 1.01))
        history.add(orientation: .identity, at: 2)
        XCTAssertNil(history.orientation(at: 1.5), "a gap of a second says nothing about its middle")
        for i in 1...1000 { history.add(orientation: .identity, at: 2 + Double(i) * 0.01) }
        XCTAssertNil(history.orientation(at: 2.5), "forgotten")
        XCTAssertNotNil(history.orientation(at: 11.5))
    }

    /// Held upright, a phone's sensor image has its x axis pointing down and
    /// its y axis pointing to the user's left.
    func testPhoneAxes() {
        let m = Mat3.backCameraFromDevice()
        XCTAssertEqual(m.determinant, 1, accuracy: 1e-12)
        XCTAssertLessThan((m * Vec3(0, -1, 0) - Vec3(1, 0, 0)).length, 1e-12)
        XCTAssertLessThan((m * Vec3(-1, 0, 0) - Vec3(0, 1, 0)).length, 1e-12)
        XCTAssertLessThan((m * Vec3(0, 0, -1) - Vec3(0, 0, 1)).length, 1e-12)
        XCTAssertEqual(Mat3.backCameraFromDevice(sensorDegrees: 270).determinant, 1, accuracy: 1e-12)
    }

    /// The warp must move a pixel to where the turned camera sees the same direction.
    func testWarpFollowsTheTurn() throws {
        let camera = Intrinsics(fx: 576, fy: 570, cx: 320, cy: 240, width: 640, height: 480)
        let a = Mat3(rotationVector: Vec3(0.1, 0.2, 0)), b = Mat3(rotationVector: Vec3(0.05, 0.3, -0.1))
        func pixel(_ v: Vec3) -> Point2 { Point2(camera.fx * v.x / v.z + camera.cx, camera.fy * v.y / v.z + camera.cy) }
        let world = a * Vec3(0.2, -0.1, 1)
        let warp = try XCTUnwrap(camera.warp(from: a, to: b))
        XCTAssertLessThan(warp.project(pixel(a.transpose * world)).distance(to: pixel(b.transpose * world)), 1e-6)
    }

    func testHeadPointer() {
        var pointer = HeadPointer(range: 0.3)
        func at(_ yaw: Double, _ pitch: Double) -> Point2 { pointer.update(yaw: yaw, pitch: pitch, width: 641, height: 481) }
        XCTAssertLessThan(at(3.1, 0.2).distance(to: Point2(320, 240)), 1e-9)  // wherever the head is, that is the middle
        // Right across the place where the angle jumps from 180 to -180 degrees, and up.
        XCTAssertLessThan(at(2.95, 0.275).distance(to: Point2(480, 160)), 0.5)
        XCTAssertLessThan(at(3.25 - 2 * Double.pi, 0.2).distance(to: Point2(160, 240)), 0.5)
        XCTAssertEqual(at(2.0, 0.2).x, 640, accuracy: 1e-9)
        XCTAssertLessThan(at(2.15, 0.2).x, 481)  // comes back from the edge at once
        pointer.recenter()
        XCTAssertLessThan(at(1, 1).distance(to: Point2(320, 240)), 1e-9)
    }
}
