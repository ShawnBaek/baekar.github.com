import BaekAR
import BaekAREvaluation
import BaekARImageIO
import BaekARRendering
import XCTest

final class SessionTests: XCTestCase {
    private func marker(_ name: String) throws -> RGBImage {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try ImageFile.load(root.appendingPathComponent("assets/image/\(name).jpg").path)
    }

    /// The pose must put the marker's corners back where they were seen.
    func testPosesMatchOutlines() throws {
        let images = try [marker("cola"), marker("grafi")]
        let session = try BaekARSession(markers: [.init(name: "cola", image: images[0].gray), .init(name: "grafi", image: images[1].gray)])
        let source = SyntheticFrameSource(markers: images)
        var checked = 0
        for _ in 0..<30 {
            let frame = source.next()!
            let result = session.update(frame.image.gray, camera: frame.intrinsics)
            guard let cola = result["cola"], let grafi = result["grafi"] else { continue }
            checked += 1
            XCTAssertNil(result["other"])
            for m in [cola, grafi] {
                let w = m.aspect / 2
                let corner = result.camera.project(m.pose.apply(Vec3(w, 0.5, 0)))
                XCTAssertLessThan(corner.distance(to: m.corners.bottomRight), 1)
            }
        }
        XCTAssertGreaterThan(checked, 20)
    }

    /// Press on the content, move, and it follows and is drawn there.
    func testDragAndDraw() throws {
        let image = try marker("yejin")
        let session = try BaekARSession(markers: [.init(name: "yejin", image: image.gray)])
        session.scene.add(ContentPlane(id: 4, center: Vec3(0, 0, 0), width: 0.4, height: 0.4))
        let source = SyntheticFrameSource(markers: [image])
        var frame = source.next()!, result = session.update(frame.image.gray, camera: frame.intrinsics)
        for _ in 0..<5 where result.markers.isEmpty {
            frame = source.next()!
            result = session.update(frame.image.gray, camera: frame.intrinsics)
        }
        let pose = try XCTUnwrap(result.markers.first).pose
        func pixel(_ x: Double, _ y: Double) -> Point2 { result.camera.project(pose.apply(Vec3(x, y, 0))) }

        result = session.update(frame.image.gray, camera: frame.intrinsics, press: pixel(0.1, 0.1))
        XCTAssertEqual(result.scene.selected, 4)
        result = session.update(frame.image.gray, camera: frame.intrinsics, press: pixel(0.4, 0.3))
        XCTAssertEqual(result.scene.planes[0].center.x, 0.3, accuracy: 0.02)
        XCTAssertEqual(result.scene.planes[0].center.y, 0.2, accuracy: 0.02)

        let drawn = SoftwareRenderer.draw(result.drawCommands(), contents: [4: RGBImage(width: 8, height: 8, gray: 201)], on: frame.image)
        let p = pixel(0.42, 0.32), o = (Int(p.y) * drawn.width + Int(p.x)) * 3
        XCTAssertEqual(drawn.pixels[o], 201)
        XCTAssertNotEqual(drawn, frame.image)
    }

    /// Look at the content and pinch anywhere: it follows the gaze, not the hand.
    func testGazeAndPinch() throws {
        let image = try marker("yejin")
        let session = try BaekARSession(markers: [.init(name: "yejin", image: image.gray)])
        session.scene.add(ContentPlane(id: 4, center: Vec3(0, 0, 0), width: 0.4, height: 0.4))
        let frame = SyntheticFrameSource(markers: [image]).next()!
        func hand(pinching: Bool) -> HandLandmarks {
            var joints: [HandJoint: HandLandmarks.Joint] = [:]
            func put(_ j: HandJoint, _ x: Double, _ y: Double) { joints[j] = .init(position: Point2(x, y), confidence: 1) }
            put(.wrist, 60, 460); put(.middleMCP, 60, 400)
            put(.indexTip, 60, 350); put(.thumbTip, pinching ? 62 : 110, 350)
            return HandLandmarks(joints: joints)
        }
        var result = session.update(frame.image.gray, camera: frame.intrinsics)
        for _ in 0..<5 where result.markers.isEmpty { result = session.update(frame.image.gray, camera: frame.intrinsics) }
        let pose = try XCTUnwrap(result.markers.first).pose
        func pixel(_ x: Double, _ y: Double) -> Point2 { result.camera.project(pose.apply(Vec3(x, y, 0))) }
        func look(_ p: Point2, pinching: Bool) {
            for _ in 0..<4 { result = session.update(frame.image.gray, camera: frame.intrinsics, hand: hand(pinching: pinching), gaze: p) }
        }
        look(pixel(0.1, 0.1), pinching: false)
        XCTAssertFalse(result.isPressed)
        look(pixel(0.1, 0.1), pinching: true)
        XCTAssertEqual(result.scene.selected, 4)
        look(pixel(0.4, 0.3), pinching: true)
        XCTAssertEqual(result.scene.planes[0].center.x, 0.3, accuracy: 0.02)
        look(pixel(0, 0), pinching: false)
        XCTAssertEqual(result.scene.planes[0].center.x, 0.3, accuracy: 0.02, "released")
    }

    func testErrorsSayWhatToDo() throws {
        XCTAssertThrowsError(try BaekARSession(markers: [.init(name: "wall", image: GrayImage(width: 300, height: 300, fill: 9))])) {
            XCTAssertEqual("\($0)", "wall has too little texture to track; use a sharp picture with many corners, at least 200 pixels on each side")
        }
    }
}
