package com.music.bitchord.playback.output

import com.music.bitchord.playback.audio.bitperfect.RawDsdFallbackException

/**
 * What to do when the audio output itself fails. The track is not at fault, so
 * it is never skipped for this: the same output is tried again, then Android's
 * own choice of output, then the first output once more after a longer rest. Only
 * after that does playback wait for the listener or a new output.
 */
internal class AudioErrorRecovery(private val clock: () -> Long) {
    enum class Step { RETRY, SYSTEM_DEFAULT, RETRY_LATER, STOP }

    private var failures = 0
    /** When the last failure, and the rest its step takes first, was over. */
    private var quietFromMs = 0L
    private var retryDueUntilMs = 0L
    private var lastRawDsdFallbackAtMs = 0L

    /**
     * A retry of the failed output is waiting its turn. Anything else that
     * would prepare the player in that gap (a party catching up) would use up
     * the next step before the output it switches to is in place.
     */
    val retryPending: Boolean
        @Synchronized get() = clock() < retryDueUntilMs

    @Synchronized
    fun next(): Step {
        val now = clock()
        if (failures > 0 && now - quietFromMs > QUIET_MS) failures = 0
        failures++
        val step = when (failures) {
            1 -> Step.RETRY
            2 -> Step.SYSTEM_DEFAULT
            3 -> Step.RETRY_LATER
            else -> Step.STOP
        }
        // Its own rest must not pass for a quiet spell, or a dead output is retried for ever.
        quietFromMs = if (step == Step.RETRY_LATER) {
            now + RETRY_LATER_DELAY_MS + OutputErrorRecoverer.HANDBACK_WAIT_MS
        } else {
            now
        }
        retryDueUntilMs = when (step) {
            Step.STOP -> 0L
            Step.RETRY_LATER -> now + RETRY_LATER_DELAY_MS + RETRY_WINDOW_MS
            else -> now + RETRY_WINDOW_MS
        }
        return step
    }

    /**
     * Grants one strike-free re-prepare per [RAW_DSD_FALLBACK_WINDOW_MS] when raw DSD
     * intentionally falls back to 176.4 kHz PCM so Direct USB is not disabled by [Step.SYSTEM_DEFAULT].
     * A repeat within the same window returns false and escalates through [next].
     */
    @Synchronized
    fun allowRawDsdFallback(): Boolean {
        val now = clock()
        if (lastRawDsdFallbackAtMs != 0L && now - lastRawDsdFallbackAtMs <= RAW_DSD_FALLBACK_WINDOW_MS) {
            return false
        }
        lastRawDsdFallbackAtMs = now
        retryDueUntilMs = now + RETRY_WINDOW_MS
        return true
    }

    /** A new output starts with a clean record. */
    @Synchronized
    fun reset() {
        failures = 0
        retryDueUntilMs = 0L
        lastRawDsdFallbackAtMs = 0L
    }

    companion object {
        /**
         * Failures further apart than this are separate. Longer than the 10 s Media3
         * takes to notice a player without progress, or a silent output would be
         * retried for ever as if each failure were the first.
         */
        const val QUIET_MS = 15_000L

        /** The rest an output gets before [Step.RETRY_LATER] tries it once more. */
        const val RETRY_LATER_DELAY_MS = 5_000L

        /** Minimum spacing between strike-free raw-DSD -> PCM fallbacks before escalating. */
        const val RAW_DSD_FALLBACK_WINDOW_MS = 5_000L

        /** Covers the service's delay before it tries again, with room for the prepare. */
        const val RETRY_WINDOW_MS = 1_000L

        /** Media3's audio track error codes are the 5000s. */
        fun isOutputError(errorCode: Int): Boolean = errorCode in 5000..5999

        /**
         * Media3's audio output errors (5000s), plus a stuck-playing timeout (1003)
         * caused by [androidx.media3.common.util.StuckPlayerException] when a wedged
         * audio sink stops advancing playback position or never reports the end of the
         * track. Buffering timeouts remain
         * stream recovery errors.
         */
        @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
        fun isOutputError(error: androidx.media3.common.PlaybackException): Boolean =
            isOutputError(error.errorCode) || isStuckPlayingError(error.errorCode, error.cause)

        @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
        internal fun findRawDsdFallback(error: androidx.media3.common.PlaybackException): RawDsdFallbackException? {
            var current: Throwable? = error.cause
            var depth = 0
            while (current != null && depth < 8) {
                if (current is RawDsdFallbackException) return current
                current = current.cause
                depth++
            }
            return null
        }

        @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
        internal fun isStuckPlayingError(errorCode: Int, cause: Throwable?): Boolean {
            if (errorCode != androidx.media3.common.PlaybackException.ERROR_CODE_TIMEOUT) return false
            var current = cause
            var depth = 0
            while (current != null && depth < 8) {
                if (current is androidx.media3.common.util.StuckPlayerException) {
                    return current.stuckType == androidx.media3.common.util.StuckPlayerException.STUCK_PLAYING_NO_PROGRESS ||
                        current.stuckType == androidx.media3.common.util.StuckPlayerException.STUCK_PLAYING_NOT_ENDING
                }
                current = current.cause
                depth++
            }
            return false
        }
    }
}
