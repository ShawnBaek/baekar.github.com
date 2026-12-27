package com.baekar.engine

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * One accelerometer reading in m/s² about the camera's axes (x right, y down, z forward), with gravity
 * as the sensor feels it. [nanoseconds] is on the clock of the frames.
 */
class Acceleration(val nanoseconds: Long, val x: Double, val y: Double, val z: Double)

/**
 * Finds real sizes for [VisualOdometry] from the accelerometer.
 *
 *     val motion = MotionTracker(context, sensorOrientation, withAcceleration = true)
 *     val scale = ScaleEstimator()
 *     // For every frame:
 *     val pose = odometry.update(...)
 *     val known = scale.update(pose, middleOfExposure, motion.accelerations())
 *     if (known != null) metres = units * known.metresPerUnit
 *     scale.close()
 *
 * It needs changes of speed, such as steps or a hand that starts and stops.
 *
 * Use an instance from one thread at a time.
 */
class ScaleEstimator : AutoCloseable {
    /**
     * @property metresPerUnit length of one unit of the odometry's world.
     * @property uncertainty relative error to expect, one standard deviation.
     * @property down the direction in which things fall, in the odometry's world.
     */
    class Estimate(val metresPerUnit: Double, val uncertainty: Double, val down: DoubleArray)

    private val pose = ByteBuffer.allocateDirect(12 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private val out = ByteBuffer.allocateDirect(5 * 8).order(ByteOrder.nativeOrder()).asDoubleBuffer()
    private var handle = nativeCreate()

    /**
     * @param worldFromCamera the result of [VisualOdometry.update]; null starts over.
     * @param nanoseconds middle of the exposure, on the clock of the readings.
     * @param accelerations new readings since the last call. They may arrive later than their frame.
     * @return null while the movement so far does not tell the scale.
     */
    fun update(worldFromCamera: FloatArray?, nanoseconds: Long, accelerations: List<Acceleration>): Estimate? {
        check(handle != 0L) { "this ScaleEstimator is closed" }
        for (a in accelerations) nativeAdd(handle, a.nanoseconds * 1e-9, a.x, a.y, a.z)
        if (worldFromCamera != null) {
            require(worldFromCamera.size == 12) { "worldFromCamera has 12 values" }
            pose.clear()
            pose.put(worldFromCamera)
        }
        if (nativeUpdate(handle, nanoseconds * 1e-9, if (worldFromCamera != null) pose else null, out) != 1) return null
        return Estimate(out.get(0), out.get(1), DoubleArray(3) { out.get(2 + it) })
    }

    override fun close() {
        if (handle != 0L) nativeDestroy(handle)
        handle = 0
    }

    private external fun nativeCreate(): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeAdd(handle: Long, time: Double, x: Double, y: Double, z: Double)
    private external fun nativeUpdate(handle: Long, time: Double, pose: java.nio.FloatBuffer?, out: java.nio.DoubleBuffer): Int

    private companion object {
        init { System.loadLibrary("BaekARNative") }
    }
}
