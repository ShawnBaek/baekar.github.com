import BaekARCore
import BaekARInteraction
import XCTest

final class InteractionTests: XCTestCase {
    private func hand(pinchRatio: Double, confidence: Double = 1) -> HandLandmarks {
        func joint(_ x: Double, _ y: Double) -> HandLandmarks.Joint { .init(position: Point2(x, y), confidence: confidence) }
        return HandLandmarks(joints: [.wrist: joint(100, 300), .middleMCP: joint(100, 200),
                                      .thumbTip: joint(50, 100), .indexTip: joint(50 + 100 * pinchRatio, 100)])
    }

    func testPinchHysteresis() {
        var pinch = PinchGesture()
        XCTAssertFalse(pinch.update(hand(pinchRatio: 0.30)))  // not close enough to start
        XCTAssertTrue(pinch.update(hand(pinchRatio: 0.20)))
        XCTAssertTrue(pinch.update(hand(pinchRatio: 0.35)))  // holds between the limits
        XCTAssertFalse(pinch.update(hand(pinchRatio: 0.45)))
        XCTAssertFalse(pinch.update(hand(pinchRatio: 0.35)))
    }

    func testPinchEndsWhenHandIsLost() {
        var pinch = PinchGesture()
        pinch.update(hand(pinchRatio: 0.1))
        XCTAssertFalse(pinch.update(nil))
        pinch.update(hand(pinchRatio: 0.1))
        XCTAssertFalse(pinch.update(hand(pinchRatio: 0.1, confidence: 0.1)))
    }

    private let camera = Intrinsics(fx: 576, fy: 576, cx: 320, cy: 240, width: 640, height: 480)
    private let pose = Pose(Mat3(rotationVector: Vec3(0.5, 0.3, 0.1)), Vec3(0.2, -0.1, 4))
    private func ray(to p: Vec3) -> Vec3 { pose.apply(p) }

    func testPickNearestPlane() {
        var scene = PlaneScene()
        scene.add(ContentPlane(id: 1, center: Vec3(0, 0, 0), width: 1, height: 1))
        scene.add(ContentPlane(id: 2, center: Vec3(0, 0, -0.5), width: 1, height: 1))  // in front
        XCTAssertEqual(scene.hit(ray: ray(to: Vec3(0, 0, -0.5)), cameraFromMarker: pose)?.id, 2)
        XCTAssertNil(scene.hit(ray: ray(to: Vec3(3, 0, 0)), cameraFromMarker: pose))
        XCTAssertNil(scene.hit(ray: -ray(to: Vec3(0, 0, 0)), cameraFromMarker: pose))  // behind the camera
    }

    func testDraggedPlaneStaysUnderThePointer() {
        var scene = PlaneScene(), pointer = PointerInteraction()
        scene.add(ContentPlane(id: 7, center: Vec3(0, 0, 0), width: 1, height: 1))
        let start = Vec3(0.3, -0.2, 0), end = Vec3(1.3, 0.4, 0)
        pointer.update(scene: &scene, isDown: true, ray: ray(to: start), cameraFromMarker: pose)
        XCTAssertEqual(scene.selected, 7)
        pointer.update(scene: &scene, isDown: true, ray: ray(to: end), cameraFromMarker: pose)
        XCTAssertEqual((scene.planes[0].center - (end - start)).length, 0, accuracy: 1e-9)

        // Released: moving the pointer no longer moves the plane.
        pointer.update(scene: &scene, isDown: false, ray: nil, cameraFromMarker: pose)
        let rest = scene.planes[0].center
        pointer.update(scene: &scene, isDown: true, ray: ray(to: Vec3(9, 9, 0)), cameraFromMarker: pose)
        pointer.update(scene: &scene, isDown: true, ray: ray(to: Vec3(0, 0, 0)), cameraFromMarker: pose)
        XCTAssertEqual(scene.planes[0].center, rest)
        XCTAssertNil(scene.selected)
    }

    func testLosingThePoseDoesNotMoveContent() {
        var scene = PlaneScene(), pointer = PointerInteraction()
        scene.add(ContentPlane(id: 1, center: .zero, width: 1, height: 1))
        pointer.update(scene: &scene, isDown: true, ray: ray(to: .zero), cameraFromMarker: pose)
        pointer.update(scene: &scene, isDown: true, ray: ray(to: Vec3(1, 1, 0)), cameraFromMarker: nil)
        XCTAssertEqual(scene.planes[0].center, .zero)
    }
}
