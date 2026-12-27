package com.music.bitchord.playback.output

import com.music.bitchord.playback.audio.bitperfect.RawDsdFallbackException
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class OutputErrorRecovererTest {
    private class FakePlayer(var wantsToPlay: Boolean = true)

    private class FakeHost(override var player: FakePlayer?) : OutputErrorRecoverer.Host<FakePlayer> {
        override var outputRevision = 0
        var stopped = true
        var pending = false
        var raw: RawDsdFallbackException? = null
        val systemOutput = mutableListOf<Boolean>()
        var prepares = 0
        override fun errorName(player: FakePlayer) = "error"
        override fun rawDsdFallback(player: FakePlayer) = raw
        override fun isStoppedByOutput(player: FakePlayer) = stopped
        override fun wantsToPlay(player: FakePlayer) = player.wantsToPlay
        override val targetsDirectUsb = true
        override fun normalOutputPending() = pending
        override fun setSystemOutput(systemOutput: Boolean) { this.systemOutput += systemOutput }
        override fun refreshRoute() = Unit
        override fun prepare(player: FakePlayer) { prepares++ }
    }

    private class FakeLease : WakeLease {
        var held = false
        override fun acquire() { held = true }
        override fun release() { held = false }
    }

    private val player = FakePlayer()
    private val host = FakeHost(player)
    private val wake = FakeLease()
    private fun TestScope.recoverer() = OutputErrorRecoverer(host, this, wake) { currentTime }

    @Test fun theLadderEndsWithOneLateTryThenLetsThePhoneSleep() = runTest {
        val recoverer = recoverer()
        repeat(2) {
            recoverer.recover(player)
            assertTrue(wake.held)
            advanceUntilIdle()
        }
        assertEquals(listOf(false, true), host.systemOutput)

        recoverer.recover(player)
        advanceTimeBy(AudioErrorRecovery.RETRY_LATER_DELAY_MS - 1)
        runCurrent()
        assertEquals(2, host.prepares)
        advanceUntilIdle()
        assertEquals(3, host.prepares)
        assertEquals(listOf(false, true, false), host.systemOutput)

        recoverer.recover(player)
        advanceUntilIdle()
        assertEquals(3, host.prepares)
        assertFalse(wake.held)
    }

    @Test fun theLateTryIsLeftOutOnceTheListenerPaused() = runTest {
        val recoverer = recoverer()
        repeat(2) {
            recoverer.recover(player)
            advanceUntilIdle()
        }
        recoverer.recover(player)
        player.wantsToPlay = false
        advanceUntilIdle()
        assertEquals(2, host.prepares)
    }

    @Test fun aPausedPlayerDoesNotKeepThePhoneAwake() = runTest {
        player.wantsToPlay = false
        recoverer().recover(player)
        assertFalse(wake.held)
        advanceUntilIdle()
        assertEquals(1, host.prepares)
    }

    @Test fun anotherPlayerOutputOrStateReplacesTheRecovery() = runTest {
        val changes = listOf<() -> Unit>(
            { host.outputRevision++ },
            { host.player = FakePlayer() },
            { host.stopped = false },
        )
        for (change in changes) {
            host.player = player
            host.stopped = true
            recoverer().recover(player)
            change()
            advanceUntilIdle()
            assertEquals(0, host.prepares)
        }
    }

    @Test fun aNewOutputIsNotOverriddenByAnEarlierFailuresNextStep() = runTest {
        val recoverer = recoverer()
        recoverer.recover(player)
        advanceUntilIdle()
        recoverer.recover(player)
        recoverer.reset()
        advanceUntilIdle()
        assertEquals(listOf(false, false), host.systemOutput)
        assertEquals(2, host.prepares)
    }

    @Test fun itWaitsForAndroidToTakeTheDacBackButNotForEver() = runTest {
        host.pending = true
        recoverer().recover(player)
        advanceTimeBy(OutputErrorRecoverer.RETRY_DELAY_MS + 100)
        runCurrent()
        assertEquals(0, host.prepares)
        advanceTimeBy(OutputErrorRecoverer.HANDBACK_WAIT_MS)
        runCurrent()
        assertEquals(1, host.prepares)
    }

    @Test fun anUnpluggedDacDuringRawDsdIsNotRecovered() = runTest {
        host.raw = RawDsdFallbackException("gone", disconnected = true)
        recoverer().recover(player)
        advanceUntilIdle()
        assertEquals(0, host.prepares)
        assertFalse(wake.held)
    }
}
