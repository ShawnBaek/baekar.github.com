// JNI entry points for com.baekar.engine.BaekAR (android/). Pixels and results
// travel in direct buffers, so the only JNI function needed is
// GetDirectBufferAddress. It is called through the JNIEnv function table,
// whose layout the JNI specification fixes; that avoids C headers and makes
// the file build and test on every platform.

import BaekARCore

public typealias JNIEnv = UnsafePointer<UnsafePointer<UnsafeRawPointer?>>
private typealias GetDirectBufferAddress = @convention(c) (JNIEnv, UnsafeRawPointer) -> UnsafeMutableRawPointer?
private typealias GetDirectBufferCapacity = @convention(c) (JNIEnv, UnsafeRawPointer) -> Int64

/// The buffer's memory if it is direct and holds at least `bytes`.
/// `elementSize` is the size of the buffer's elements.
private func address(_ env: JNIEnv, _ buffer: UnsafeRawPointer?, bytes: Int, elementSize: Int = 1) -> UnsafeMutableRawPointer? {
    guard let buffer, let first = env.pointee[230], let second = env.pointee[231] else { return nil }
    let capacity = unsafeBitCast(second, to: GetDirectBufferCapacity.self)(env, buffer)
    guard capacity >= 0, Int(capacity) * elementSize >= bytes else { return nil }
    return unsafeBitCast(first, to: GetDirectBufferAddress.self)(env, buffer)
}

/// Bytes an image needs: the last row may be cut off after its last pixel.
private func imageBytes(_ width: Int32, _ height: Int32, _ stride: Int32) -> Int {
    max(0, (Int(height) - 1) * Int(stride) + Int(width))
}

private func pointer(_ handle: Int64) -> UnsafeMutableRawPointer? { UnsafeMutableRawPointer(bitPattern: Int(handle)) }

@c(Java_com_baekar_engine_BaekAR_nativeCreate)
public func jniCreate(_ env: JNIEnv, _ type: UnsafeRawPointer?) -> Int64 { Int64(Int(bitPattern: baekarCreate())) }

@c(Java_com_baekar_engine_BaekAR_nativeDestroy)
public func jniDestroy(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64) { baekarDestroy(pointer(handle)) }

@c(Java_com_baekar_engine_BaekAR_nativeAddMarker)
public func jniAddMarker(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ gray: UnsafeRawPointer?,
                         _ width: Int32, _ height: Int32, _ stride: Int32) -> Int32 {
    guard let engine = pointer(handle),
          let pixels = address(env, gray, bytes: imageBytes(width, height, stride)) else { return -1 }
    return baekarAddMarker(engine, pixels.assumingMemoryBound(to: UInt8.self), width, height, stride)
}

@c(Java_com_baekar_engine_BaekAR_nativeStart)
public func jniStart(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64) -> Int32 {
    pointer(handle).map(baekarStart) ?? -1
}

@c(Java_com_baekar_engine_BaekAR_nativeProcess)
public func jniProcess(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ gray: UnsafeRawPointer?,
                       _ width: Int32, _ height: Int32, _ stride: Int32, _ fx: Double, _ fy: Double,
                       _ cx: Double, _ cy: Double, _ motion: UnsafeRawPointer?, _ out: UnsafeRawPointer?) -> Int32 {
    guard let engine = pointer(handle),
          let pixels = address(env, gray, bytes: imageBytes(width, height, stride)) else { return -1 }
    let markers = Unmanaged<NativeEngine>.fromOpaque(engine).takeUnretainedValue().count
    guard let values = address(env, out, bytes: markers * valuesPerMarker * 4, elementSize: 4) else { return -1 }
    return baekarProcess(engine, pixels.assumingMemoryBound(to: UInt8.self), width, height, stride, fx, fy, cx, cy,
                         address(env, motion, bytes: 12 * 8, elementSize: 8)?.assumingMemoryBound(to: Double.self),
                         values.assumingMemoryBound(to: Float.self))
}

@c(Java_com_baekar_engine_VisualOdometry_nativeCreate)
public func jniOdometryCreate(_ env: JNIEnv, _ type: UnsafeRawPointer?) -> Int64 { Int64(Int(bitPattern: baekarOdometryCreate())) }

@c(Java_com_baekar_engine_VisualOdometry_nativeDestroy)
public func jniOdometryDestroy(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64) { baekarOdometryDestroy(pointer(handle)) }

@c(Java_com_baekar_engine_VisualOdometry_nativeUpdate)
public func jniOdometryUpdate(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ gray: UnsafeRawPointer?,
                              _ width: Int32, _ height: Int32, _ stride: Int32, _ fx: Double, _ fy: Double,
                              _ cx: Double, _ cy: Double, _ motion: UnsafeRawPointer?, _ out: UnsafeRawPointer?) -> Int32 {
    guard let odometry = pointer(handle),
          let pixels = address(env, gray, bytes: imageBytes(width, height, stride)),
          let values = address(env, out, bytes: 12 * 4, elementSize: 4) else { return -1 }
    return baekarOdometryUpdate(odometry, pixels.assumingMemoryBound(to: UInt8.self), width, height, stride, fx, fy, cx, cy,
                                address(env, motion, bytes: 12 * 8, elementSize: 8)?.assumingMemoryBound(to: Double.self),
                                values.assumingMemoryBound(to: Float.self))
}

