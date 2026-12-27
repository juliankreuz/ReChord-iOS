package com.music.bitchord.playback.audio.bitperfect.usb

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class HardwareVolumeFactsTest {
    private class MapStore : HardwareVolumeFacts.Store {
        val values = HashMap<String, Any>()
        override fun flag(key: String) = values[key] as Boolean?
        override fun version(key: String) = values[key] as Int?
        override fun putFlag(key: String, value: Boolean) { values[key] = value }
        override fun putVersion(key: String, value: Int) { values[key] = value }
        override fun remove(key: String) { values.remove(key) }
    }

    private val store = MapStore()
    private val facts = HardwareVolumeFacts(store, appVersion = 345)
    private val dac = "1452:4362"

    @Test
    fun aWorkingControlIsRememberedUnderTheKeyOfEarlierVersions() {
        assertEquals(HardwareVolume.UNKNOWN, facts.known(dac))
        facts.noteOpened(dac, control = true, kept = false, ignored = false)
        assertEquals(HardwareVolume.USABLE, facts.known(dac))
        assertEquals(mapOf<String, Any>("usb_hw_vol_$dac" to true), store.values)
    }

    @Test
    fun whatTheConnectedDacReportsComesBeforeWhatWasSaved() {
        facts.noteMissing(dac)
        assertEquals(HardwareVolume.USABLE, facts.known(dac, reported = true))
        facts.noteUsable(dac)
        assertEquals(HardwareVolume.MISSING, facts.known(dac, reported = false))
    }

    @Test
    fun anUnusableControlStaysUnusableWhateverTheDacReportsUntilTheAppIsUpdated() {
        facts.noteUnusable(dac)
        assertEquals(HardwareVolume.UNUSABLE, facts.known(dac, reported = true))
        facts.noteOpened(dac, control = true, kept = true, ignored = true)
        assertEquals(HardwareVolume.UNUSABLE, facts.known(dac))
        assertEquals(HardwareVolume.UNKNOWN, HardwareVolumeFacts(store, appVersion = 346).known(dac))
    }

    @Test
    fun aControlSeenWithoutTurningTheDacDownIsTriedAgainAndNotTrusted() {
        facts.noteMissing(dac)
        facts.noteOpened(dac, control = true, kept = true, ignored = false)
        assertEquals(HardwareVolume.UNKNOWN, facts.known(dac))
    }

    @Test
    fun aDacWithoutAnyControlIsMissingOneEvenAfterItWasThoughtUnusable() {
        facts.noteUnusable(dac)
        facts.noteOpened(dac, control = false, kept = true, ignored = true)
        assertEquals(HardwareVolume.MISSING, facts.known(dac))
    }

    // ---- Opening ---------------------------------------------------------------------------------

    /** A DAC as usbdac sees it: turned down at every open that does not leave its volume alone. */
    private inner class Dac(val listsControl: Boolean, val takesLevel: Boolean) {
        var levelDb = OWN_LEVEL
        var closed = 0
        val opens = mutableListOf<Boolean>()
        val log = mutableListOf<String>()
        private var hasControl = false

        fun open(): Boolean = openNeverStuckQuiet(
            ignoreVolume = facts.known(dac) == HardwareVolume.UNUSABLE,
            open = { ignore ->
                opens += ignore
                val kept = ignore || facts.known(dac) == HardwareVolume.MISSING
                if (!kept) levelDb = -40.0
                // The original level stays on record until it is given back.
                giveBackOwnLevel(kept, handBack = { (levelDb != OWN_LEVEL).also { levelDb = OWN_LEVEL } }, log = { log += it })
                val control = listsControl && (kept || takesLevel)
                hasControl = control
                (control && !ignore).also { lastOpen = Triple(control, kept, ignore) }
            },
            lostControl = { control -> !control && !lastOpen.second },
            onControlLost = { facts.noteUnusable(dac) },
            close = {
                closed++
                // As usbdac does: without a control, closing leaves the DAC where it is.
                if (hasControl) levelDb = OWN_LEVEL
            },
        ).also { facts.noteOpened(dac, lastOpen.first, lastOpen.second, lastOpen.third) }

        private var lastOpen = Triple(false, false, false)
    }

    @Test
    fun aHealthyDacIsOpenedOnceAndTurnedDownFirst() {
        val healthy = Dac(listsControl = true, takesLevel = true)
        repeat(3) { assertTrue(healthy.open()) }
        assertEquals(listOf(false, false, false), healthy.opens)
        assertEquals(0, healthy.closed)
        assertTrue("its level is not given back while it plays", healthy.log.isEmpty())
        assertEquals(HardwareVolume.USABLE, facts.known(dac))
    }

    /** The Apple adapter of an old log, and a 20b1:301f that always reads 0 dB. */
    @Test
    fun aDacThatLosesItsControlIsOpenedAgainUntouchedAndNeverTurnedDownAfterThat() {
        val stuck = Dac(listsControl = true, takesLevel = false)
        assertFalse("its control is not used", stuck.open())
        assertEquals(OWN_LEVEL, stuck.levelDb, 0.0)
        assertEquals(1, stuck.closed)
        assertEquals(HardwareVolume.UNUSABLE, facts.known(dac))

        assertFalse(stuck.open())
        assertEquals(OWN_LEVEL, stuck.levelDb, 0.0)
        assertEquals(listOf(false, true, true), stuck.opens)
        assertEquals(1, stuck.closed)
        assertEquals("given back once", 1, stuck.log.size)
    }

    @Test
    fun aDacWithNoControlAtAllPaysForOneMoreOpenOnlyOnce() {
        val plain = Dac(listsControl = false, takesLevel = false)
        repeat(3) { assertFalse(plain.open()) }
        assertEquals(listOf(false, true, false, false), plain.opens)
        assertEquals(1, plain.closed)
        assertEquals(OWN_LEVEL, plain.levelDb, 0.0)
        assertEquals(HardwareVolume.MISSING, facts.known(dac))
    }

    /** The Cayin RU6: every write is confirmed and none is heard, so the listener chose software volume. */
    @Test
    fun aDacLeftAloneByChoiceIsOpenedOnceAndNothingIsLearnedFromIt() {
        facts.noteUsable(dac)
        val opens = mutableListOf<Boolean>()
        openNeverStuckQuiet(
            ignoreVolume = true,
            open = { opens += it },
            lostControl = { true },
            onControlLost = { facts.noteUnusable(dac) },
            close = {},
        )
        facts.noteOpened(dac, control = true, kept = true, ignored = true)
        assertEquals(listOf(true), opens)
        assertEquals(HardwareVolume.USABLE, facts.known(dac))
    }

    @Test
    fun theLossIsRememberedEvenWhenTheSecondOpenHasToWait() {
        var opens = 0
        assertThrows(IllegalStateException::class.java) {
            openNeverStuckQuiet(
                ignoreVolume = false,
                open = { check(opens++ == 0) { "closing" } },
                lostControl = { true },
                onControlLost = { facts.noteUnusable(dac) },
                close = {},
            )
        }
        assertEquals(2, opens)
        assertEquals(HardwareVolume.UNUSABLE, facts.known(dac))
    }

    @Test
    fun aLevelIsOnlyGivenBackToADacThatWasNotTurnedDownByThisOpen() {
        var asked = 0
        giveBackOwnLevel(keptLevel = false, handBack = { asked++; true }, log = {})
        assertEquals(0, asked)
        giveBackOwnLevel(keptLevel = true, handBack = { asked++; true }, log = {})
        assertEquals(1, asked)
    }

    @Test
    fun aDacThatRefusesItsOwnLevelStillOpens() {
        val log = mutableListOf<String>()
        giveBackOwnLevel(keptLevel = true, handBack = { error("control transfer") }, log = { log += it })
        assertEquals(1, log.size)
    }

    private companion object {
        const val OWN_LEVEL = 0.0
    }
}
