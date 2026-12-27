/*
 * Copyright (C) 2026 ReChord Project
 *
 * Licensed under the GNU General Public License v3.0 (GPL-3.0).
 */
package com.music.bitchord.playback.output

import android.content.Context
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer
import com.music.bitchord.data.TrackLog
import com.music.bitchord.playback.audio.bitperfect.BitPerfectOutput
import com.music.bitchord.playback.audio.bitperfect.RawDsdFallbackException
import com.music.bitchord.playback.audio.bitperfect.UsbHandback
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Starts a player again after its output failed, one step of [AudioErrorRecovery]
 * at a time. The output failed, not the track: no cache, retry budget or skip is
 * spent on it. The phone is kept awake until the next try. Main thread only.
 */
internal class OutputErrorRecoverer<P : Any>(
    private val host: Host<P>,
    private val scope: CoroutineScope,
    private val wake: WakeLease,
    clock: () -> Long,
) {
    interface Host<P : Any> {
        /** The player in use now. */
        val player: P?

        /** Counts output changes asked for: one made meanwhile replaces this recovery. */
        val outputRevision: Int
        fun errorName(player: P): String?
        fun rawDsdFallback(player: P): RawDsdFallbackException?

        /** Whether [player] still stands where the output error left it. */
        fun isStoppedByOutput(player: P): Boolean
        fun wantsToPlay(player: P): Boolean
        val targetsDirectUsb: Boolean
        fun normalOutputPending(): Boolean
        fun setSystemOutput(systemOutput: Boolean)
        fun refreshRoute()
        fun prepare(player: P)
    }

    private val ladder = AudioErrorRecovery(clock)
    private var pending: Job? = null
    private var resets = 0

    /** See [AudioErrorRecovery.retryPending]. */
    val retryPending: Boolean get() = ladder.retryPending

    /** A new output starts with a clean record; a try already due then keeps to the listener's output. */
    fun reset() {
        resets++
        ladder.reset()
    }

    fun recover(failed: P) {
        val rawDsd = host.rawDsdFallback(failed)
        if (rawDsd?.disconnected == true) {
            wake.release()
            return
        }
        val step = if (rawDsd != null && ladder.allowRawDsdFallback()) null else ladder.next()
        TrackLog.w("BitChord", "audio output error ${host.errorName(failed)}; recovery step ${step ?: "RAW_DSD_PCM"}")
        pending?.cancel()
        if (step == AudioErrorRecovery.Step.STOP) {
            wake.release()
            return
        }
        val failedOn = host.outputRevision
        val resetsBefore = resets
        if (host.wantsToPlay(failed)) wake.acquire()
        pending = scope.launch {
            delay(if (step == AudioErrorRecovery.Step.RETRY_LATER) AudioErrorRecovery.RETRY_LATER_DELAY_MS else RETRY_DELAY_MS)
            if (step != null || !host.targetsDirectUsb) {
                withTimeoutOrNull(HANDBACK_WAIT_MS) { while (host.normalOutputPending()) delay(50) }
            }
            if (failedOn != host.outputRevision || failed !== host.player || !host.isStoppedByOutput(failed)) return@launch
            // After the long rest the listener may have moved on; their next play prepares it.
            if (step == AudioErrorRecovery.Step.RETRY_LATER && !host.wantsToPlay(failed)) return@launch
            host.setSystemOutput(step == AudioErrorRecovery.Step.SYSTEM_DEFAULT && resets == resetsBefore)
            host.refreshRoute()
            host.prepare(failed)
        }
    }

    companion object {
        const val RETRY_DELAY_MS = 350L

        /** Android's own limit for taking the DAC back, with room to notice it. */
        const val HANDBACK_WAIT_MS = UsbHandback.LIMIT_MS + 500L

        fun isStoppedByOutput(player: Player): Boolean {
            val error = player.playerError ?: return false
            return player.playbackState == Player.STATE_IDLE && AudioErrorRecovery.isOutputError(error)
        }
    }
}

/** [OutputErrorRecoverer]'s view of the service's players. */
internal class PlayerOutputErrorHost(
    private val context: Context,
    private val router: () -> OutputRouter,
    private val currentPlayer: () -> ExoPlayer?,
    private val revision: () -> Int,
    private val applyRoute: () -> Unit,
) : OutputErrorRecoverer.Host<ExoPlayer> {
    override val player: ExoPlayer? get() = currentPlayer()
    override val outputRevision: Int get() = revision()
    override fun errorName(player: ExoPlayer): String? = player.playerError?.errorCodeName
    override fun rawDsdFallback(player: ExoPlayer): RawDsdFallbackException? =
        player.playerError?.let(AudioErrorRecovery::findRawDsdFallback)
    override fun isStoppedByOutput(player: ExoPlayer): Boolean = OutputErrorRecoverer.isStoppedByOutput(player)
    override fun wantsToPlay(player: ExoPlayer): Boolean = player.playWhenReady
    override val targetsDirectUsb: Boolean get() = BitPerfectOutput.targetsDirectUsb
    override fun normalOutputPending(): Boolean = BitPerfectOutput.normalOutputPending(context)
    override fun setSystemOutput(systemOutput: Boolean) {
        router().useSystemOutput = systemOutput
    }
    override fun refreshRoute() = applyRoute()
    override fun prepare(player: ExoPlayer) = player.prepare()
}
