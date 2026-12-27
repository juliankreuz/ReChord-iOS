package com.music.bitchord.playback.diagnostics

import com.music.bitchord.data.AppDiagnostics
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackMemoryReportTest {
    private var now = 0L
    private val report = PlaybackMemoryReport(CoroutineScope(Dispatchers.Unconfined), { 2 }) { now }

    @Test
    fun theDetailComesOnlyAboveTheLimitAndAtMostEveryTenMinutes() {
        assertFalse(report.detailDue(PlaybackMemoryReport.DETAIL_NATIVE_BYTES - 1))
        assertTrue(report.detailDue(PlaybackMemoryReport.DETAIL_NATIVE_BYTES))
        now = PlaybackMemoryReport.DETAIL_INTERVAL_MS - 1
        assertFalse(report.detailDue(PlaybackMemoryReport.DETAIL_NATIVE_BYTES))
        now = PlaybackMemoryReport.DETAIL_INTERVAL_MS
        assertTrue(report.detailDue(PlaybackMemoryReport.DETAIL_NATIVE_BYTES))
    }

    @Test
    fun theDetailNamesEachShareAndSaysWhenAndroidGaveNone() {
        val line = PlaybackMemoryReport.detailLine(400L * 1024 * 1024, models = 2) { name ->
            "204800".takeIf { name == "summary.graphics" }
        }
        assertTrue(line, "native 400 MB in use" in line && "graphics 200 MB" in line)
        assertTrue(line, "total unknown" in line && "models loaded 2" in line)
    }

    @Test
    fun anExitSaysHowBigTheAppWasWhenAndroidKnows() {
        assertEquals(
            "Low memory kill (time: 5, pss: 600 MB, rss: 700 MB, importance: 125)",
            AppDiagnostics.exitLine("Low memory kill", 5, 614_400, 716_800, 125),
        )
        assertEquals("App crash (time: 5, importance: 100)", AppDiagnostics.exitLine("App crash", 5, 0, 0, 100))
    }
}
