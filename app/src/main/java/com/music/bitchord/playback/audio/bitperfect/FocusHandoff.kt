package com.music.bitchord.playback.audio.bitperfect

import androidx.media3.common.Player

/**
 * Whether another app holds the audio, and how often the listener has pressed
 * play or pause since. A sink uses the first to give the DAC up quickly, and the
 * second to tell a listener's play from audio simply coming back.
 */
internal class FocusHandoff(
    private val onTaken: () -> Unit = {},
    /** The listener pressed play, here or from a remote. */
    private val onListenerPlay: () -> Unit = {},
) {
    /** Lost until the listener acts, and lost until the other app finishes. */
    @Volatile
    private var lasting = false

    @Volatile
    private var passing = false

    val taken: Boolean get() = lasting || passing

    @Volatile
    var playerPaused: Boolean = false
        private set

    /** The queue ended, or the player was stopped. */
    @Volatile
    private var finished = false

    /** Nothing is meant to be playing, as opposed to playback waiting for data. */
    val stopped: Boolean get() = playerPaused || finished

    @Volatile
    var listenerActions = 0
        private set

    fun onPlayWhenReady(playWhenReady: Boolean, reason: Int) {
        playerPaused = !playWhenReady
        val wasTaken = taken
        when (reason) {
            Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS -> if (!playWhenReady) lasting = true
            Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST,
            Player.PLAY_WHEN_READY_CHANGE_REASON_REMOTE,
            -> {
                lasting = false
                passing = false
                listenerActions++
                if (playWhenReady) onListenerPlay()
            }
        }
        if (!wasTaken && taken) onTaken()
    }

    fun onPlaybackState(state: Int) {
        finished = state == Player.STATE_ENDED || state == Player.STATE_IDLE
    }

    fun onSuppression(reason: Int) {
        val wasTaken = taken
        passing = reason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS
        if (!wasTaken && taken) onTaken()
    }
}
