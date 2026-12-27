// Places that are remembered, as C functions (include/baekar.h).

import BaekARCore
import BaekARLanguage
import BaekARVision

private final class MemoryObject {
    let memory: SpatialMemory
    /// Since the last frame.
    var accelerations: [AccelerationReading] = []
    /// What the last tool said.
    var answer = ""
    init(_ map: SpatialMap) { memory = SpatialMemory(map: map) }
}

private func object(_ handle: UnsafeMutableRawPointer) -> MemoryObject {
    Unmanaged<MemoryObject>.fromOpaque(handle).takeUnretainedValue()
}

/// NULL for bytes that are not a map.
@c(baekar_memory_create)
public func baekarMemoryCreate(_ bytes: UnsafePointer<UInt8>?, _ length: Int64) -> UnsafeMutableRawPointer? {
    var map = SpatialMap()
    if let bytes {
        guard length > 0 else { return nil }
        do throws(SpatialMapError) {
            map = try SpatialMap(encoded: [UInt8](UnsafeBufferPointer(start: bytes, count: Int(length))))
        } catch {
            return nil
        }
    }
    return Unmanaged.passRetained(MemoryObject(map)).toOpaque()
}

@c(baekar_memory_destroy)
public func baekarMemoryDestroy(_ handle: UnsafeMutableRawPointer?) {
    if let handle { Unmanaged<MemoryObject>.fromOpaque(handle).release() }
}

@c(baekar_memory_add_acceleration)
public func baekarMemoryAddAcceleration(_ handle: UnsafeMutableRawPointer, _ time: Double, _ x: Double, _ y: Double, _ z: Double) {
    object(handle).accelerations.append(AccelerationReading(time: time, value: Vec3(x, y, z)))
}

/// 0 while starting, 1 with map_from_camera (3x4, row-major) in `out`, 3 while
/// searching, -1 for bad input.
@c(baekar_memory_update)
public func baekarMemoryUpdate(_ handle: UnsafeMutableRawPointer, _ gray: UnsafePointer<UInt8>?, _ width: Int32, _ height: Int32,
                               _ stride: Int32, _ fx: Double, _ fy: Double, _ cx: Double, _ cy: Double, _ time: Double,
                               _ motion: UnsafePointer<Double>?, _ out: UnsafeMutablePointer<Float>) -> Int32 {
    guard let image = GrayImage(copying: gray, width: Int(width), height: Int(height), stride: Int(stride)), fx > 0, fy > 0
    else { return -1 }
    let o = object(handle), camera = Intrinsics(fx: fx, fy: fy, cx: cx, cy: cy, width: Int(width), height: Int(height))
    let place = o.memory.update(image, camera: camera, motion: motion.flatMap(CameraMotion.init), time: time, accelerations: o.accelerations)
    o.accelerations.removeAll(keepingCapacity: true)
    guard let pose = place.pose else { return place.state == .searching ? 3 : 0 }
    write(pose, to: out)
    return 1
}

private func write(_ pose: Pose, to out: UnsafeMutablePointer<Float>) {
    for row in 0..<3 {
        for column in 0..<3 { out[4 * row + column] = Float(pose.rotation[3 * row + column]) }
        out[4 * row + 3] = Float(pose.translation[row])
    }
}

/// The bytes the map needs. Writes them when `capacity` is enough.
@c(baekar_memory_save)
public func baekarMemorySave(_ handle: UnsafeMutableRawPointer, _ out: UnsafeMutablePointer<UInt8>?, _ capacity: Int64) -> Int64 {
    let bytes = object(handle).memory.map.encoded()
    if let out, Int(capacity) >= bytes.count { for (i, b) in bytes.enumerated() { out[i] = b } }
    return Int64(bytes.count)
}

@c(baekar_memory_metres_per_unit)
public func baekarMemoryMetresPerUnit(_ handle: UnsafeMutableRawPointer) -> Double { object(handle).memory.map.metresPerUnit ?? 0 }

private func text(_ name: UnsafePointer<UInt8>) -> String {
    var length = 0
    while name[length] != 0 { length += 1 }
    return String(decoding: UnsafeBufferPointer(start: name, count: length), as: UTF8.self)
}

