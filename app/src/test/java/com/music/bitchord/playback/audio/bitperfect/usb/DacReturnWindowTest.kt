package com.music.bitchord.playback.audio.bitperfect.usb

import com.music.bitchord.playback.audio.bitperfect.usb.DacReturnWindow.State
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DacReturnWindowTest {
    private var now = 1_000L
    private val window = DacReturnWindow { now }

    private fun look(at: Long, model: String? = null, permitted: Boolean = true): State {
        now = 1_000L + at
        return window.look(model, permitted)
    }

    @Test
    fun nothingIsWaitedForUntilADacDrops() {
        assertEquals(State.IDLE, look(0, DAC))
        assertFalse(window.open)
    }

    @Test
    fun aDacBackInTimeReturnsAfterItsSettle() {
        window.begin(5, DAC)
        assertEquals(State.WAITING, look(100))
        assertEquals(State.WAITING, look(2_000, DAC))
        assertEquals(State.WAITING, look(2_499, DAC))
        assertEquals(State.RETURNED, look(2_500, DAC))
        assertTrue(window.open)
    }

    @Test
    fun aDacSeenJustBeforeTheEndStillGetsItsSettle() {
        window.begin(5, DAC)
        assertEquals(State.WAITING, look(2_900, DAC))
        assertEquals(State.WAITING, look(3_100, DAC))
        assertEquals(State.RETURNED, look(3_400, DAC))
    }

    @Test
    fun anAbsentAnotherOrAForbiddenDacExpires() {
        for ((model, permitted) in listOf(null to true, OTHER to true, DAC to false)) {
            window.begin(5, DAC)
            val began = now - 1_000L
            assertEquals(State.WAITING, look(began + 2_999, model, permitted))
            assertEquals(State.EXPIRED, look(began + 3_000, model, permitted))
            assertFalse(window.open)
            window.close()
        }
    }

    @Test
    fun aDacThatFlickersStartsItsSettleAgain() {
        window.begin(5, DAC)
        look(100, DAC)
        look(400)
        assertEquals(State.WAITING, look(700, DAC))
        assertEquals(State.RETURNED, look(1_200, DAC))
        assertEquals("gone before it was opened", State.WAITING, look(1_300))
    }

    @Test
    fun theSameDepartureReportedTwiceDoesNotExtendTheWait() {
        window.begin(5, DAC)
        look(2_000)
        window.begin(5, DAC)
        assertEquals(State.EXPIRED, look(3_000))
    }

    @Test
    fun aReturnedDacThatDropsAgainIsANewWait() {
        window.begin(5, DAC)
        look(100, DAC)
        look(700, DAC)
        window.begin(6, DAC)
        assertFalse(window.isFor(5))
        assertEquals(State.WAITING, look(3_600))
        assertEquals(State.EXPIRED, look(3_700))
    }

    private companion object {
        const val DAC = "20b1:3008"
        const val OTHER = "3302:3370"
    }
}
