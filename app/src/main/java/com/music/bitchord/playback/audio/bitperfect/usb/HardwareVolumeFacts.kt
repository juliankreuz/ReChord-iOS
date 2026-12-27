package com.music.bitchord.playback.audio.bitperfect.usb

/** What is known about a DAC's own volume control. */
internal enum class HardwareVolume {
    /** It took a level and read it back. */
    USABLE,

    /** The DAC lists none. */
    MISSING,

    /** The DAC lists one, but lost it when it was turned down: it must not be touched. */
    UNUSABLE,
    UNKNOWN,
}

/**
 * The only reader and writer of what is remembered about each DAC's volume control.
 *
 * [HardwareVolume.UNUSABLE] counts for one [appVersion] only, since an update may handle the DAC
 * better. Every fact is forgotten with the other saved DAC settings.
 */
internal class HardwareVolumeFacts(private val store: Store, private val appVersion: Int) {
    interface Store {
        fun flag(key: String): Boolean?
        fun version(key: String): Int?
        fun putFlag(key: String, value: Boolean)
        fun putVersion(key: String, value: Int)
        fun remove(key: String)
    }

    /** [reported] is what the connected DAC says now, null before it has been opened. */
    fun known(dac: String, reported: Boolean? = null): HardwareVolume = when {
        store.version("$UNUSABLE_PREFIX$dac") == appVersion -> HardwareVolume.UNUSABLE
        else -> when (reported ?: store.flag("$PREFIX$dac")) {
            true -> HardwareVolume.USABLE
            false -> HardwareVolume.MISSING
            null -> HardwareVolume.UNKNOWN
        }
    }

    fun noteUsable(dac: String) = noteFlag(dac, true)

    fun noteMissing(dac: String) = noteFlag(dac, false)

    /** Turning the DAC down lost its control. */
    fun noteUnusable(dac: String) {
        store.remove("$PREFIX$dac")
        store.putVersion("$UNUSABLE_PREFIX$dac", appVersion)
    }

    /**
     * A DAC opened, and its control was there or not ([control]).
     *
     * A control seen by an open that did not turn the DAC down first ([kept]) is not proven: it is
     * tried again at the next open. One that was left alone altogether ([ignored]) says nothing new.
     */
    fun noteOpened(dac: String, control: Boolean, kept: Boolean, ignored: Boolean) {
        when {
            !control -> noteMissing(dac)
            ignored -> Unit
            kept -> store.remove("$PREFIX$dac")
            else -> noteUsable(dac)
        }
    }

    private fun noteFlag(dac: String, usable: Boolean) {
        store.remove("$UNUSABLE_PREFIX$dac")
        store.putFlag("$PREFIX$dac", usable)
    }

    companion object {
        const val PREFIX = "usb_hw_vol_"
        const val UNUSABLE_PREFIX = "usb_hw_vol_unusable_"
    }
}

/**
 * Opens a DAC so that it is never left near-silent.
 *
 * Every DAC is turned down before it plays. One that then loses its volume control stays turned
 * down, even once closed: usbdac gives a level back only through a control it still has. It is
 * opened once more without being turned down, and [open] then gives it its own level back
 * ([giveBackOwnLevel]). A DAC whose control works is opened once.
 */
internal fun <T> openNeverStuckQuiet(
    ignoreVolume: Boolean,
    open: (ignoreVolume: Boolean) -> T,
    lostControl: (T) -> Boolean,
    onControlLost: () -> Unit,
    close: (T) -> Unit,
): T {
    val opened = open(ignoreVolume)
    if (ignoreVolume || !lostControl(opened)) return opened
    // Remembered first: should the second open have to wait, the retry leaves the volume alone too.
    onControlLost()
    close(opened)
    return open(true)
}

/**
 * Gives a DAC the level it had before usbdac first turned it down, when an earlier open left it there.
 *
 * Only for an open that did not turn the DAC down itself ([keptLevel]), and before anything plays.
 * [handBack] writes the level the DAC reported then, never a chosen one, and returns whether it had to.
 */
internal fun giveBackOwnLevel(keptLevel: Boolean, handBack: () -> Boolean, log: (String) -> Unit) {
    if (!keptLevel) return
    runCatching(handBack)
        .onSuccess { if (it) log("USB volume: the DAC got its own level back") }
        .onFailure { log("USB volume: could not give the DAC its own level back") }
}
