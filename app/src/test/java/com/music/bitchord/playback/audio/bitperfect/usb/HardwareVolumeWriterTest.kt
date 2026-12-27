package com.music.bitchord.playback.audio.bitperfect.usb

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class HardwareVolumeWriterTest {
    private class FakeControl : HardwareVolumeWriter.Control {
        val levels = mutableListOf<Double>()
        val mutes = mutableListOf<Boolean>()
        var dacDb: Double? = UsbdacSessionHost.STARTUP_CAP_DB
        override fun setDb(db: Double) { levels += db }
        override fun setMute(muted: Boolean) { mutes += muted }
        var whileReading: () -> Unit = {}
        override fun readDb() = dacDb.also { whileReading() }
    }

    private val control = FakeControl()
    private val gaveUp = mutableListOf<HardwareVolumeWriter.GaveUp>()
    private fun TestScope.writer() = HardwareVolumeWriter(this, control) { gaveUp += it }

    /** Fails every write until the writer gives up. */
    private fun TestScope.failAll(writer: HardwareVolumeWriter) = repeat(HardwareVolumeWriter.RETRY_DELAYS_MS.size + 1) {
        writer.onWriteFailed()
        advanceUntilIdle()
    }

    @Test fun aLostWriteIsSentAgainUntilTheDacConfirmsIt() = runTest {
        val writer = writer()
        writer.setDb(-20.0)
        writer.onWriteFailed()
        advanceTimeBy(149)
        runCurrent()
        assertEquals(listOf(-20.0), control.levels)
        advanceTimeBy(1)
        runCurrent()
        assertEquals(listOf(-20.0, -20.0), control.levels)
        writer.onConfirmed(-20.25, muted = null)
        assertNull(writer.pendingDb)
        writer.onWriteFailed()
        advanceUntilIdle()
        assertEquals(2, control.levels.size)
        assertTrue(gaveUp.isEmpty())
    }

    @Test fun aNewerLevelReplacesTheOneBeingRetried() = runTest {
        val writer = writer()
        writer.setDb(-20.0)
        writer.onWriteFailed()
        writer.setDb(-30.0)
        advanceUntilIdle()
        assertEquals(listOf(-20.0, -30.0), control.levels)
        writer.onWriteFailed()
        advanceUntilIdle()
        assertEquals(-30.0, control.levels.last(), 0.0)
    }

    @Test fun aDacLeftAtItsQuietStartIsReported() = runTest {
        val writer = writer()
        writer.setDb(-10.0)
        failAll(writer)
        assertEquals(listOf(HardwareVolumeWriter.GaveUp(3, stuckQuiet = true)), gaveUp)
        // The stream that takes over still knows what was asked for.
        assertEquals(-10.0, writer.pendingDb!!, 0.0)
        assertEquals(List(4) { -10.0 }, control.levels)
    }

    @Test fun aFailureAtAnAudibleLevelIsLeftAlone() = runTest {
        control.dacDb = -18.0
        val writer = writer()
        writer.setDb(-10.0)
        failAll(writer)
        assertEquals(listOf(HardwareVolumeWriter.GaveUp(3, stuckQuiet = false)), gaveUp)
        assertNull(writer.pendingDb)
    }

    @Test fun aQuietLevelTheListenerChoseIsNotStuck() = runTest {
        val writer = writer()
        writer.setDb(-38.0)
        failAll(writer)
        assertFalse(gaveUp.single().stuckQuiet)
    }

    @Test fun aLevelAskedForWhileGivingUpIsNotGivenUp() = runTest {
        val writer = writer()
        writer.setDb(-10.0)
        control.whileReading = { writer.setDb(-15.0) }
        failAll(writer)
        assertTrue(gaveUp.isEmpty())
        assertEquals(-15.0, writer.pendingDb!!, 0.0)
    }

    @Test fun muteIsRetriedWithTheLevel() = runTest {
        val writer = writer()
        writer.setDb(-20.0)
        writer.setMute(false)
        writer.onWriteFailed()
        writer.onWriteFailed()
        advanceUntilIdle()
        assertEquals(listOf(-20.0, -20.0), control.levels)
        assertEquals(listOf(false, false), control.mutes)
    }

    @Test fun nothingIsWrittenAfterTheStreamEndsOrTheDacsOwnControlWasUsed() = runTest {
        val stopped = writer()
        stopped.setDb(-20.0)
        stopped.onWriteFailed()
        stopped.stop()
        advanceUntilIdle()
        assertEquals(1, control.levels.size)
        assertEquals(-20.0, stopped.pendingDb!!, 0.0)

        val turned = writer()
        turned.setDb(-25.0)
        turned.onWriteFailed()
        turned.onChangedOnDac()
        advanceUntilIdle()
        assertEquals(2, control.levels.size)
        assertNull(turned.pendingDb)
    }
}
