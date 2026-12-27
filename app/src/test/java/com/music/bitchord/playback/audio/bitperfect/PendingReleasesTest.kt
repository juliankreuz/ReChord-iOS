package com.music.bitchord.playback.audio.bitperfect

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PendingReleasesTest {
    private var now = 0L
    private val releases = PendingReleases { now }

    @Test fun pendingUntilEveryReleaseIsDone() {
        assertFalse(releases.pending)
        val first = releases.begin()
        val second = releases.begin()
        releases.end(first)
        assertTrue(releases.pending)
        releases.end(second)
        assertFalse(releases.pending)
    }

    @Test fun aReleaseThatNeverEndsStopsCounting() {
        releases.begin()
        now = PendingReleases.LIMIT_MS - 1
        assertTrue(releases.pending)
        now++
        assertFalse(releases.pending)
    }
}
