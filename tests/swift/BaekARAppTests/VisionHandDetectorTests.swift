#if os(macOS)
import BaekAR
@testable import BaekARApp
import BaekARImageIO
import CoreVideo
import XCTest

/// Apple Vision on the thesis photo of an open, upright right hand.
final class VisionHandDetectorTests: XCTestCase {
    private func buffer(_ image: RGBImage) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &created)
        let buffer = try XCTUnwrap(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let out = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let from = 3 * (y * image.width + x), to = y * stride + 4 * x
                out[to] = image.pixels[from + 2]
                out[to + 1] = image.pixels[from + 1]
                out[to + 2] = image.pixels[from]
                out[to + 3] = 255
            }
        }
        return buffer
    }

    func testFindsTheOpenHand() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let photo = try ImageFile.load(root.appendingPathComponent("assets/image/hand.JPG").path)
        let width = Double(photo.width), height = Double(photo.height)
        let hand = try XCTUnwrap(VisionHandDetector().detect(buffer(photo), width: photo.width, height: photo.height))
        XCTAssertGreaterThanOrEqual(hand.joints.values.count { $0.confidence >= 0.3 }, 18)
        func at(_ joint: HandJoint) throws -> Point2 { try XCTUnwrap(hand.joints[joint]).position }
        for (tip, base) in [(HandJoint.indexTip, HandJoint.indexMCP), (.middleTip, .middleMCP), (.ringTip, .ringMCP), (.littleTip, .littleMCP)] {
            XCTAssertLessThan(try at(tip).y, try at(base).y)
            XCTAssertLessThan(try at(tip).y, try at(.wrist).y)
        }
        // The middle finger is the tallest in the photo.
        let middle = try at(.middleTip)
        XCTAssertTrue((0.45...0.65).contains(middle.x / width) && middle.y < 0.2 * height, "\(middle)")
        var pinch = PinchGesture()
        XCTAssertFalse(pinch.update(hand), "an open hand is not a pinch")
    }

    func testFindsNoHandInABlankFrame() throws {
        let blank = RGBImage(width: 640, height: 480, pixels: [UInt8](repeating: 40, count: 640 * 480 * 3))
        XCTAssertNil(VisionHandDetector().detect(try buffer(blank), width: 640, height: 480))
    }
}
#endif
