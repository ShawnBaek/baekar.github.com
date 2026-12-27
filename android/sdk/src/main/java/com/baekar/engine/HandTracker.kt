package com.baekar.engine

import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Finds the 21 joints of one hand in camera pictures.
 *
 *     val tracker = HandTracker(assets.open("hand.baekarnet").readBytes())
 *     val joints = tracker.update(plane.buffer, width, height, plane.rowStride, channels = 4)
 *     tracker.close()
 *
 * The model is a file of its own; `tools/models/convert_hand.py` in the BaekAR repository makes it.
 * Use an instance from one thread at a time, and not the main thread.
 */
class HandTracker(model: ByteArray) : AutoCloseable {
    private val out = ByteBuffer.allocateDirect(JOINTS * 2 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
    private var handle = nativeCreate(ByteBuffer.allocateDirect(model.size).put(model), model.size)

    init { require(handle != 0L) { "not a hand model; make one with tools/models/convert_hand.py" } }

    /**
     * @param pixels 8 bits per channel in a direct buffer: RGBA_8888 of an ImageAnalysis, or only the
     *   Y plane of a YUV_420_888 image with 1 channel. Colour is what the model was trained with.
     * @param stride bytes per row.
     * @param channels bytes per pixel: 4, 3 or 1.
     * @return x and y of each joint in pixels, or null without a hand. The order is that of MediaPipe:
     *   wrist, then four joints per finger from thumb to little finger, each ending at the tip.
     */
    fun update(pixels: ByteBuffer, width: Int, height: Int, stride: Int, channels: Int = 4): FloatArray? {
        check(handle != 0L) { "this HandTracker is closed" }
        require(pixels.isDirect) { "pixels must be a direct buffer" }
        val result = nativeUpdate(handle, pixels, width, height, stride, channels, out)
        require(result >= 0) { "pixels holds fewer than $width x $height pixels of $channels bytes with a stride of $stride" }
        return if (result == 1) FloatArray(JOINTS * 2) { out.get(it) } else null
    }

    override fun close() {
        if (handle != 0L) nativeDestroy(handle)
        handle = 0
    }

    private external fun nativeCreate(model: ByteBuffer, length: Int): Long
    private external fun nativeDestroy(handle: Long)
    private external fun nativeUpdate(handle: Long, pixels: ByteBuffer, width: Int, height: Int, stride: Int, channels: Int,
                                      out: java.nio.FloatBuffer): Int

    companion object {
        const val JOINTS = 21

        init { System.loadLibrary("BaekARNative") }
    }
}
