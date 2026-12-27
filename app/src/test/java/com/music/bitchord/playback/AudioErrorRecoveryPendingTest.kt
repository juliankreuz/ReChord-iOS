package com.music.bitchord.playback

import com.music.bitchord.playback.output.AudioErrorRecovery
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioErrorRecoveryPendingTest {

    private var now = 100_000L
    private val recovery = AudioErrorRecovery { now }

    @Test
    fun aRetryIsPendingForAShortWindowAfterEachStepThatRetries() {
        assertEquals(AudioErrorRecovery.Step.RETRY, recovery.next())
        assertTrue(recovery.retryPending)
        now += AudioErrorRecovery.RETRY_WINDOW_MS
        assertFalse(recovery.retryPending)
    }

    @Test
    fun theSystemDefaultStepIsPendingToo() {
        recovery.next()
        now += 2_000L
        assertEquals(AudioErrorRecovery.Step.SYSTEM_DEFAULT, recovery.next())
        assertTrue(recovery.retryPending)
    }

    @Test
    fun theLateRetryIsPendingUntilItsLongerRestIsOver() {
        repeat(2) { recovery.next() }
        assertEquals(AudioErrorRecovery.Step.RETRY_LATER, recovery.next())
        now += AudioErrorRecovery.RETRY_LATER_DELAY_MS
        assertTrue(recovery.retryPending)
        now += AudioErrorRecovery.RETRY_WINDOW_MS
        assertFalse(recovery.retryPending)
    }

    @Test
    fun theStopStepLeavesNothingPendingSoAPartyMayTryAgain() {
        repeat(3) {
            recovery.next()
            now += 2_000L
        }
        assertEquals(AudioErrorRecovery.Step.STOP, recovery.next())
        assertFalse(recovery.retryPending)
    }

    @Test
    fun resetClearsAPendingRetry() {
        recovery.next()
        recovery.reset()
        assertFalse(recovery.retryPending)
    }
}
