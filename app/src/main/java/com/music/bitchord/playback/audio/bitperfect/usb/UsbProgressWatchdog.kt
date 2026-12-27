/*
 * Copyright (C) 2026 ReChord Project
 *
 * Licensed under the GNU General Public License v3.0 (GPL-3.0).
 */
package com.music.bitchord.playback.audio.bitperfect.usb

/**
 * Notices a Direct USB stream that was given audio but stopped playing it, which
 * usbdac may report as healthy: some DACs stop taking packets without an error.
 *
 * It counts only time in which the stream should have moved, so a pause, a
 * network stall or a sleeping phone is never mistaken for a fault. Call it from
 * the playback thread.
 */
internal class UsbProgressWatchdog(
    /** Audio usbdac wants queued before it starts, so less than this may rightly sit still. */
    private val startThresholdFrames: Long,
    private val sampleRate: Int,
) {
    enum class Verdict {
        HEALTHY,

        /** Audio is queued, and none of it plays. */
        STALLED,

        /** The end of the track did not play out in time, with more than a moment of it left. */
        DRAIN_TIMED_OUT,

        /** The track is over in all but name: only a moment of it was never confirmed. */
        FINISHED,
    }

    private var confirmed = 0L
    private var stillMs = 0L
    private var drainLeftMs = NO_DRAIN
    private var lastCheckAtMs = NEVER

    /** A new stretch of playback starts: play, pause, flush or a new stream. */
    fun reset() {
        confirmed = 0L
        stillMs = 0L
        drainLeftMs = NO_DRAIN
        lastCheckAtMs = NEVER
    }

    fun check(
        nowMs: Long,
        playing: Boolean,
        acceptedFrames: Long,
        confirmedFrames: Long,
        draining: Boolean,
    ): Verdict {
        val previous = lastCheckAtMs
        lastCheckAtMs = nowMs
        if (!playing) {
            stillMs = 0L
            return Verdict.HEALTHY
        }
        // A long gap means that this thread was not running either, so it proves little.
        val elapsed = if (previous == NEVER) 0L else (nowMs - previous).coerceIn(0L, MAX_STEP_MS)
        val left = (acceptedFrames - confirmedFrames).coerceAtLeast(0L)
        if (confirmedFrames > confirmed) {
            confirmed = confirmedFrames
            stillMs = 0L
        } else {
            stillMs += elapsed
        }
        if (draining) {
            drainLeftMs = if (drainLeftMs == NO_DRAIN) {
                left * 1_000L / sampleRate.coerceAtLeast(1) + DRAIN_GRACE_MS
            } else {
                drainLeftMs - elapsed
            }
            if (stillMs < STALL_MS && drainLeftMs > 0L) return Verdict.HEALTHY
            return if (left <= startThresholdFrames) Verdict.FINISHED else Verdict.DRAIN_TIMED_OUT
        }
        if (left < startThresholdFrames) {
            stillMs = 0L
            return Verdict.HEALTHY
        }
        return if (stillMs >= STALL_MS) Verdict.STALLED else Verdict.HEALTHY
    }

    companion object {
        const val STALL_MS = 2_500L
        const val DRAIN_GRACE_MS = 2_000L
        internal const val MAX_STEP_MS = 1_000L
        private const val NEVER = Long.MIN_VALUE
        private const val NO_DRAIN = Long.MIN_VALUE
    }
}
