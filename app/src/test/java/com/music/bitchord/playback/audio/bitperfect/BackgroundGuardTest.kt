package com.music.bitchord.playback.audio.bitperfect

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.audio.AudioSink
import com.music.bitchord.playback.audio.bitperfect.usb.UsbdacSilentKeepAlive
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** When Direct USB may let the phone sleep, and when it must not. */
@androidx.annotation.OptIn(UnstableApi::class)
class BackgroundGuardTest {
    private var now = 0L
    private var paused = false
    private var steady = 0
    private var timeouts = 0
    private val releasedGuards = mutableListOf<Long>()
    private val dataWaits = mutableListOf<Pair<Long, Boolean>>()
    private val fake = BitPerfectAudioSinkTest.FakeOutputs().apply { driver = BitPerfectDriver.USB_DIRECT }
    private val outputs = object : BitPerfectOutputs by fake {
        override fun pausedByListener() = paused
        override fun retriesDirectUsb() = true
        override fun failoverLimitMs() = LIMIT_MS
        override fun reopenPending() = fake.pendingNormal
        override fun noteDataWait(waitedMs: Long, resumed: Boolean) { dataWaits += waitedMs to resumed }
        override fun onPlayedSteadily(transport: BitPerfectTransport) { steady++ }
        override fun releaseGuards(generation: Long) { releasedGuards += generation }
        override fun onFailoverTimeout(sampleRate: Int, channels: Int, sourceBits: Int, requester: Any) { timeouts++ }
    }
    private val sink = BitPerfectAudioSink(outputs) { now }

    private fun pcm(frames: Int): ByteBuffer = ByteBuffer.allocateDirect(frames * 4).order(ByteOrder.LITTLE_ENDIAN)

    private fun start(): BitPerfectAudioSinkTest.FakeTransport {
        sink.configure(
            AudioSink.AudioSinkConfig.Builder(
                Format.Builder().setSampleMimeType(MimeTypes.AUDIO_RAW).setPcmEncoding(C.ENCODING_PCM_16BIT)
                    .setSampleRate(RATE).setChannelCount(2).build(),
            ).build(),
        )
        sink.play()
        assertTrue(sink.handleBuffer(pcm(800), 0, 1))
        return fake.opened.last()
    }

    /** Fails the open stream and leaves its next claim waiting. */
    private fun failAndWait(transport: BitPerfectAudioSinkTest.FakeTransport) {
        fake.remainingCandidates = 1
        fake.pendingNormal = true
        transport.fault = TransportFailure(FailureKind.TIMEOUT, "stalled")
        sink.tick()
        assertTrue(transport.released)
    }

    @Test fun waitingForDataKeepsThePhoneAwakeAndTheDacClaimed() {
        val transport = start()
        sink.pause()
        assertEquals(1, transport.starvationPauseCalls)
        assertEquals(0, transport.pauseCalls)
        now = BitPerfectAudioSink.IDLE_RELEASE_MS * 2
        sink.tick()
        assertFalse(transport.released)
        assertEquals(0, transport.pauseCalls)
        sink.play()
        assertTrue(transport.playing)
    }

    @Test fun aLongWaitForDataIsReportedOnceAndAShortOneIsNot() {
        start()
        sink.pause()
        now += BitPerfectAudioSink.DATA_WAIT_REPORT_MS - 1
        sink.play()
        assertTrue(dataWaits.isEmpty())

        sink.pause()
        now += 150_000
        sink.play()
        assertEquals(listOf(150_000L to true), dataWaits)
    }

    @Test fun theListenersPauseLetsThePhoneSleep() {
        val transport = start()
        paused = true
        sink.pause()
        assertEquals(1, transport.pauseCalls)
        assertEquals(0, transport.starvationPauseCalls)
        now = BitPerfectAudioSink.IDLE_RELEASE_MS
        sink.tick()
        assertTrue(transport.released)
    }

    @Test fun aPauseKnownOnlyAMomentLaterCountsFromThen() {
        val transport = start()
        sink.pause()
        now = 100L
        paused = true
        sink.tick()
        assertEquals(1, transport.pauseCalls)
        now += BitPerfectAudioSink.IDLE_RELEASE_MS - 1
        sink.tick()
        assertFalse(transport.released)
        now++
        sink.tick()
        assertTrue(transport.released)
    }

    @Test fun aWaitThatNeverEndsCountsAsAPause() {
        val transport = start()
        sink.pause()
        now = BitPerfectAudioSink.GUARD_LIMIT_MS
        sink.tick()
        assertEquals(1, transport.pauseCalls)
    }

    @Test fun anotherOutputNeedsNoGuards() {
        fake.driver = BitPerfectDriver.ANDROID_MIXER
        val transport = start()
        sink.pause()
        assertEquals(1, transport.pauseCalls)
    }

    @Test fun claimingTheDacAgainNeverLetsThePhoneSleep() {
        val first = start()
        failAndWait(first)
        assertEquals(1, first.retryCloses)
        assertTrue(releasedGuards.isEmpty())
        fake.pendingNormal = false
        sink.tick()
        assertEquals(2, fake.opened.size)
        // The new stream has taken the guards over.
        assertTrue(releasedGuards.isEmpty())
    }

    @Test fun pausingDuringARetryLetsThePhoneSleep() {
        val first = start()
        failAndWait(first)
        paused = true
        sink.pause()
        assertEquals(listOf(first.generation), releasedGuards)
    }

    @Test fun aRetryThatRunsOutOfTimeLetsThePhoneSleepAndIsReported() {
        val first = start()
        failAndWait(first)
        now = LIMIT_MS - 1
        sink.tick()
        assertNull(sink.pendingFailure())
        now = LIMIT_MS
        sink.tick()
        assertEquals(1, timeouts)
        assertEquals(listOf(first.generation), releasedGuards)
        assertTrue(sink.pendingFailure() != null)
    }

    @Test fun anotherOutputTakingOverLetsThePhoneSleep() {
        val first = start()
        failAndWait(first)
        fake.driver = BitPerfectDriver.ANDROID_MIXER
        fake.pendingNormal = false
        sink.tick()
        assertEquals(2, fake.opened.size)
        assertEquals(listOf(first.generation), releasedGuards)
    }

    @Test fun tenSecondsOfConfirmedAudioCountAsSteadyOnce() {
        val transport = start()
        repeat(110) {
            transport.advance(800)
            sink.tick()
            assertTrue(sink.handleBuffer(pcm(800), 0, 1))
            if (it < 90) assertEquals(0, steady)
        }
        assertEquals(1, steady)
    }

    @Test fun aKeepAliveThatWillNotStartIsTriedAgainButNotForEver() {
        assertTrue(UsbdacSilentKeepAlive.mayStart(failures = 0, retryAtMs = 0, nowMs = 0))
        assertFalse(UsbdacSilentKeepAlive.mayStart(failures = 1, retryAtMs = 30_000, nowMs = 29_999))
        assertTrue(UsbdacSilentKeepAlive.mayStart(failures = 1, retryAtMs = 30_000, nowMs = 30_000))
        assertFalse(UsbdacSilentKeepAlive.mayStart(UsbdacSilentKeepAlive.MAX_RETRIES + 1, retryAtMs = 0, nowMs = 1))
    }

    private companion object {
        const val RATE = 8_000
        const val LIMIT_MS = 7_000L
    }
}
