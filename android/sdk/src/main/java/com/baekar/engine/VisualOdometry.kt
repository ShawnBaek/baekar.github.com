package com.baekar.engine

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Follows a moving camera through an unknown place, without a marker.
 *
 *     val odometry = VisualOdometry()
 *     val pose = odometry.update(yPlane.buffer, width, height, yPlane.rowStride, camera, motion)
 *     odometry.close()
 *
 * Move the phone sideways a little to start: turning on the spot shows no depth. The world begins at
 * the first camera position. One camera cannot tell sizes, so 1 unit is the typical distance of the
 * scene at the start.
 *
 * Use an instance from one thread at a time.
 */
class VisualOdometry : AutoCloseable {
    enum class State {
        /** Waiting for enough sideways movement. */
        STARTING,
        TRACKING,
        /** The view changed too much. The next frame starts a new world. */
        LOST
    }

    private val sensors = ByteBuffer.allocateDirect(12 * 8).order(ByteOrder.nativeOrder()).asDoubleBuffer()
    private val out = ByteBuffer.allocateDirect(12 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private var handle = nativeCreate()

    var state = State.STARTING
        private set

    /**
     * @param gray 8-bit brightness in a direct buffer, such as the Y plane of a YUV_420_888 image.
     * @param stride bytes per row.
     * @param camera must be right; unlike for markers, a typical camera is not enough.
     * @param motion from [MotionTracker]; helps through fast turns and at the start.
     * @return world_from_camera, 3 rows of 4, row by row; null unless [state] is TRACKING.
     */
    fun update(gray: ByteBuffer, width: Int, height: Int, stride: Int = width, camera: CameraIntrinsics,
               motion: CameraMotion? = null): FloatArray? {
        check(handle != 0L) { "this VisualOdometry is closed" }
        require(gray.isDirect) { "gray must be a direct buffer" }
        if (motion != null) {
            sensors.clear()
            sensors.put(motion.orientation).put(motion.turnDuringExposure)
        }
        val result = nativeUpdate(handle, gray, width, height, stride, camera.fx, camera.fy, camera.cx, camera.cy,
                                  if (motion != null) sensors else null, out)
        require(result >= 0) { "gray holds fewer than $width x $height pixels with a stride of $stride" }
        state = State.entries[result]
        return if (state == State.TRACKING) FloatArray(12) { out.get(it) } else null
    }

    override fun close() {
        if (handle != 0L) nativeDestroy(handle)
        handle = 0
    }

    private external fun nativeCreate(): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeUpdate(handle: Long, gray: ByteBuffer, width: Int, height: Int, stride: Int,
                                      fx: Double, fy: Double, cx: Double, cy: Double,
                                      motion: java.nio.DoubleBuffer?, out: java.nio.FloatBuffer): Int

    private companion object {
        init { System.loadLibrary("BaekARNative") }
    }
}
