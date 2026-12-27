package com.music.bitchord.playback.diagnostics

import android.os.Debug
import android.os.SystemClock
import com.music.bitchord.data.AppDiagnostics
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicLong

/**
 * The memory line of the diagnostics. Above [DETAIL_NATIVE_BYTES] of native memory it also says where
 * the rest of the process sits, so a high reading in a listener's log can be traced to its cause.
 */
internal class PlaybackMemoryReport(
    private val scope: CoroutineScope,
    private val loadedModels: () -> Int,
    private val clock: () -> Long = SystemClock::elapsedRealtime,
) {
    data class Buffers(val active: Int, val standby: Int, val quality: Int)

    private val lastDetailAtMs = AtomicLong(NEVER)

    fun record(
        reason: String,
        usedHeapBytes: Long,
        maxHeapBytes: Long,
        artworkBytes: Long,
        buffers: Buffers,
        output: String,
    ) {
        val native = Debug.getNativeHeapAllocatedSize()
        AppDiagnostics.record(
            "Playback memory ($reason): heap $usedHeapBytes/$maxHeapBytes B, " +
                "artwork cache $artworkBytes B, native $native B, " +
                "active ${buffers.active} B, standby ${buffers.standby} B, quality ${buffers.quality} B, $output",
        )
        if (!detailDue(native)) return
        // Reading the process map takes a while: never on the main thread.
        scope.launch(Dispatchers.IO) {
            val info = Debug.MemoryInfo()
            Debug.getMemoryInfo(info)
            AppDiagnostics.record(detailLine(native, loadedModels()) { info.getMemoryStat(it) })
        }
    }

    internal fun detailDue(nativeBytes: Long): Boolean {
        if (nativeBytes < DETAIL_NATIVE_BYTES) return false
        val now = clock()
        val last = lastDetailAtMs.get()
        if (last != NEVER && now - last < DETAIL_INTERVAL_MS) return false
        return lastDetailAtMs.compareAndSet(last, now)
    }

    internal companion object {
        const val DETAIL_NATIVE_BYTES = 300L * 1024 * 1024
        const val DETAIL_INTERVAL_MS = 10 * 60_000L
        private const val NEVER = Long.MIN_VALUE

        fun detailLine(nativeBytes: Long, models: Int, stat: (String) -> String?): String {
            fun mb(name: String) = stat("summary.$name")?.toLongOrNull()?.let { "${it / 1024} MB" } ?: "unknown"
            return "High memory: native ${nativeBytes / (1024 * 1024)} MB in use, " +
                "total ${mb("total-pss")}, native heap ${mb("native-heap")}, graphics ${mb("graphics")}, " +
                "code ${mb("code")}, java ${mb("java-heap")}, other ${mb("private-other")}, " +
                "swapped ${mb("total-swap")}, Smart mix models loaded $models"
        }
    }
}