@c(Java_com_baekar_engine_ScaleEstimator_nativeCreate)
public func jniScaleCreate(_ env: JNIEnv, _ type: UnsafeRawPointer?) -> Int64 { Int64(Int(bitPattern: baekarScaleCreate())) }

@c(Java_com_baekar_engine_ScaleEstimator_nativeDestroy)
public func jniScaleDestroy(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64) { baekarScaleDestroy(pointer(handle)) }

@c(Java_com_baekar_engine_ScaleEstimator_nativeAdd)
public func jniScaleAdd(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ time: Double, _ x: Double, _ y: Double, _ z: Double) {
    if let scale = pointer(handle) { baekarScaleAdd(scale, time, x, y, z) }
}

@c(Java_com_baekar_engine_ScaleEstimator_nativeUpdate)
public func jniScaleUpdate(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ time: Double, _ pose: UnsafeRawPointer?,
                           _ out: UnsafeRawPointer?) -> Int32 {
    guard let scale = pointer(handle), let values = address(env, out, bytes: 5 * 8, elementSize: 8) else { return -1 }
    return baekarScaleUpdate(scale, time, address(env, pose, bytes: 12 * 4, elementSize: 4)?.assumingMemoryBound(to: Float.self),
                             values.assumingMemoryBound(to: Double.self))
}

/// 0 when the bytes are not a map.
@c(Java_com_baekar_engine_SpatialMemory_nativeCreate)
public func jniMemoryCreate(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ map: UnsafeRawPointer?, _ length: Int32) -> Int64 {
    guard map != nil else { return Int64(Int(bitPattern: baekarMemoryCreate(nil, 0))) }
    guard length > 0, let bytes = address(env, map, bytes: Int(length)) else { return 0 }
    return Int64(Int(bitPattern: baekarMemoryCreate(bytes.assumingMemoryBound(to: UInt8.self), Int64(length))))
}

@c(Java_com_baekar_engine_SpatialMemory_nativeDestroy)
public func jniMemoryDestroy(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64) { baekarMemoryDestroy(pointer(handle)) }

@c(Java_com_baekar_engine_SpatialMemory_nativeAddAcceleration)
public func jniMemoryAddAcceleration(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ time: Double, _ x: Double, _ y: Double, _ z: Double) {
    if let memory = pointer(handle) { baekarMemoryAddAcceleration(memory, time, x, y, z) }
}

@c(Java_com_baekar_engine_SpatialMemory_nativeUpdate)
public func jniMemoryUpdate(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ gray: UnsafeRawPointer?,
                            _ width: Int32, _ height: Int32, _ stride: Int32, _ fx: Double, _ fy: Double,
                            _ cx: Double, _ cy: Double, _ time: Double, _ motion: UnsafeRawPointer?, _ out: UnsafeRawPointer?) -> Int32 {
    guard let memory = pointer(handle),
          let pixels = address(env, gray, bytes: imageBytes(width, height, stride)),
          let values = address(env, out, bytes: 12 * 4, elementSize: 4) else { return -1 }
    return baekarMemoryUpdate(memory, pixels.assumingMemoryBound(to: UInt8.self), width, height, stride, fx, fy, cx, cy, time,
                              address(env, motion, bytes: 12 * 8, elementSize: 8)?.assumingMemoryBound(to: Double.self),
                              values.assumingMemoryBound(to: Float.self))
}

@c(Java_com_baekar_engine_SpatialMemory_nativeSave)
public func jniMemorySave(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ out: UnsafeRawPointer?, _ capacity: Int32) -> Int64 {
    guard let memory = pointer(handle) else { return -1 }
    return baekarMemorySave(memory, address(env, out, bytes: Int(capacity))?.assumingMemoryBound(to: UInt8.self), Int64(capacity))
}

@c(Java_com_baekar_engine_SpatialMemory_nativeMetresPerUnit)
public func jniMemoryMetresPerUnit(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64) -> Double {
    pointer(handle).map(baekarMemoryMetresPerUnit) ?? 0
}

/// `name` ends with a zero. A NULL pose removes the anchor.
@c(Java_com_baekar_engine_SpatialMemory_nativeSetAnchor)
public func jniMemorySetAnchor(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ name: UnsafeRawPointer?, _ length: Int32,
                               _ pose: UnsafeRawPointer?) -> Int32 {
    guard let memory = pointer(handle), length > 0, let bytes = address(env, name, bytes: Int(length))?.assumingMemoryBound(to: UInt8.self),
          bytes[Int(length) - 1] == 0 else { return -1 }
    guard pose != nil else {
        baekarMemoryRemoveAnchor(memory, bytes)
        return 0
    }
    guard let values = address(env, pose, bytes: 12 * 4, elementSize: 4) else { return -1 }
    return baekarMemorySetAnchor(memory, bytes, values.assumingMemoryBound(to: Float.self))
}

@c(Java_com_baekar_engine_SpatialMemory_nativeGetAnchor)
public func jniMemoryGetAnchor(_ env: JNIEnv, _ type: UnsafeRawPointer?, _ handle: Int64, _ index: Int32, _ name: UnsafeRawPointer?,
                               _ capacity: Int32, _ pose: UnsafeRawPointer?) -> Int32 {
    guard let memory = pointer(handle) else { return -1 }
    return baekarMemoryGetAnchor(memory, index, address(env, name, bytes: Int(capacity))?.assumingMemoryBound(to: UInt8.self), capacity,
                                 address(env, pose, bytes: 12 * 4, elementSize: 4)?.assumingMemoryBound(to: Float.self))
}
