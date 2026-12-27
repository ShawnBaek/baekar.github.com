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

    func testMemoryThroughJNI() {
        withEnv { env in
            func update(_ handle: Int64, _ room: SyntheticRoomSource) -> (Int32, [Float]) {
                var pixels = room.next()!.image.gray.pixels, values = [Float](repeating: 0, count: 12)
                let k = room.intrinsics
                let state = pixels.withUnsafeMutableBytes { p in
                    values.withUnsafeMutableBytes { v in
                        var gray = Buffer(address: p.baseAddress!, capacity: Int64(p.count)), out = Buffer(address: v.baseAddress!, capacity: 12)
                        return jniMemoryUpdate(env, nil, handle, &gray, 640, 480, 640, k.fx, k.fy, k.cx, k.cy, 0, nil, &out)
                    }
                }
                return (state, values)
            }
            let memory = jniMemoryCreate(env, nil, nil, 0), room = SyntheticRoomSource(path: .orbit)
            XCTAssertEqual(update(memory, room).0, 0)
            var last: (Int32, [Float]) = (0, [])
            for _ in 0..<60 { last = update(memory, room) }
            XCTAssertEqual(last.0, 1)

            var name = Array("door".utf8) + [0], saved = [UInt8](repeating: 0, count: Int(jniMemorySave(env, nil, memory, nil, 0)))
            name.withUnsafeMutableBytes { n in
                last.1.withUnsafeMutableBytes { p in
                    var text = Buffer(address: n.baseAddress!, capacity: 5), pose = Buffer(address: p.baseAddress!, capacity: 12)
                    XCTAssertEqual(jniMemorySetAnchor(env, nil, memory, &text, 4, &pose), -1, "the zero at the end is missing")
                    XCTAssertEqual(jniMemorySetAnchor(env, nil, memory, &text, 5, &pose), 0)
                }
            }
            XCTAssertEqual(jniMemoryGetAnchor(env, nil, memory, 0, nil, 0, nil), 4)
            XCTAssertEqual(jniMemoryGetAnchor(env, nil, memory, 1, nil, 0, nil), -1)
            saved = [UInt8](repeating: 0, count: Int(jniMemorySave(env, nil, memory, nil, 0)))
            let again = saved.withUnsafeMutableBytes { s in
                var bytes = Buffer(address: s.baseAddress!, capacity: Int64(s.count))
                _ = jniMemorySave(env, nil, memory, &bytes, Int32(s.count))
                XCTAssertEqual(jniMemoryCreate(env, nil, &bytes, Int32(s.count - 1)), 0, "cut off")
                return jniMemoryCreate(env, nil, &bytes, Int32(s.count))
            }
            XCTAssertNotEqual(again, 0)
            XCTAssertEqual(update(again, room).0, 1)
            XCTAssertEqual(jniMemoryGetAnchor(env, nil, again, 0, nil, 0, nil), 4)
            // A note, and a tool as a language model calls it.
            func tell(_ isTool: UInt8, _ name: String, _ value: String) -> Int64 {
                var a = Array(name.utf8) + [0], b = Array(value.utf8) + [0]
                return a.withUnsafeMutableBytes { a in
                    b.withUnsafeMutableBytes { b in
                        var p = Buffer(address: a.baseAddress!, capacity: Int64(a.count)), q = Buffer(address: b.baseAddress!, capacity: Int64(b.count))
                        return jniMemoryTell(env, nil, again, isTool, &p, Int32(a.count), &q, Int32(b.count))
                    }
                }
            }
            func text(_ what: Int32) -> String {
                var bytes = [UInt8](repeating: 1, count: Int(jniMemoryText(env, nil, again, what, 0, nil, 0)) + 1)
                let count = Int32(bytes.count)
                bytes.withUnsafeMutableBytes { b in
                    var out = Buffer(address: b.baseAddress!, capacity: Int64(count))
                    _ = jniMemoryText(env, nil, again, what, 0, &out, count)
                }
                XCTAssertEqual(bytes.last, 0)
                return String(decoding: bytes.dropLast(), as: UTF8.self)
            }
            XCTAssertEqual(tell(0, "door", "문은 잠겨 있음"), 0)
            XCTAssertEqual(tell(0, "window", ""), -1)
            XCTAssertEqual(text(0), "문은 잠겨 있음")
            XCTAssertGreaterThan(tell(1, "find", #"{"query":"door"}"#), 0)
            XCTAssertTrue(text(1).contains("문은 잠겨 있음"), text(1))
            XCTAssertTrue(text(2).hasPrefix("[{"))
            jniMemoryDestroy(env, nil, memory)
            jniMemoryDestroy(env, nil, again)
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
