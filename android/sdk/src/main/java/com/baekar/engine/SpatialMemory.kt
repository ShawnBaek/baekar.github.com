package com.baekar.engine

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Remembers places: finds the camera where it has been before, now or on another day.
 *
 *     val memory = SpatialMemory(if (file.exists()) file.readBytes() else null)
 *     val pose = memory.update(yPlane.buffer, width, height, yPlane.rowStride, camera, motion)
 *     if (pose != null) memory.setAnchor("recipe", pose)
 *     file.writeBytes(memory.save())
 *     memory.close()
 *
 * Move the phone sideways a little to start. Use an instance from one thread at a time.
 *
 * @param map what [save] returned earlier; null starts with an empty map.
 * @throws IllegalArgumentException when [map] is damaged or not a map.
 */
class SpatialMemory(map: ByteArray? = null) : AutoCloseable {
    enum class State {
        /** The map is empty and the camera has not moved sideways enough yet. */
        STARTING,
        /** The camera's place in the map is known. */
        TRACKING,
        /** There is a map, but this place has not been recognized yet. */
        SEARCHING
    }

    /** Something left at a place. [pose] is map_from_anchor, 3 rows of 4, row by row. */
    class Anchor(val name: String, val pose: FloatArray)

    private val sensors = ByteBuffer.allocateDirect(12 * 8).order(ByteOrder.nativeOrder()).asDoubleBuffer()
    private val out = ByteBuffer.allocateDirect(12 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private var handle = nativeCreate(map?.let { direct(it) }, map?.size ?: 0)

    init { require(handle != 0L) { "these bytes are not a BaekAR map, or they are damaged" } }

    var state = State.STARTING
        private set

    /** Length of one map unit; null until the accelerometer has told. */
    val metresPerUnit: Double? get() = nativeMetresPerUnit(open()).takeIf { it > 0 }

    /** What people left here. */
    val anchors: List<Anchor>
        get() {
            val found = ArrayList<Anchor>()
            while (true) {
                val length = nativeGetAnchor(open(), found.size, null, 0, out)
                if (length < 0) return found
                val name = ByteBuffer.allocateDirect(length + 1)
                nativeGetAnchor(open(), found.size, name, length + 1, out)
                found.add(Anchor(String(ByteArray(length) { name.get(it) }, Charsets.UTF_8), FloatArray(12) { out.get(it) }))
            }
        }

    /**
     * @param gray 8-bit brightness in a direct buffer, such as the Y plane of a YUV_420_888 image.
     * @param stride bytes per row.
     * @param camera must be right; unlike for markers, a typical camera is not enough.
     * @param motion from [MotionTracker]; helps through fast turns and at the start.
     * @param nanoseconds middle of the exposure; needed only with [accelerations].
     * @param accelerations from [MotionTracker.accelerations]; gives the map real sizes.
     * @return map_from_camera, 3 rows of 4, row by row; null unless [state] is TRACKING.
     */
    fun update(gray: ByteBuffer, width: Int, height: Int, stride: Int = width, camera: CameraIntrinsics,
               motion: CameraMotion? = null, nanoseconds: Long = 0, accelerations: List<Acceleration> = emptyList()): FloatArray? {
        open()
        require(gray.isDirect) { "gray must be a direct buffer" }
        if (motion != null) {
            sensors.clear()
            sensors.put(motion.orientation).put(motion.turnDuringExposure)
        }
        for (a in accelerations) nativeAddAcceleration(handle, a.nanoseconds * 1e-9, a.x, a.y, a.z)
        val result = nativeUpdate(handle, gray, width, height, stride, camera.fx, camera.fy, camera.cx, camera.cy,
                                  nanoseconds * 1e-9, if (motion != null) sensors else null, out)
        require(result >= 0) { "gray holds fewer than $width x $height pixels with a stride of $stride" }
        state = when (result) { 0 -> State.STARTING; 1 -> State.TRACKING; else -> State.SEARCHING }
        return if (state == State.TRACKING) FloatArray(12) { out.get(it) } else null
    }

    /**
     * Leaves something at a place; an anchor of the same name moves there.
     *
     * @param pose map_from_anchor, for example a camera pose from [update].
     */
    fun setAnchor(name: String, pose: FloatArray) {
        require(pose.size == 12) { "pose has 12 values" }
        out.clear()
        out.put(pose)
        val bytes = (name + "\u0000").toByteArray(Charsets.UTF_8)
        check(nativeSetAnchor(open(), direct(bytes), bytes.size, out) == 0) { "the map is still empty, or pose is not a rotation and a position" }
    }

    fun removeAnchor(name: String) {
        val bytes = (name + "\u0000").toByteArray(Charsets.UTF_8)
        nativeSetAnchor(open(), direct(bytes), bytes.size, null)
    }

    /** The map as bytes, for a file. */
    fun save(): ByteArray {
        val size = nativeSave(open(), null, 0).toInt()
        val bytes = ByteBuffer.allocateDirect(size)
        nativeSave(handle, bytes, size)
        return ByteArray(size).also { bytes.get(it) }
    }

    override fun close() {
        if (handle != 0L) nativeDestroy(handle)
        handle = 0
    }

    private fun open(): Long = handle.also { check(it != 0L) { "this SpatialMemory is closed" } }
    private fun direct(bytes: ByteArray): ByteBuffer = ByteBuffer.allocateDirect(bytes.size).also { it.put(bytes) }

    private external fun nativeCreate(map: ByteBuffer?, length: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeAddAcceleration(handle: Long, time: Double, x: Double, y: Double, z: Double)
    private external fun nativeUpdate(handle: Long, gray: ByteBuffer, width: Int, height: Int, stride: Int,
                                      fx: Double, fy: Double, cx: Double, cy: Double, time: Double,
                                      motion: java.nio.DoubleBuffer?, out: java.nio.FloatBuffer): Int
    private external fun nativeSave(handle: Long, out: ByteBuffer?, capacity: Int): Long
    private external fun nativeMetresPerUnit(handle: Long): Double
    private external fun nativeSetAnchor(handle: Long, name: ByteBuffer, length: Int, pose: java.nio.FloatBuffer?): Int
    private external fun nativeGetAnchor(handle: Long, index: Int, name: ByteBuffer?, capacity: Int, pose: java.nio.FloatBuffer): Int

    private companion object {
        init { System.loadLibrary("BaekARNative") }
    }
}
