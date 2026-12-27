package com.music.bitchord.playback.upgrade

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DirectUsbUpgradeGateTest {
    private fun holds(
        wantsToPlay: Boolean = true,
        inParty: Boolean = false,
        openingUsb: Boolean = false,
        onDirectUsb: Boolean = true,
    ) = QualityUpgradeController.holdsUpgrade(wantsToPlay, inParty, openingUsb, onDirectUsb)

    @Test fun aBetterCopyReplacesADirectUsbStreamOutsideAParty() = assertFalse(holds())

    @Test fun aPartyKeepsItsStream() {
        assertTrue(holds(inParty = true))
        assertFalse(holds(inParty = true, onDirectUsb = false))
    }

    @Test fun aDacBeingOpenedIsLeftAlone() = assertTrue(holds(openingUsb = true, onDirectUsb = false))

    @Test fun aPausedPlayerMayAlwaysSwap() = assertFalse(holds(wantsToPlay = false, inParty = true, openingUsb = true))
}
