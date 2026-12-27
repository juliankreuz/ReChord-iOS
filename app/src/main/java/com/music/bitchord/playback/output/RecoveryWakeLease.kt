/*
 * Copyright (C) 2026 ReChord Project
 *
 * Licensed under the GNU General Public License v3.0 (GPL-3.0).
 */
package com.music.bitchord.playback.output

import android.content.Context
import android.os.PowerManager
import android.util.Log

/** Keeps the phone awake for a moment; see [RecoveryWakeLease]. */
internal interface WakeLease {
    fun acquire()
    fun release()
}

/**
 * Keeps the phone awake while the player is stopped only to be started again:
 * after an output error, or while the players are replaced. Media3 holds its own
 * wake lock just while it plays or buffers, so with the screen off the restart
 * would otherwise wait for the phone to wake. Limited to [TIMEOUT_MS], so a
 * restart that never comes costs nothing.
 */
internal class RecoveryWakeLease(private val context: Context) : WakeLease {
    private var wakeLock: PowerManager.WakeLock? = null

    @Synchronized
    override fun acquire() {
        runCatching {
            val lock = wakeLock ?: context.getSystemService(PowerManager::class.java)
                ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, TAG)
                ?.apply { setReferenceCounted(false) }
                ?.also { wakeLock = it }
            lock?.acquire(TIMEOUT_MS)
        }.onFailure { Log.w(TAG, "Recovery wake lock failed", it) }
    }

    @Synchronized
    override fun release() {
        runCatching { wakeLock?.takeIf { it.isHeld }?.release() }
            .onFailure { Log.w(TAG, "Recovery wake lock release failed", it) }
    }

    companion object {
        private const val TAG = "ReChord:PlaybackRecovery"
        const val TIMEOUT_MS = 15_000L
    }
}
