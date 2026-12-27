/*
 * Copyright (C) 2026 ReChord Project
 *
 * Licensed under the GNU General Public License v3.0 (GPL-3.0).
 */
package com.music.bitchord.playback.audio.bitperfect.usb

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.abs

/**
 * Sees a DAC's volume and mute writes through. usbdac queues each write and
 * reports a failure later; a stream starts at a quiet, safe level, so a lost
 * write would leave the music all but silent. A failed write is sent again a few
 * times, always with the newest value the listener asked for.
 */
internal class HardwareVolumeWriter(
    private val scope: CoroutineScope,
    private val control: Control,
    private val onGaveUp: (GaveUp) -> Unit,
) {
    interface Control {
        /** Queue a write; a failure arrives later, at [onWriteFailed]. */
        fun setDb(db: Double)
        fun setMute(muted: Boolean)

        /** The level in the DAC now, read back where it answers. Blocking. */
        fun readDb(): Double?
    }

    /** [stuckQuiet]: the DAC still plays at the safe starting level, far below what was asked for. */
    data class GaveUp(val retries: Int, val stuckQuiet: Boolean)

    private var wantedDb: Double? = null
    private var wantedMute: Boolean? = null
    private var attempt = 0
    private var retry: Job? = null
    private var stopped = false

    /** Moves with every new request, so an answer read for an older one is dropped. */
    private var request = 0L

    /** A level asked for that the DAC has not confirmed, for the stream that takes over. */
    val pendingDb: Double? @Synchronized get() = wantedDb

    @Synchronized
    fun setDb(db: Double) {
        restart()
        wantedDb = db
        control.setDb(db)
    }

    @Synchronized
    fun setMute(muted: Boolean) {
        restart()
        wantedMute = muted
        control.setMute(muted)
    }

    @Synchronized
    fun onWriteFailed() {
        if (stopped || (wantedDb == null && wantedMute == null)) return
        // A level and a mute that fail together are sent again together.
        if (retry?.isActive == true) return
        val wait = RETRY_DELAYS_MS.getOrNull(attempt)
        retry = if (wait == null) {
            val asked = request
            scope.launch { giveUp(asked) }
        } else {
            attempt++
            scope.launch {
                delay(wait)
                resend()
            }
        }
    }

    /** The DAC answered with [db] and [muted]: whatever they match is done. */
    @Synchronized
    fun onConfirmed(db: Double, muted: Boolean?) {
        wantedDb?.let { if (abs(it - db) <= MATCH_DB) wantedDb = null }
        if (wantedMute == muted) wantedMute = null
        if (wantedDb == null && wantedMute == null) restart()
    }

    /** The listener used the DAC's own control, which replaces what the app had asked for. */
    @Synchronized
    fun onChangedOnDac() {
        restart()
        wantedDb = null
        wantedMute = null
    }

    /** The stream is over; [pendingDb] stays readable. */
    @Synchronized
    fun stop() {
        stopped = true
        retry?.cancel()
        retry = null
    }

    private fun restart() {
        retry?.cancel()
        retry = null
        attempt = 0
        request++
    }

    @Synchronized
    private fun resend() {
        if (stopped) return
        // Done first, so a failure that comes straight back is not taken for this one.
        retry = null
        wantedDb?.let(control::setDb)
        wantedMute?.let(control::setMute)
    }

    private fun giveUp(asked: Long) {
        val current = control.readDb()
        val result = synchronized(this) {
            if (stopped || asked != request) return
            val wanted = wantedDb
            val used = attempt
            retry = null
            attempt = 0
            val stuck = wanted != null && current != null &&
                current <= UsbdacSessionHost.STARTUP_CAP_DB + MATCH_DB && wanted - current >= AUDIBLE_GAP_DB
            if (!stuck) {
                wantedDb = null
                wantedMute = null
            }
            GaveUp(used, stuck)
        }
        onGaveUp(result)
    }

    companion object {
        internal val RETRY_DELAYS_MS = longArrayOf(150L, 400L, 1_000L)

        /** A level lands on the DAC's nearest step, which can be this far from the one asked for. */
        private const val MATCH_DB = 1.0
        private const val AUDIBLE_GAP_DB = 6.0
    }
}
