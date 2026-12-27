package com.music.bitchord.data.spotify

import okhttp3.HttpUrl.Companion.toHttpUrl
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PlaylistLinkImporterTest {
    @Test
    fun applePageKeepsOrderAndRepeatedTracksAndFlagsPartialResults() {
        val html = """
            <script id="serialized-server-data">[{"data":{"sections":[
              {"itemKind":"containerDetailHeaderLockup","items":[{"title":"Mix","trackCount":4}]},
              {"itemKind":"trackLockup","items":[
                {"title":"First","subtitleLinks":[{"title":"Artist"}]},
                {"title":"Second","artistName":"Another Artist"},
                {"title":"First","artistName":"Artist"}
              ]}
            ]}}]</script>
        """.trimIndent()
        val (title, tracks, partial) = PlaylistLinkImporter.parseApplePage(html)
        assertEquals("Mix", title)
        assertEquals(listOf("First", "Second", "First"), tracks.map { it.title })
        assertEquals("Artist", tracks.first().artist)
        assertTrue(partial)
    }

    @Test
    fun extractsPlaylistUrlFromSharedTextAndStripsTrailingPunctuation() {
        assertEquals(
            "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
            PlaylistLinkImporter.extractSupportedUrl("Check out this playlist! https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M)."),
        )
        assertEquals(
            "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
            PlaylistLinkImporter.extractSupportedUrl("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
        )
        assertNull(PlaylistLinkImporter.extractSupportedUrl("no link here"))
    }

    @Test
    fun validatesAppleQobuzAndDeezerUrlsIncludingTrailingSlashes() {
        assertTrue(
            PlaylistLinkImporter.isApplePlaylistUrl(
                "https://music.apple.com/us/playlist/favorites/pl.u-12345/".toHttpUrl(),
            ),
        )
        assertEquals(
            "12345678",
            PlaylistLinkImporter.extractQobuzPlaylistId("https://open.qobuz.com/playlist/12345678/".toHttpUrl()),
        )
        assertEquals(
            "987654",
            PlaylistLinkImporter.extractQobuzPlaylistId("https://play.qobuz.com/playlist/987654".toHttpUrl()),
        )
        assertEquals(
            "908622995",
            PlaylistLinkImporter.extractDeezerPlaylistId("https://www.deezer.com/us/playlist/908622995/".toHttpUrl()),
        )
        assertTrue(PlaylistLinkImporter.isExternalPlaylistLink("https://open.qobuz.com/playlist/12345678"))
        assertTrue(PlaylistLinkImporter.isExternalPlaylistLink("https://dzr.page.link/abc123"))
        assertFalse(PlaylistLinkImporter.isExternalPlaylistLink("https://music.youtube.com/playlist?list=PL123456"))
        assertFalse(PlaylistLinkImporter.isExternalPlaylistLink("https://open.spotify.com/track/1234567890123456789012"))
    }

    @Test
    fun parsesDeezerPlaylistAndFlagsPrivateError() {
        val body = """
            {
              "title": "Road Trip",
              "picture_xl": "https://cdn.deezer.com/cover.jpg",
              "nb_tracks": 2,
              "tracks": {
                "data": [
                  {"title": "Song A", "duration": 215, "artist": {"name": "Artist A"}},
                  {"title": "Song B", "duration": 180, "artist": {"name": "Artist B"}}
                ],
                "next": "https://api.deezer.com/playlist/1/tracks?index=2"
              }
            }
        """.trimIndent()
        val parsed = PlaylistLinkImporter.parseDeezerPlaylist(body)
        assertEquals("Road Trip", parsed.title)
        assertEquals("https://cdn.deezer.com/cover.jpg", parsed.coverUrl)
        assertEquals(2, parsed.tracks.size)
        assertEquals(215_000L, parsed.tracks[0].durationMs)
        assertEquals("Artist A", parsed.tracks[0].artist)
        assertEquals("https://api.deezer.com/playlist/1/tracks?index=2", parsed.nextUrl)

        val privateBody = """{"error":{"type":"DataException","message":"no data","code":800}}"""
        val err = assertFailsWith<IllegalStateException> {
            PlaylistLinkImporter.parseDeezerPlaylist(privateBody)
        }
        assertTrue(err.message.orEmpty().contains("private", ignoreCase = true))
    }
}
