package com.baekar.engine

import android.graphics.Bitmap
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** A picture to look for. Use a sharp one with many corners, at least 200 pixels on each side. */
class Marker(val name: String, val image: Bitmap)

/** Focal lengths and image centre of the camera, in pixels of the frames given to [BaekAR.process]. */
data class CameraIntrinsics(val fx: Double, val fy: Double, val cx: Double, val cy: Double) {
    companion object {
        /** A camera with a field of view of 58 degrees along the longer side. */
        fun typical(width: Int, height: Int): CameraIntrinsics {
            val f = 0.9 * maxOf(width, height)
            return CameraIntrinsics(f, f, (width - 1) / 2.0, (height - 1) / 2.0)
        }
    }
}

/**
 * A marker found in one frame.
 *
 * @property corners x0, y0 ... x3, y3 in frame pixels, clockwise from the marker's top left.
 * @property pose camera_from_marker, 3 rows of 4, row by row. The marker is 1 high, its origin is
 *   the centre, x runs right, y down and z into the marker. The camera looks along z.
 * @property isPredicted not seen in this frame (covered, blurred), but placed by the motion sensors where
 *   it was a moment ago. Good for drawing, not for measuring.
 */
class TrackedMarker(val index: Int, val name: String, val corners: FloatArray, val pose: FloatArray,
                    val isPredicted: Boolean = false)

/**
 * Finds and follows markers in camera frames, on the device.
 *
 *     val ar = BaekAR(listOf(Marker("poster", bitmap)))
 *     val markers = ar.process(yPlane.buffer, width, height, yPlane.rowStride, camera)
 *     ar.close()
 *
 * Use an instance from one thread at a time.
 *
 * @throws IllegalArgumentException when a marker cannot be tracked; the message says why.
 */
class BaekAR(markers: List<Marker>) : AutoCloseable {
    private val names = markers.map { it.name }
    private val out = ByteBuffer.allocateDirect(maxOf(1, markers.size) * VALUES * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private val sensors = ByteBuffer.allocateDirect(12 * 8).order(ByteOrder.nativeOrder()).asDoubleBuffer()
    private var handle = nativeCreate()

    init {
        val problem = markers.firstNotNullOfOrNull { marker ->
            val image = marker.image
            if (nativeAddMarker(handle, gray(image), image.width, image.height, image.width) < 0) "${marker.name} is not a usable image" else null
        } ?: when (nativeStart(handle)) {
            0 -> null
            1 -> "no marker images were given; pass at least one"
            2 -> "a marker has too little texture to track; use a sharp picture with many corners"
            3 -> "two markers look too similar to tell apart; choose distinct images"
            else -> "the engine did not start"
        }
        if (problem != null) {
            close()
            throw IllegalArgumentException(problem)
        }
    }

    /**
     * @param gray 8-bit brightness in a direct buffer, such as the Y plane of a YUV_420_888 image.
     * @param stride bytes per row.
     * @param motion from [MotionTracker]. Keeps markers through fast turns, motion blur and short
     *   occlusion. Needs the right [camera].
     */
    fun process(gray: ByteBuffer, width: Int, height: Int, stride: Int = width,
                camera: CameraIntrinsics = CameraIntrinsics.typical(width, height),
                motion: CameraMotion? = null): List<TrackedMarker> {
        check(handle != 0L) { "this BaekAR is closed" }
        require(gray.isDirect) { "gray must be a direct buffer" }
        if (motion != null) {
            sensors.clear()
            sensors.put(motion.orientation).put(motion.turnDuringExposure)
        }
        val found = nativeProcess(handle, gray, width, height, stride, camera.fx, camera.fy, camera.cx, camera.cy,
                                  if (motion != null) sensors else null, out)
        require(found >= 0) { "gray holds fewer than $width x $height pixels with a stride of $stride" }
        if (found == 0) return emptyList()
        return names.indices.filter { out.get(it * VALUES) != 0f }.map { i ->
            fun values(from: Int, count: Int) = FloatArray(count) { out.get(i * VALUES + from + it) }
            TrackedMarker(i, names[i], values(1, 8), values(9, 12), out.get(i * VALUES) == 2f)
        }
    }

    override fun close() {
        if (handle != 0L) nativeDestroy(handle)
        handle = 0
    }

    private fun gray(image: Bitmap): ByteBuffer {
        val pixels = IntArray(image.width * image.height)
        image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
        val out = ByteBuffer.allocateDirect(pixels.size)
        for (p in pixels) out.put(((299 * (p shr 16 and 255) + 587 * (p shr 8 and 255) + 114 * (p and 255) + 500) / 1000).toByte())
        out.rewind()
        return out
    }

    private external fun nativeCreate(): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeAddMarker(handle: Long, gray: ByteBuffer, width: Int, height: Int, stride: Int): Int
    private external fun nativeStart(handle: Long): Int
    private external fun nativeProcess(handle: Long, gray: ByteBuffer, width: Int, height: Int, stride: Int,
                                       fx: Double, fy: Double, cx: Double, cy: Double,
                                       motion: java.nio.DoubleBuffer?, out: java.nio.FloatBuffer): Int

    private companion object {
        const val VALUES = 21  // BAEKAR_VALUES_PER_MARKER
        init { System.loadLibrary("BaekARNative") }
    }
}
