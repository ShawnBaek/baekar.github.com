package com.baekar.demo

import android.graphics.Bitmap
import android.os.Handler
import android.os.HandlerThread
import com.baekar.engine.HandTracker
import com.baekar.engine.PinchGesture
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicBoolean

/** What was seen in one picture. Positions are in pixels of the camera picture. */
class HandResult(val joints: FloatArray?, val isPinching: Boolean, val milliseconds: Float)

/**
 * Finds the hand on a thread of its own, always in the newest picture, so that a slow phone still
 * shows a smooth camera. [show] is called on that thread.
 */
class HandWorker(loadModel: () -> ByteArray, private val show: (HandResult) -> Unit, failed: (Throwable) -> Unit) : AutoCloseable {
    private val thread = HandlerThread("hand").also { it.start() }
    private val handler = Handler(thread.looper)
    private val busy = AtomicBoolean(true)
    private val pinch = PinchGesture()
    private var tracker: HandTracker? = null
    private var pixels = ByteBuffer.allocateDirect(0)

    init {
        handler.post {
            try {
                tracker = HandTracker(loadModel())
                busy.set(false)
            } catch (e: Exception) {
                failed(e)  // stays busy: no picture is taken
            }
        }
    }

    /** Leaves the picture out when the last one is still being worked on. */
    fun submit(picture: Bitmap) {
        if (!busy.compareAndSet(false, true)) return
        handler.post {
            if (pixels.capacity() < picture.byteCount) pixels = ByteBuffer.allocateDirect(picture.byteCount)
            pixels.clear()
            picture.copyPixelsToBuffer(pixels)  // ARGB_8888 lies in memory as red, green, blue, alpha
            val start = System.nanoTime()
            val joints = tracker?.update(pixels, picture.width, picture.height, picture.rowBytes, channels = 4)
            show(HandResult(joints, pinch.update(joints), (System.nanoTime() - start) / 1e6f))
            busy.set(false)
        }
    }

    override fun close() {
        thread.quitSafely()
        thread.join()
        tracker?.close()
        tracker = null
    }
}
