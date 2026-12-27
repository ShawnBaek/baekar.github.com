package com.baekar.engine

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.HandlerThread

/**
 * What the motion sensors say about the camera while one frame was taken.
 *
 * @property orientation world_from_camera in the middle of the exposure, 3 x 3, row by row. Its world
 *   is arbitrary and may drift.
 * @property turnDuringExposure how the camera turned while the shutter was open, as axis times angle in
 *   radians. Camera axes: x right, y down, z forward.
 */
class CameraMotion(val orientation: DoubleArray, val turnDuringExposure: DoubleArray = DoubleArray(3)) {
    init { require(orientation.size == 9 && turnDuringExposure.size == 3) { "orientation has 9 values and turnDuringExposure 3" } }
}

/**
 * Follows the direction of the back camera with the phone's own sensors. Needs no permission.
 *
 *     val motion = MotionTracker(context, sensorOrientation)
 *     ar.process(..., motion = motion.at(middleOfExposure, exposure))
 *     motion.close()
 *
 * @param sensorOrientation CameraCharacteristics.SENSOR_ORIENTATION of the camera.
 * @param withAcceleration also reads the accelerometer, for [ScaleEstimator].
 */
class MotionTracker(context: Context, sensorOrientation: Int, withAcceleration: Boolean = false) : AutoCloseable, SensorEventListener {
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    // Its own thread, so readings are there even while a frame is processed.
    private val thread = HandlerThread("motion").also { it.start() }
    private val history = OrientationHistory(sensorOrientation)
    private val accelerations = ArrayList<Acceleration>()

    /** False when the device has no suitable sensor; [at] then always returns null. */
    val isAvailable: Boolean = sensors.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)?.let {
        sensors.registerListener(this, it, 5000, Handler(thread.looper))
    } ?: false

    init {
        if (withAcceleration) sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)?.let {
            sensors.registerListener(this, it, 5000, Handler(thread.looper))
        }
    }

    /**
     * The motion for a frame, or null when there are no readings around that time.
     *
     * @param nanoseconds middle of the exposure on the clock of SystemClock.elapsedRealtimeNanos.
     * @param exposure how long the shutter was open, in nanoseconds; 0 when unknown.
     */
    fun at(nanoseconds: Long, exposure: Long = 0): CameraMotion? = history.at(nanoseconds, exposure)

    /** The accelerometer readings since the last call; at most the newest ten seconds or so. */
    fun accelerations(): List<Acceleration> = synchronized(accelerations) {
        accelerations.toList().also { accelerations.clear() }
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type == Sensor.TYPE_ACCELEROMETER) {
            val a = history.camera(DoubleArray(3) { event.values[it].toDouble() })
            synchronized(accelerations) {
                if (accelerations.size >= 4000) accelerations.subList(0, 2000).clear()
                accelerations.add(Acceleration(event.timestamp, a[0], a[1], a[2]))
            }
            return
        }
        val q = FloatArray(4)
        SensorManager.getQuaternionFromVector(q, event.values)
        history.add(event.timestamp, doubleArrayOf(q[0].toDouble(), q[1].toDouble(), q[2].toDouble(), q[3].toDouble()))
    }

    override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) {}

    override fun close() {
        sensors.unregisterListener(this)
        thread.quitSafely()
    }
}

/** Orientations of the last two seconds as quaternions (w, x, y, z), world_from_device. */
internal class OrientationHistory(sensorOrientation: Int) {
    private class Reading(val time: Long, val q: DoubleArray)
    private val readings = ArrayDeque<Reading>()
    private val cos = Math.cos(Math.toRadians(sensorOrientation.toDouble()))
    private val sin = Math.sin(Math.toRadians(sensorOrientation.toDouble()))

    @Synchronized fun add(time: Long, q: DoubleArray) {
        val last = readings.lastOrNull()
        if (last != null && time <= last.time) return
        // q and -q are the same orientation; the same sign lets neighbours be mixed.
        val flip = last != null && (0..3).sumOf { last.q[it] * q[it] } < 0
        readings.addLast(Reading(time, if (flip) DoubleArray(4) { -q[it] } else q))
        while (time - readings.first().time > 2_000_000_000L) readings.removeFirst()
    }

    @Synchronized fun at(time: Long, exposure: Long): CameraMotion? {
        val middle = quaternion(time) ?: return null
        val start = quaternion(time - exposure / 2)
        val end = quaternion(time + exposure / 2)
        val turn = if (exposure > 0 && start != null && end != null) camera(turn(start, end)) else DoubleArray(3)
        return CameraMotion(worldFromCamera(middle), turn)
    }

    /** Mixed from the readings on both sides; null outside them or in a gap of more than 0.1 s. */
    private fun quaternion(time: Long): DoubleArray? {
        val i = readings.indexOfLast { it.time <= time }
        if (i < 0) return null
        val a = readings[i]
        if (a.time == time) return a.q
        val b = readings.getOrNull(i + 1) ?: return null
        if (b.time - a.time > 100_000_000L) return null
        val s = (time - a.time).toDouble() / (b.time - a.time)
        val q = DoubleArray(4) { a.q[it] * (1 - s) + b.q[it] * s }
        val length = Math.sqrt(q.sumOf { it * it })
        return DoubleArray(4) { q[it] / length }
    }

    /** Axis times angle of the small turn from a to b, in device axes. */
    private fun turn(a: DoubleArray, b: DoubleArray) = doubleArrayOf(
        2 * (a[0] * b[1] - a[1] * b[0] - a[2] * b[3] + a[3] * b[2]),
        2 * (a[0] * b[2] + a[1] * b[3] - a[2] * b[0] - a[3] * b[1]),
        2 * (a[0] * b[3] - a[1] * b[2] + a[2] * b[1] - a[3] * b[0]))

    /** From device axes (x right, y up, z out of the screen) to camera axes. */
    fun camera(v: DoubleArray) = doubleArrayOf(cos * v[0] - sin * v[1], -sin * v[0] - cos * v[1], -v[2])

    private fun worldFromCamera(q: DoubleArray): DoubleArray {
        val (w, x, y, z) = q
        val r = doubleArrayOf(
            1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w),
            2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w),
            2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y))
        // Each row is a device vector; camera() of it is the row in camera axes.
        return DoubleArray(9).also { for (row in 0..2) camera(r.copyOfRange(3 * row, 3 * row + 3)).copyInto(it, 3 * row) }
    }
}
