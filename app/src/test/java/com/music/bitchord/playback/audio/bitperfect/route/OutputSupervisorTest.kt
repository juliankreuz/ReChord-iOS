package com.music.bitchord.playback.audio.bitperfect.route

import com.music.bitchord.data.settings.BitPerfectMode
import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver
import com.music.bitchord.playback.audio.bitperfect.BitPerfectTransportException
import com.music.bitchord.playback.audio.bitperfect.FailureKind
import com.music.bitchord.playback.audio.bitperfect.usb.UsbFailureClass
import com.music.bitchord.playback.audio.bitperfect.usb.UsbRetryPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class OutputSupervisorTest {
    private var now = 0L
    private val memory = RouteMemory { now }
    private val supervisor = OutputSupervisor(memory)
    private val narrow = candidate(24)
    private val wide = candidate(32)
    private val attempts = mutableListOf<Int>()

    /** Planned afresh each time, as the facade does. */
    private fun plan() = RoutePlan(
        BitPerfectMode.DAP_EXCLUSIVE,
        listOf(narrow, wide).map { candidate ->
            memory.blocked(candidate)?.let { RouteStep.Skip(RouteSkip(candidate.driver, it, candidate.bits)) }
                ?: RouteStep.Try(candidate)
        },
    )

    private fun open(refuse: Set<Int> = emptySet()) = supervisor.open(plan()) {
        attempts += it.bits
        if (it.bits in refuse) throw BitPerfectTransportException("refused_${it.bits}")
        it.bits
    }

    @Test fun aRetrySameFailureLeavesTheCandidateForTheNextOpen() {
        runCatching {
            supervisor.open(plan()) {
                throw BitPerfectTransportException("retune", awaitsHandback = true, retrySame = true)
            }
        }
        assertEquals(24, open())
    }

    @Test fun stallAdvancesToTheNextDepthAndExplainsWhy() {
        assertEquals(24, open())
        assertNull(supervisor.note)
        assertTrue(supervisor.recordFailure(FailureKind.TIMEOUT))
        assertEquals(32, open())
        assertEquals(RouteSkip(BitPerfectDriver.DIRECT_PCM, SkipReason.STALLED, 24), supervisor.note)
        assertFalse(supervisor.recordFailure(FailureKind.TIMEOUT))
        assertEquals(listOf(24, 32), attempts)
    }

    @Test fun refusedOpenMovesOnWithinOneCall() {
        assertEquals(32, open(refuse = setOf(24)))
        assertEquals(SkipReason.FAILED, supervisor.note?.reason)
    }

    @Test fun exhaustedLadderThrowsTheFirstReasonAndNeverRetriesWithinTheStream() {
        val error = assertThrows(BitPerfectTransportException::class.java) { open(refuse = setOf(24, 32)) }
        assertEquals("refused_24", error.message)
        now = RouteMemory.TRANSIENT_MS
        assertThrows(BitPerfectTransportException::class.java) { open() }
        assertEquals(listOf(24, 32), attempts)
    }

    @Test fun aNewStreamStartsFromTheTopAgainWhateverFailedInPassing() {
        open()
        supervisor.recordFailure(FailureKind.IO)
        // Within the stream it stays failed.
        assertEquals(32, open())
        supervisor.newStream()
        assertEquals(24, open())
        assertNull(supervisor.note)
    }

    @Test fun aNewStreamKeepsTheBlockOnARejectedFormat() {
        memory.record(narrow, FailureKind.FORMAT_REJECTED)
        supervisor.newStream()
        assertEquals(32, open())
        assertEquals(SkipReason.UNSUPPORTED, supervisor.note?.reason)
    }

    @Test fun aVanishedRouteIsNeitherCondemnedNorBlocked() {
        assertEquals(24, open())
        assertTrue(supervisor.recordFailure(FailureKind.ROUTE_CHANGED))
        assertNull(memory.blocked(narrow))
        assertEquals(24, open())
    }

    @Test fun aRouteThatKeepsVanishingIsFinallyCondemned() {
        repeat(2) {
            open()
            assertTrue(supervisor.recordFailure(FailureKind.ROUTE_CHANGED))
        }
        open()
        supervisor.recordFailure(FailureKind.ROUTE_CHANGED)
        assertEquals(SkipReason.FAILED, memory.blocked(narrow))
    }

    @Test fun idleReopenReturnsToTheSameWorkingOutput() {
        assertEquals(24, open())
        assertEquals(24, open())
    }

    private val direct = RouteCandidate(BitPerfectDriver.USB_DIRECT, "usb:dac", 96_000, 2, 24, false)
    private val mixer = RouteCandidate(BitPerfectDriver.ANDROID_MIXER, "android:7", 96_000, 2, 24, false)
    private fun usbPlan() = RoutePlan(
        BitPerfectMode.USB_DIRECT,
        listOf(direct, mixer).map { candidate ->
            memory.blocked(candidate)?.let { RouteStep.Skip(RouteSkip(candidate.driver, it, null)) }
                ?: RouteStep.Try(candidate)
        },
    )
    private val drivers = mutableListOf<BitPerfectDriver>()
    private fun openUsb(refuse: Throwable? = null) = supervisor.open(usbPlan()) {
        drivers += it.driver
        if (it.driver == BitPerfectDriver.USB_DIRECT && refuse != null) throw refuse
        it.driver
    }

    private fun failure(kind: UsbFailureClass, message: String = "failed") =
        BitPerfectTransportException(message, kind = FailureKind.IO, awaitsHandback = true, usbFailure = kind)

    private fun refusedWith(error: Throwable) =
        assertThrows(BitPerfectTransportException::class.java) { openUsb(refuse = error) }

    @Test fun directUsbFailingWhilePlayingIsClaimedAgainWithGrowingWaitsThenTheLadderMovesOn() {
        for (wait in listOf(500L, 1_000L, 2_000L)) {
            assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
            assertFalse(supervisor.retrying)
            assertTrue(supervisor.recordFailure(FailureKind.IO, mayRetry = true))
            assertTrue(supervisor.retrying)
            assertEquals(wait, supervisor.retryDelayMs)
            assertNull(memory.blocked(direct))
        }
        assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
        assertTrue(supervisor.recordFailure(FailureKind.TIMEOUT, mayRetry = true))
        assertFalse(supervisor.retrying)
        // Held back for this track only.
        assertEquals(SkipReason.FAILED, memory.blocked(direct))
        assertEquals(BitPerfectDriver.ANDROID_MIXER, openUsb())
        supervisor.newStream()
        assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
    }

    @Test fun aRejectedRateOrAMissingDacIsNeverRetried() {
        openUsb()
        assertTrue(supervisor.recordFailure(FailureKind.FORMAT_REJECTED, mayRetry = true))
        assertFalse(supervisor.retrying)
        supervisor.newStream()
        memory.clear()
        openUsb()
        assertTrue(supervisor.recordFailure(FailureKind.IO, mayRetry = false))
        assertFalse(supervisor.retrying)
        assertEquals(SkipReason.FAILED, memory.blocked(direct))
    }

    @Test fun everyTransientOpenFailureIsRetriedAndThenLastsOnlyForTheTrack() {
        for (kind in listOf(
            UsbFailureClass.NOT_READY, UsbFailureClass.CONTENTION, UsbFailureClass.CLOCK, UsbFailureClass.GONE,
        )) {
            supervisor.newStream()
            memory.clear()
            repeat(3) {
                val error = refusedWith(failure(kind))
                assertTrue(error.retrySame)
                assertTrue(error.awaitsHandback)
                assertEquals(kind, error.usbFailure)
                assertTrue(supervisor.retrying)
                assertNull(memory.blocked(direct))
            }
            val last = refusedWith(failure(kind))
            assertFalse(last.retrySame)
            assertFalse(supervisor.retrying)
            assertEquals(SkipReason.FAILED, memory.blocked(direct))
            assertEquals(BitPerfectDriver.ANDROID_MIXER, openUsb())
        }
    }

    @Test fun aFormatOrAPermissionTheDacWillNotGiveIsNotRetriedAtOpen() {
        for (kind in listOf(UsbFailureClass.FORMAT, UsbFailureClass.DENIED)) {
            supervisor.newStream()
            memory.clear()
            assertFalse(refusedWith(failure(kind)).retrySame)
            assertFalse(supervisor.retrying)
        }
    }

    @Test fun aFailedRetuneCountsAsTheFirstRetry() {
        val retune = BitPerfectTransportException(
            com.music.bitchord.playback.audio.bitperfect.usb.UsbdacDirectTransport.RETUNE_FAILED,
            awaitsHandback = true, retrySame = true,
        )
        refusedWith(retune)
        assertTrue(supervisor.retrying)
        assertEquals(500L, supervisor.retryDelayMs)
        assertTrue(refusedWith(failure(UsbFailureClass.CONTENTION)).retrySame)
        assertEquals(1_000L, supervisor.retryDelayMs)
        assertTrue(refusedWith(failure(UsbFailureClass.NOT_READY)).retrySame)
        assertEquals(2_000L, supervisor.retryDelayMs)
        assertFalse(refusedWith(failure(UsbFailureClass.NOT_READY)).retrySame)
        assertEquals(SkipReason.FAILED, memory.blocked(direct))
    }

    @Test fun aNewStreamOrSteadyPlaybackGivesTheRetriesBack() {
        fun useUp() = repeat(3) {
            openUsb()
            supervisor.recordFailure(FailureKind.IO, mayRetry = true)
            assertTrue(supervisor.retrying)
        }
        useUp()
        supervisor.newStream()
        assertFalse(supervisor.retrying)
        useUp()
        openUsb()
        supervisor.notePlayedSteadily()
        useUp()
    }

    @Test fun aDacThatKeepsDroppingOutWithinOneTrackEndsOnAndroidsOutput() {
        repeat(UsbRetryPolicy.MAX_PER_STREAM) {
            openUsb()
            supervisor.notePlayedSteadily()
            supervisor.recordFailure(FailureKind.IO, mayRetry = true)
            assertTrue(supervisor.retrying)
        }
        openUsb()
        supervisor.notePlayedSteadily()
        supervisor.recordFailure(FailureKind.IO, mayRetry = true)
        assertFalse(supervisor.retrying)
        assertEquals(BitPerfectDriver.ANDROID_MIXER, openUsb())
    }

    @Test fun runningOutOfTimeWhileRetryingCountsAsAFailedTrack() {
        repeat(RouteMemory.DIRECT_FAILED_STREAMS) {
            supervisor.newStream()
            assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
            supervisor.recordFailure(FailureKind.IO, mayRetry = true)
            supervisor.giveUpRetrying()
            assertFalse(supervisor.retrying)
        }
        supervisor.newStream()
        assertEquals(SkipReason.STALLED, memory.blocked(direct))
        assertEquals(BitPerfectDriver.ANDROID_MIXER, openUsb())
    }

    @Test fun aHeldBackDacGetsItsOneTryWithoutRetries() {
        val plan = RoutePlan(BitPerfectMode.USB_DIRECT, listOf(RouteStep.Try(direct)), ignoredTransient = true)
        val error = assertThrows(BitPerfectTransportException::class.java) {
            supervisor.open(plan) { throw failure(UsbFailureClass.NOT_READY) }
        }
        assertFalse(error.retrySame)
        assertFalse(supervisor.retrying)
    }

    @Test fun physicalDisconnectStopsImmediatelyAndNeverStacksRouteRetry() {
        // Physically unplugged (disconnected = true, mayRetry = false): returns false at once,
        // even though Android mixer is still in the pre-unplug plan.
        assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
        assertFalse(supervisor.recordFailure(FailureKind.ROUTE_CHANGED, mayRetry = false, disconnected = true))
        assertFalse(supervisor.retrying)

        // A DAC that drops and returns (disconnected = true, mayRetry = true): three returns in a
        // row, then no more, and takeRetry is never stacked on ROUTE_CHANGED.
        supervisor.newStream()
        memory.clear()
        repeat(3) {
            assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
            assertTrue(supervisor.recordFailure(FailureKind.ROUTE_CHANGED, mayRetry = true, disconnected = true))
            assertFalse(supervisor.retrying)
        }
        assertEquals(BitPerfectDriver.USB_DIRECT, openUsb())
        assertFalse(supervisor.recordFailure(FailureKind.ROUTE_CHANGED, mayRetry = true, disconnected = true))
        assertFalse(supervisor.retrying)

        // Android USB mixer brief disconnect while DAC stays attached (mayRetry = true, disconnected = true):
        // reconnects once and stops cleanly on a 2nd disconnect, independent of earlier soft route losses.
        supervisor.newStream()
        memory.clear()
        val androidOnlyPlan = RoutePlan(BitPerfectMode.USB_ANDROID, listOf(RouteStep.Try(mixer)))
        assertEquals(BitPerfectDriver.ANDROID_MIXER, supervisor.open(androidOnlyPlan) { it.driver })
        assertTrue(supervisor.recordFailure(FailureKind.ROUTE_CHANGED, mayRetry = false, disconnected = false))
        assertEquals(BitPerfectDriver.ANDROID_MIXER, supervisor.open(androidOnlyPlan) { it.driver })
        assertTrue(supervisor.recordFailure(FailureKind.ROUTE_CHANGED, mayRetry = true, disconnected = true))
        assertFalse(supervisor.retrying)
        assertEquals(BitPerfectDriver.ANDROID_MIXER, supervisor.open(androidOnlyPlan) { it.driver })
        assertFalse(supervisor.recordFailure(FailureKind.ROUTE_CHANGED, mayRetry = true, disconnected = true))
    }

    private fun candidate(bits: Int) =
        RouteCandidate(BitPerfectDriver.DIRECT_PCM, "wired:jack", 96_000, 2, bits, false)
}
