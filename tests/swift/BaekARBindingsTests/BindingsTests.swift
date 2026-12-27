@testable import BaekARBindings
import BaekARCore
import BaekAREvaluation
import BaekARImageIO
import XCTest

/// Calls the JNI entry points with a stand-in for the Java VM's function table.
final class BindingsTests: XCTestCase {
    /// What GetDirectBufferAddress and GetDirectBufferCapacity know about a buffer.
    private struct Buffer { var address: UnsafeMutableRawPointer; var capacity: Int64 }

    private func withEnv(_ body: (JNIEnv) throws -> Void) rethrows {
        var table = [UnsafeRawPointer?](repeating: nil, count: 235)
        let address: @convention(c) (JNIEnv, UnsafeRawPointer) -> UnsafeMutableRawPointer? = { $1.load(as: Buffer.self).address }
        let capacity: @convention(c) (JNIEnv, UnsafeRawPointer) -> Int64 = { $1.load(as: Buffer.self).capacity }
        table[230] = unsafeBitCast(address, to: UnsafeRawPointer.self)
        table[231] = unsafeBitCast(capacity, to: UnsafeRawPointer.self)
        try table.withUnsafeBufferPointer { t in
            var env = t.baseAddress!
            try withUnsafePointer(to: &env) { try body($0) }
        }
    }

    func testOdometryThroughJNI() {
        let room = SyntheticRoomSource(path: .orbit), k = room.intrinsics
        withEnv { env in
            let handle = jniOdometryCreate(env, nil)
            defer { jniOdometryDestroy(env, nil, handle) }
            var values = [Float](repeating: 0, count: 12), state: Int32 = 0
            func update(outValues: Int64) -> Int32 {
                var pixels = room.next()!.image.gray.pixels
                return pixels.withUnsafeMutableBytes { p in
                    values.withUnsafeMutableBytes { v in
                        var gray = Buffer(address: p.baseAddress!, capacity: Int64(p.count))
                        var out = Buffer(address: v.baseAddress!, capacity: outValues)
                        return jniOdometryUpdate(env, nil, handle, &gray, 640, 480, 640, k.fx, k.fy, k.cx, k.cy, nil, &out)
                    }
                }
            }
            XCTAssertEqual(update(outValues: 11), -1)
            for _ in 0..<40 { state = update(outValues: 12) }
            XCTAssertEqual(state, 1)
            XCTAssertGreaterThan(abs(values[3]) + abs(values[7]) + abs(values[11]), 0.05)
        }
    }

    func testScaleThroughJNI() {
        let room = SyntheticRoomSource(path: .walk, width: 32, height: 24)
        withEnv { env in
            let handle = jniScaleCreate(env, nil)
            defer { jniScaleDestroy(env, nil, handle) }
            var values = [Double](repeating: 0, count: 5), known: Int32 = 0
            func update(outValues: Int64) -> Int32 {
                let f = room.next()!, p = f.referencePose!
                for a in f.accelerations { jniScaleAdd(env, nil, handle, a.time, a.value.x, a.value.y, a.value.z) }
                var pose = (0..<12).map { Float($0 % 4 == 3 ? p.translation[$0 / 4] / 3 : p.rotation[$0 / 4 * 3 + $0 % 4]) }
                return pose.withUnsafeMutableBytes { p in
                    values.withUnsafeMutableBytes { v in
                        var pose = Buffer(address: p.baseAddress!, capacity: 12)
                        var out = Buffer(address: v.baseAddress!, capacity: outValues)
                        return jniScaleUpdate(env, nil, handle, f.timestamp, &pose, &out)
                    }
                }
            }
            XCTAssertEqual(update(outValues: 4), -1)
            for _ in 0..<150 { known = update(outValues: 5) }
            XCTAssertEqual(known, 1)
            XCTAssertEqual(values[0], 3, accuracy: 0.1)
            XCTAssertGreaterThan(values[3], 0.99)
        }
    }

    func testTrackingThroughJNI() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let image = try ImageFile.load(root.appendingPathComponent("assets/image/yejin.jpg").path)
        let source = SyntheticFrameSource(markers: [image])
        let k = source.intrinsics
        withEnv { env in
            let handle = jniCreate(env, nil)
            defer { jniDestroy(env, nil, handle) }
            func call(_ gray: GrayImage, _ body: (UnsafeRawPointer, Int32, Int32) -> Int32) -> Int32 {
                var pixels = gray.pixels
                return pixels.withUnsafeMutableBytes { p in
                    var buffer = Buffer(address: p.baseAddress!, capacity: Int64(p.count))
                    return body(&buffer, Int32(gray.width), Int32(gray.height))
                }
            }
            XCTAssertEqual(jniStart(env, nil, handle), 1)
            // A buffer that is too small for the image is refused.
            XCTAssertEqual(call(image.gray) { jniAddMarker(env, nil, handle, $0, $1, $2 + 1, $1) }, -1)
            XCTAssertEqual(call(image.gray) { jniAddMarker(env, nil, handle, $0, $1, $2, $1) }, 0)
            XCTAssertEqual(jniStart(env, nil, handle), 0)

            var values = [Float](repeating: -1, count: valuesPerMarker), found = 0
            for _ in 0..<10 {
                let frame = source.next()!
                let n = values.withUnsafeMutableBytes { v in
                    var out = Buffer(address: v.baseAddress!, capacity: Int64(valuesPerMarker))
                    return withUnsafePointer(to: &out) { o in
                        call(frame.image.gray) { jniProcess(env, nil, handle, $0, $1, $2, $1, k.fx, k.fy, k.cx, k.cy, nil, o) }
                    }
                }
                XCTAssertGreaterThanOrEqual(n, 0)
                guard n == 1 else { continue }
                found += 1
                XCTAssertEqual(Double(values[1]), frame.referenceMarkers[0].topLeft.x, accuracy: 1)
                XCTAssertEqual(Double(values[2]), frame.referenceMarkers[0].topLeft.y, accuracy: 1)
            }
            XCTAssertGreaterThan(found, 7)

            // Covered: only the motion sensors know where it is.
            var still: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]
            func process(_ gray: GrayImage, motionValues: Int64) -> Int32 {
                values.withUnsafeMutableBytes { v in
                    still.withUnsafeMutableBytes { s in
                        var out = Buffer(address: v.baseAddress!, capacity: Int64(valuesPerMarker))
                        var motion = Buffer(address: s.baseAddress!, capacity: motionValues)
                        return withUnsafePointer(to: &out) { o in withUnsafePointer(to: &motion) { m in
                            call(gray) { jniProcess(env, nil, handle, $0, $1, $2, $1, k.fx, k.fy, k.cx, k.cy, m, o) }
                        } }
                    }
                }
            }
            let dark = GrayImage(width: 640, height: 480, fill: 24)
            XCTAssertEqual(process(source.next()!.image.gray, motionValues: 12), 1)
            XCTAssertEqual(values[0], 1)
            XCTAssertEqual(process(dark, motionValues: 12), 1)
            XCTAssertEqual(values[0], 2)
            XCTAssertEqual(process(dark, motionValues: 11), 0, "a motion buffer that is too small is not read")

            var small = Buffer(address: UnsafeMutableRawPointer(bitPattern: 16)!, capacity: Int64(valuesPerMarker - 1))
            XCTAssertEqual(call(image.gray) { jniProcess(env, nil, handle, $0, $1, $2, $1, 500, 500, 1, 1, nil, &small) }, -1)
        }
    }
}
