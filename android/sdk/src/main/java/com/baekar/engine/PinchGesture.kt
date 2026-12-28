package com.baekar.engine

import kotlin.math.hypot

/**
 * Recognizes thumb and index fingertip held together, in the joints of [HandTracker]. The same rules
 * as PinchGesture in Swift: the distance is measured in palm lengths, so it does not depend on how far
 * the hand is, and it starts and ends at different distances so that it does not flicker.
 */
class PinchGesture(private val startRatio: Float = 0.25f, private val endRatio: Float = 0.40f) {
    var isPinching = false
        private set

    /** @param joints from [HandTracker.update]; null without a hand. Returns [isPinching]. */
    fun update(joints: FloatArray?): Boolean {
        isPinching = joints != null && distance(joints, WRIST, MIDDLE_BASE).let { palm ->
            palm >= 1 && distance(joints, THUMB_TIP, INDEX_TIP) / palm < if (isPinching) endRatio else startRatio
        }
        return isPinching
    }

    private fun distance(p: FloatArray, a: Int, b: Int) = hypot(p[2 * a] - p[2 * b], p[2 * a + 1] - p[2 * b + 1])

    private companion object {
        const val WRIST = 0
        const val THUMB_TIP = 4
        const val INDEX_TIP = 8
        const val MIDDLE_BASE = 9
    }
}