/// 0, or -1 when the map is still empty or the pose is not a rotation.
@c(baekar_memory_set_anchor)
public func baekarMemorySetAnchor(_ handle: UnsafeMutableRawPointer, _ name: UnsafePointer<UInt8>, _ pose: UnsafePointer<Float>) -> Int32 {
    func row(_ i: Int) -> Vec3 { Vec3(Double(pose[4 * i]), Double(pose[4 * i + 1]), Double(pose[4 * i + 2])) }
    let r = Mat3(rows: row(0), row(1), row(2)), memory = object(handle).memory
    guard !memory.map.isEmpty, abs((r * r.transpose).trace - 3) < 0.01, abs(r.determinant - 1) < 0.01 else { return -1 }
    memory.setAnchor(text(name), at: Pose(r, Vec3(Double(pose[3]), Double(pose[7]), Double(pose[11]))))
    return 0
}

@c(baekar_memory_remove_anchor)
public func baekarMemoryRemoveAnchor(_ handle: UnsafeMutableRawPointer, _ name: UnsafePointer<UInt8>) {
    object(handle).memory.removeAnchor(text(name))
}

/// The length of the anchor's name in bytes, or -1 when there is no such anchor.
/// Writes as much of the name as fits, always with a zero at the end.
@c(baekar_memory_get_anchor)
public func baekarMemoryGetAnchor(_ handle: UnsafeMutableRawPointer, _ index: Int32, _ name: UnsafeMutablePointer<UInt8>?,
                                  _ capacity: Int32, _ pose: UnsafeMutablePointer<Float>?) -> Int32 {
    let anchors = object(handle).memory.map.anchors
    guard index >= 0, Int(index) < anchors.count else { return -1 }
    let anchor = anchors[Int(index)], bytes = [UInt8](anchor.name.utf8)
    if let name, capacity > 0 {
        let n = min(bytes.count, Int(capacity) - 1)
        for i in 0..<n { name[i] = bytes[i] }
        name[n] = 0
    }
    if let pose { write(anchor.pose, to: pose) }
    return Int32(bytes.count)
}

/// The length in bytes. Writes as much as fits, always with a zero at the end.
private func write(_ text: String, to out: UnsafeMutablePointer<UInt8>?, _ capacity: Int64) -> Int64 {
    let bytes = [UInt8](text.utf8)
    if let out, capacity > 0 {
        let n = min(bytes.count, Int(capacity) - 1)
        for i in 0..<n { out[i] = bytes[i] }
        out[n] = 0
    }
    return Int64(bytes.count)
}

/// 0, or -1 when there is no such anchor.
@c(baekar_memory_set_note)
public func baekarMemorySetNote(_ handle: UnsafeMutableRawPointer, _ name: UnsafePointer<UInt8>, _ note: UnsafePointer<UInt8>) -> Int32 {
    let memory = object(handle).memory, name = text(name)
    guard let anchor = memory.map.anchors.first(where: { $0.name.utf8.elementsEqual(name.utf8) }) else { return -1 }
    memory.setAnchor(name, at: anchor.pose, note: text(note))
    return 0
}

@c(baekar_memory_get_note)
public func baekarMemoryGetNote(_ handle: UnsafeMutableRawPointer, _ index: Int32, _ out: UnsafeMutablePointer<UInt8>?, _ capacity: Int64) -> Int64 {
    let anchors = object(handle).memory.map.anchors
    guard index >= 0, Int(index) < anchors.count else { return -1 }
    return write(anchors[Int(index)].note, to: out, capacity)
}

@c(baekar_tool_definitions)
public func baekarToolDefinitions(_ out: UnsafeMutablePointer<UInt8>?, _ capacity: Int64) -> Int64 {
    write(SpatialTools.definitions, to: out, capacity)
}

@c(baekar_memory_tool_instructions)
public func baekarMemoryToolInstructions(_ handle: UnsafeMutableRawPointer, _ out: UnsafeMutablePointer<UInt8>?, _ capacity: Int64) -> Int64 {
    write(SpatialTools.instructions(for: object(handle).memory), to: out, capacity)
}

/// The length of the answer, which `baekar_memory_tool_answer` then copies:
/// asking for the length first must not run the tool twice.
@c(baekar_memory_call_tool)
public func baekarMemoryCallTool(_ handle: UnsafeMutableRawPointer, _ tool: UnsafePointer<UInt8>, _ arguments: UnsafePointer<UInt8>) -> Int64 {
    let o = object(handle)
    o.answer = SpatialTools.call(text(tool), arguments: text(arguments), on: o.memory)
    return Int64(o.answer.utf8.count)
}

@c(baekar_memory_tool_answer)
public func baekarMemoryToolAnswer(_ handle: UnsafeMutableRawPointer, _ out: UnsafeMutablePointer<UInt8>?, _ capacity: Int64) -> Int64 {
    write(object(handle).answer, to: out, capacity)
}
