package com.music.bitchord.playback.audio.bitperfect

import androidx.media3.common.util.UnstableApi
import com.music.bitchord.data.settings.BitPerfectMode
import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver.ANDROID_MIXER
import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver.DIRECT_PCM
import com.music.bitchord.playback.audio.bitperfect.BitPerfectDriver.USB_DIRECT
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Sequences of real events (mode switches, permission, plugs, faults, track changes) through the
 * real planner, supervisor, memory and sink. The two paths that must keep playing are Direct USB
 * and Direct PCM: normal output is only ever reached when the whole ladder of the chosen
 * mode failed, or the mode is OFF.
 */
@androidx.annotation.OptIn(UnstableApi::class)
class OutputScenarioTest {

    // ---- Direct USB: our own decisions never cost the track its exclusive output ----------------

    @Test
    fun modeSwitchedToAndroidUsbMidTrackReopensOnTheAndroidPathNotNormalOutput() {
        val play = WorldPlayback(OutputWorld(BitPerfectMode.USB_DIRECT))
        play.start()
        assertTrue(play.offer())
        assertEquals(USB_DIRECT, play.world.opened.last().driver)

        play.world.mode = BitPerfectMode.USB_ANDROID
        play.tick()
        assertTrue(play.world.recovered.single().policy)
        play.world.androidListed = true
        play.pump()

        assertEquals(listOf(USB_DIRECT, ANDROID_MIXER), play.world.attempts)
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())
    }

    @Test
    fun usbSettingsChangedMidTrackReopensDirectUsbAndBlocksNothing() {
        val play = WorldPlayback(OutputWorld(BitPerfectMode.USB_DIRECT))
        play.start()
        assertTrue(play.offer())
        val first = play.world.plan(48_000, 2, 16).candidates.first()

        play.world.revision++
        play.tick()
        play.pump()

        assertEquals(listOf(USB_DIRECT, USB_DIRECT), play.world.attempts)
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())
        assertNull(play.world.memory.blocked(first))
    }

    @Test
    fun modeSwitchedToOffIsTheOneChangeThatEndsOnNormalOutput() {
        val play = WorldPlayback(OutputWorld(BitPerfectMode.USB_DIRECT))
        play.start()
        assertTrue(play.offer())

        play.world.mode = BitPerfectMode.OFF
        play.tick()
        play.world.androidListed = true
        play.pump()
        assertTrue(play.offer())

        assertFalse(play.router.isBitPerfect)
        assertEquals(play.allSamples, play.normal.samples)
    }

    @Test
    fun aRouteThatKeepsBeingReplacedWithinOneStreamEndsOnNormalOutput() {
        val play = WorldPlayback(OutputWorld(BitPerfectMode.USB_DIRECT))
        play.start()
        assertTrue(play.offer())
        repeat(6) {
            // Audio is heard between the changes, so the silence cap never runs.
            play.world.opened.last().advance(3)
            play.tick()
            play.world.revision++
            play.tick()
            play.pump()
        }
        play.world.androidListed = true
        play.pump()
        assertTrue(play.offerNext())
        assertFalse(play.router.isBitPerfect)
        assertEquals(play.allSamples, play.normal.samples)
        // Three re-plans were granted before the fourth change became final.
        assertEquals(4, play.world.attempts.count { it == USB_DIRECT })
    }

    // ---- The permission dialog -----------------------------------------------------------------

    @Test
    fun cancelledPermissionPlaysTheAndroidPathAtOnceAndALateGrantReturnsToDirectUsb() {
        val world = OutputWorld(BitPerfectMode.USB_DIRECT).apply { permission = false }
        val first = WorldPlayback(world)
        first.start()
        assertTrue(first.offer())
        // Direct USB never claimed the DAC: no handback, no silence, no normal output.
        assertEquals(listOf(ANDROID_MIXER), world.attempts)
        assertTrue(first.router.isBitPerfect)
        assertTrue(first.normal.samples.isEmpty())

        world.permission = true
        world.revision++
        first.router.reset()
        val next = WorldPlayback(world)
        next.start()
        assertTrue(next.offer())
        assertEquals(USB_DIRECT, world.opened.last().driver)
    }

    // ---- Android lists the DAC before it offers its outputs --------------------------------------

    @Test
    fun androidOfferingItsOutputsAfterADirectUsbReleaseStillPlaysTheMixerNotNormalOutput() {
        val play = WorldPlayback(OutputWorld(BitPerfectMode.USB_DIRECT))
        play.start()
        assertTrue(play.offer())

        play.world.mode = BitPerfectMode.USB_ANDROID
        play.world.androidListed = true
        play.world.androidOffered = false
        play.tick()
        play.pump(times = 1)
        // Listed but nothing offered yet: the stream holds, it does not go to normal output.
        assertEquals(listOf(USB_DIRECT), play.world.attempts)
        assertTrue(play.normal.samples.isEmpty())

        play.world.androidOffered = true
        play.pump(times = 2)
        assertEquals(listOf(USB_DIRECT, ANDROID_MIXER), play.world.attempts)
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())
    }

    @Test
    fun androidNeverOfferingAnythingEndsOnNormalOutputWithinTheSilenceCap() {
        val play = WorldPlayback(OutputWorld(BitPerfectMode.USB_DIRECT))
        play.start()
        assertTrue(play.offer())

        play.world.mode = BitPerfectMode.USB_ANDROID
        play.world.androidListed = true
        play.world.androidOffered = false
        play.tick()
        play.pump(times = 8)
        assertTrue(play.offer())

        assertFalse(play.router.isBitPerfect)
        assertEquals(play.allSamples, play.normal.samples)
        assertEquals(listOf(USB_DIRECT), play.world.attempts)
    }

    @Test
    fun aDacPluggedInWhileAndroidHasNotOfferedItsOutputsYetIsPlayedOnceItDoes() {
        val world = OutputWorld(BitPerfectMode.USB_ANDROID).apply {
            androidOffered = false
            attachedAtMs = 0L
        }
        val play = WorldPlayback(world)
        play.start()
        assertFalse(play.offer())
        assertTrue(play.normal.samples.isEmpty())

        world.androidOffered = true
        play.pump(times = 2)
        assertTrue(play.offer())
        assertEquals(listOf(ANDROID_MIXER), world.attempts)
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())
    }

    @Test
    fun aCancelledPermissionWithAndroidStillWarmingUpPlaysTheAndroidPathWhenItIsOffered() {
        val world = OutputWorld(BitPerfectMode.USB_DIRECT).apply {
            permission = false
            androidOffered = false
            attachedAtMs = 0L
        }
        val play = WorldPlayback(world)
        play.start()
        assertFalse(play.offer())

        world.androidOffered = true
        play.pump(times = 2)
        assertTrue(play.offer())
        assertEquals(listOf(ANDROID_MIXER), world.attempts)
        assertTrue(play.router.isBitPerfect)
    }

    @Test
    fun aDacUnpluggedDuringTheWaitEndsItAtOnceOnNormalOutput() {
        val world = OutputWorld(BitPerfectMode.USB_ANDROID).apply {
            androidOffered = false
            attachedAtMs = 0L
        }
        val play = WorldPlayback(world)
        play.start()
        assertFalse(play.offer())

        world.usbPresent = false
        world.androidListed = false
        play.pump(times = 1)
        assertTrue(play.offer())

        assertFalse(play.router.isBitPerfect)
        assertEquals(play.allSamples, play.normal.samples)
        assertTrue(world.attempts.isEmpty())
    }

    @Test
    fun longAfterTheChangeAnEmptyPlanGoesToNormalOutputAtOnceWithNoDelayPerTrack() {
        val world = OutputWorld(BitPerfectMode.USB_ANDROID).apply {
            androidOffered = false
            attachedAtMs = 0L
            now = 60_000L
        }
        val play = WorldPlayback(world)
        play.start()
        assertTrue(play.offer())

        assertFalse(play.router.isBitPerfect)
        assertEquals(play.allSamples, play.normal.samples)
        assertTrue(world.attempts.isEmpty())
    }

    // ---- Ladders and memory across tracks --------------------------------------------------------

    @Test
    fun androidChainThatFailedOnOneTrackStartsFromTheTopOnTheNextOne() {
        val world = OutputWorld(BitPerfectMode.USB_ANDROID).apply {
            refuse[ANDROID_MIXER] = FailureKind.IO
            refuse[DIRECT_PCM] = FailureKind.IO
        }
        val first = WorldPlayback(world)
        first.start()
        assertTrue(first.offer())
        assertFalse(first.router.isBitPerfect)
        // The mixer, then every depth Direct PCM offers for the 16-bit track.
        assertEquals(listOf(ANDROID_MIXER, DIRECT_PCM, DIRECT_PCM, DIRECT_PCM), world.attempts)

        world.refuse.clear()
        first.router.reset()
        val second = WorldPlayback(world)
        second.start()
        assertTrue(second.offer())
        assertEquals(ANDROID_MIXER, world.opened.last().driver)
        assertTrue(second.router.isBitPerfect)
    }

    @Test
    fun androidModeNeverFallsBackToDirectUsb() {
        val world = OutputWorld(BitPerfectMode.USB_ANDROID).apply {
            refuse[ANDROID_MIXER] = FailureKind.IO
            refuse[DIRECT_PCM] = FailureKind.IO
        }
        val play = WorldPlayback(world)
        play.start()
        assertTrue(play.offer())
        assertFalse(USB_DIRECT in world.attempts)
        assertEquals(play.allSamples, play.normal.samples)
    }

    @Test
    fun aRateTheDacRejectedDoesNotPinTracksOfOtherRates() {
        val world = OutputWorld(BitPerfectMode.USB_ANDROID).apply { refuseRate = 96_000 }
        val high = WorldPlayback(world, rate = 96_000)
        high.start()
        assertTrue(high.offer())
        assertFalse(high.router.isBitPerfect)
        high.router.reset()

        world.refuseRate = null
        val normalRate = WorldPlayback(world, rate = 48_000)
        normalRate.start()
        assertTrue(normalRate.offer())
        assertEquals(ANDROID_MIXER, world.opened.last().driver)
        assertTrue(normalRate.router.isBitPerfect)
    }

    // ---- A long pause (a cast, a call) and the way back ----------------------------------------------

    @Test
    fun aLongPauseReleasesTheDacAndTheNextPlayOpensTheTopOfTheLadderAgain() {
        val world = OutputWorld(BitPerfectMode.USB_DIRECT)
        val play = WorldPlayback(world)
        play.start()
        assertTrue(play.offer())
        play.router.pause()
        world.now = BitPerfectAudioSink.IDLE_RELEASE_MS
        play.tick()
        assertTrue(world.opened.single().released)

        world.androidListed = false
        world.now += UsbHandback.LIMIT_MS
        play.router.play()
        assertTrue(play.offer())
        play.pump()
        assertEquals(USB_DIRECT, world.opened.last().driver)
        assertTrue(play.normal.samples.isEmpty())
    }

    @Test
    fun directUsbFailedClaimWaitsForHandbackBeforeNormalOutputWhenNoAndroidBitPerfectExists() {
        // Reproduces Shanling UP6 (+2539s): Android listed the DAC before Direct USB claimed
        // and detached its kernel driver, and this phone offers no Android bit-perfect profiles.
        val world = OutputWorld(BitPerfectMode.USB_DIRECT, sdk = 37).apply {
            androidListed = true
            androidOffered = false
            refuse[USB_DIRECT] = FailureKind.IO
        }
        val play = WorldPlayback(world)
        play.start()

        // Must NOT fall straight to normal output while the DAC is mid-handback (would play on speaker).
        assertFalse(play.offer())
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())

        // Still mid-handback at 250 ms: normal output remains held back.
        world.now = 250L
        assertFalse(play.offer())
        assertTrue(play.normal.samples.isEmpty())

        // Once settle elapses and Android lists the USB DAC again, normal output takes over on the DAC.
        world.now = UsbHandback.FAILED_CLAIM_SETTLE_MS
        world.androidListed = true
        play.tick()
        assertTrue(play.offer())
        assertFalse(play.router.isBitPerfect)
        assertEquals(play.allSamples, play.normal.samples)
    }

    @Test
    fun directUsbStartupTimeoutIsClearedOnTheNextTrack() {
        val world = OutputWorld(BitPerfectMode.USB_DIRECT, sdk = 37).apply {
            androidListed = true
            androidOffered = false
            refuse[USB_DIRECT] = FailureKind.IO
        }
        val first = WorldPlayback(world)
        first.start()
        assertFalse(first.offer())
        world.now = UsbHandback.FAILED_CLAIM_SETTLE_MS
        world.androidListed = true
        first.tick()
        assertTrue(first.offer())
        assertFalse(first.router.isBitPerfect)

        // Next track: a transient startup timeout (FailureKind.IO) must not ban USB_DIRECT for 5 minutes.
        world.refuse.clear()
        first.router.reset()
        val second = WorldPlayback(world)
        second.start()
        assertTrue(second.offer())
        assertEquals(USB_DIRECT, world.opened.last().driver)
        assertTrue(second.router.isBitPerfect)
        assertTrue(second.normal.samples.isEmpty())
    }

    @Test
    fun longPauseResumeRecoversFromTransientWakeFailureWithoutFallingBackToNormal() {
        val world = OutputWorld(BitPerfectMode.USB_DIRECT, sdk = 37).apply {
            androidListed = true
            androidOffered = false
        }
        val play = WorldPlayback(world)
        play.start()
        assertTrue(play.offer())
        assertEquals(USB_DIRECT, world.opened.single().driver)

        // Pause past IDLE_RELEASE_MS so Direct USB is released and Android lists the DAC again.
        play.router.pause()
        world.now = BitPerfectAudioSink.IDLE_RELEASE_MS
        play.tick()
        assertTrue(world.opened.single().released)
        world.androidListed = true

        // Simulate a single transient wake failure (no handback) when the user presses Play.
        world.refuse[USB_DIRECT] = FailureKind.IO
        world.refuseWithoutClaim = true
        world.now += UsbHandback.LIMIT_MS + 1
        play.router.play()
        assertFalse(play.offer())
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())

        // After RESUME_RETRY_DELAY_MS the DAC has woken: retry succeeds directly onto USB_DIRECT.
        world.refuse.clear()
        world.refuseWithoutClaim = false
        world.now += BitPerfectAudioSink.RESUME_RETRY_DELAY_MS
        play.tick()
        assertTrue(play.offer())
        play.pump()
        assertEquals(2, world.opened.size)
        assertEquals(USB_DIRECT, world.opened.last().driver)
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())
    }

    @Test
    fun longPauseResumeClearsEarlierStreamFailuresAndOpensTopOfLadder() {
        val world = OutputWorld(BitPerfectMode.USB_DIRECT).apply {
            refuse[USB_DIRECT] = FailureKind.IO
            refuseWithoutClaim = true
        }
        val play = WorldPlayback(world)
        play.start()
        assertTrue(play.offer())
        assertEquals(ANDROID_MIXER, world.opened.single().driver)

        // Pause past IDLE_RELEASE_MS so ANDROID_MIXER releases idle.
        play.router.pause()
        world.now = BitPerfectAudioSink.IDLE_RELEASE_MS
        play.tick()
        assertTrue(world.opened.single().released)

        // Resume with Direct USB healthy again: newStream = true clears earlier supervisor failures.
        world.refuse.clear()
        world.refuseWithoutClaim = false
        play.router.play()
        assertTrue(play.offer())
        play.pump()
        assertEquals(USB_DIRECT, world.opened.last().driver)
        assertTrue(play.router.isBitPerfect)
        assertTrue(play.normal.samples.isEmpty())
    }
}
