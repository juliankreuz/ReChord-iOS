package com.music.bitchord.playback.audio.bitperfect.usb

import com.music.bitchord.playback.audio.bitperfect.usb.UsbProgressWatchdog.Verdict
import org.junit.Assert.assertEquals
import org.junit.Test

class UsbProgressWatchdogTest {
    private var now = 0L
    private val watchdog = UsbProgressWatchdog(startThresholdFrames = 4_800, sampleRate = 48_000)

    private fun check(accepted: Long, confirmed: Long, playing: Boolean = true, draining: Boolean = false) =
        watchdog.check(now, playing, accepted, confirmed, draining)

    /** The last verdict after [ms] in small steps with nothing moving. */
    private fun still(ms: Long, accepted: Long, confirmed: Long, playing: Boolean = true, draining: Boolean = false): Verdict {
        var verdict = check(accepted, confirmed, playing, draining)
        var left = ms
        while (left > 0L && verdict == Verdict.HEALTHY) {
            now += 100L
            left -= 100L
            verdict = check(accepted, confirmed, playing, draining)
        }
        return verdict
    }

    @Test fun queuedAudioThatDoesNotMoveIsAStall() {
        assertEquals(Verdict.HEALTHY, still(UsbProgressWatchdog.STALL_MS - 100, 48_000, 0))
        assertEquals(Verdict.STALLED, still(100, 48_000, 0))
    }

    @Test fun anyProgressStartsTheCountAgain() {
        repeat(5) { round ->
            assertEquals(Verdict.HEALTHY, still(UsbProgressWatchdog.STALL_MS - 100, 480_000, round * 100L + 1))
        }
    }

    @Test fun pausedOrStarvedIsNeverAStall() {
        assertEquals(Verdict.HEALTHY, still(60_000, 48_000, 0, playing = false))
        // Less queued than the DAC needs to start.
        assertEquals(Verdict.HEALTHY, still(60_000, 4_799, 0))
    }

    @Test fun aPhoneThatSleptIsNotAStall() {
        check(48_000, 0)
        now += 60_000L
        assertEquals(Verdict.HEALTHY, check(48_000, 0))
    }

    @Test fun aDrainGetsItsOwnLengthAndGraceWhileItMoves() {
        var confirmed = 0L
        assertEquals(Verdict.HEALTHY, check(480_000, confirmed, draining = true))
        // Ten seconds of audio playing out at half speed: moving, but never done in time.
        var verdict = Verdict.HEALTHY
        while (verdict == Verdict.HEALTHY && now < 60_000L) {
            now += 100L
            confirmed += 2_400L
            verdict = check(480_000, confirmed, draining = true)
        }
        assertEquals(Verdict.DRAIN_TIMED_OUT, verdict)
        assertEquals(10_000L + UsbProgressWatchdog.DRAIN_GRACE_MS, now)
    }

    @Test fun aTrackWhoseLastMomentIsNeverConfirmedStillEnds() {
        assertEquals(Verdict.FINISHED, still(5_000, 48_000, 48_000 - 4_800, draining = true))
    }

    @Test fun aDrainThatStopsWithMuchLeftIsAFault() {
        assertEquals(Verdict.DRAIN_TIMED_OUT, still(5_000, 480_000, 0, draining = true))
        assertEquals(UsbProgressWatchdog.STALL_MS, now)
    }

    @Test fun aResetForgetsTheStandstill() {
        still(UsbProgressWatchdog.STALL_MS - 100, 48_000, 0)
        watchdog.reset()
        assertEquals(Verdict.HEALTHY, still(UsbProgressWatchdog.STALL_MS - 100, 48_000, 0))
    }
}
