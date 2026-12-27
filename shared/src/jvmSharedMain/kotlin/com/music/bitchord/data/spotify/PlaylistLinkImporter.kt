package com.music.bitchord.data.spotify

import com.music.bitchord.data.Http
import com.music.bitchord.data.YtMusicRepository
import com.music.bitchord.data.model.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request

object PlaylistLinkImporter {
    data class Preview(
        val title: String,
        val songs: List<Song>,
        val missed: List<SpotifyImportTrack> = emptyList(),
        val partial: Boolean = false,
        val coverUrl: String? = null,
    )

    data class ExternalPlaylistFetch(
        val title: String,
        val tracks: List<SpotifyImportTrack>,
        val partial: Boolean = false,
        val coverUrl: String? = null,
    )

    /**
     * Installed by the app at startup so `:shared` can fetch Qobuz playlists
     * (public and private) using the app's existing `QobuzClient` + `QobuzAuth`.
     */
    @Volatile
    var qobuzPlaylistFetcher: (suspend (playlistId: String) -> ExternalPlaylistFetch)? = null

    private val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
    }

    private val YOUTUBE_HOSTS = setOf("music.youtube.com", "www.youtube.com", "youtube.com", "m.youtube.com")
    private val QOBUZ_HOSTS = setOf("open.qobuz.com", "play.qobuz.com", "www.qobuz.com", "qobuz.com")
    private val DEEZER_HOSTS = setOf("deezer.com", "www.deezer.com", "m.deezer.com")
    private val DEEZER_SHORT_HOSTS = setOf("dzr.page.link", "deezer.page.link", "link.deezer.com")

    private val URL_IN_TEXT = Regex("""(?:spotify:playlist:[A-Za-z0-9]{22}|https?://\S+)""", RegexOption.IGNORE_CASE)
    private val TRAILING_PUNCTUATION = charArrayOf('.', ',', ';', ':', '!', '?', ')', ']', '>', '"', '\'')

    /** Extracts the first playlist URI or HTTP(S) URL from raw pasted or shared text. */
    fun extractSupportedUrl(raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val match = URL_IN_TEXT.find(trimmed)?.value ?: return null
        return match.trimEnd(*TRAILING_PUNCTUATION).ifBlank { null }
    }

    /**
     * True when [raw] is a supported third-party playlist link (Spotify, Apple Music,
     * Qobuz, or Deezer) that should route to the playlist import dialog rather than
     * YouTube Music link handling.
     */
    fun isExternalPlaylistLink(raw: String): Boolean {
        val candidate = extractSupportedUrl(raw) ?: return false
        if (SpotifyImporter.extractPlaylistId(candidate) != null) return true
        val url = candidate.toHttpUrlOrNull() ?: return false
        if (!url.isHttps) return false
        val host = url.host.lowercase()
        return isApplePlaylistUrl(url) ||
            extractQobuzPlaylistId(url) != null ||
            extractDeezerPlaylistId(url) != null ||
            host in DEEZER_SHORT_HOSTS
    }

    suspend fun load(link: String, language: String?, progress: (Int, Int) -> Unit): Preview {
        val cleaned = extractSupportedUrl(link) ?: link.trim()
        val spotify = SpotifyImporter.extractPlaylistId(cleaned)
        if (spotify != null) {
            val fetched = SpotifyImporter.fetchPlaylistTracksDetailed(spotify)
            val (songs, missed) = SpotifyImporter.resolveToSongs(
                fetched.tracks,
                language,
                allowLooseMatches = false,
                onProgress = progress,
            )
            return Preview(
                title = fetched.title,
                songs = songs,
                missed = missed,
                partial = fetched.partial,
                coverUrl = fetched.coverUrl,
            )
        }

        val url = cleaned.toHttpUrlOrNull()
        require(url != null && url.isHttps) { "Enter a supported HTTPS playlist link." }
        val host = url.host.lowercase()

        if (host in YOUTUBE_HOSTS) {
            val id = url.queryParameter("list")?.takeIf {
                it.matches(Regex("[A-Za-z0-9_-]{2,100}")) && !it.startsWith("RD")
            } ?: error("Enter a YouTube playlist link.")
            val browseId = "VL$id"
            val first = YtMusicRepository.browseSongs(browseId).getOrThrow()
            val songs = first.songs.toMutableList()
            val seen = mutableSetOf<String>()
            var next = first.continuation
            var partial = false
            while (next != null) {
                if (!seen.add(next) || seen.size > 200) {
                    partial = true
                    break
                }
                val page = YtMusicRepository.moreSongs(next).getOrNull()
                if (page == null) {
                    partial = true
                    break
                }
                songs.addAll(page.songs)
                next = page.continuation
            }
            return Preview(
                title = first.header?.title ?: "YouTube Music",
                songs = songs,
                partial = partial,
                coverUrl = first.header?.thumbnailUrl,
            )
        }

        val qobuzId = extractQobuzPlaylistId(url)
        if (qobuzId != null) {
            val fetcher = qobuzPlaylistFetcher
                ?: error("Qobuz playlist import is not available in this build.")
            val fetched = fetcher(qobuzId)
            val (songs, missed) = SpotifyImporter.resolveToSongs(
                fetched.tracks,
                language,
                allowLooseMatches = false,
                onProgress = progress,
            )
            return Preview(
                title = fetched.title,
                songs = songs,
                missed = missed,
                partial = fetched.partial,
                coverUrl = fetched.coverUrl,
            )
        }

        val deezerId = extractDeezerPlaylistId(url)
            ?: if (host in DEEZER_SHORT_HOSTS) resolveDeezerShortLink(url) else null
        if (deezerId != null) {
            val fetched = fetchDeezerPlaylist(deezerId)
            val (songs, missed) = SpotifyImporter.resolveToSongs(
                fetched.tracks,
                language,
                allowLooseMatches = false,
                onProgress = progress,
            )
            return Preview(
                title = fetched.title,
                songs = songs,
                missed = missed,
                partial = fetched.partial,
                coverUrl = fetched.coverUrl,
            )
        }

        require(isApplePlaylistUrl(url)) {
            "Enter an Apple Music, Deezer, Qobuz, Spotify, or YouTube Music playlist link."
        }
        val html = withContext(Dispatchers.IO) {
            Http.client.newCall(Request.Builder().url(url).build()).execute().use {
                check(it.isSuccessful) { "Apple Music playlist unavailable (HTTP ${it.code})." }
                it.body?.string().orEmpty()
            }
        }
        val (title, tracks, partial) = parseApplePage(html)
        val (songs, missed) = SpotifyImporter.resolveToSongs(
            tracks,
            language,
            allowLooseMatches = false,
            onProgress = progress,
        )
        return Preview(title, songs, missed, partial)
    }

    /** Retries unmatched tracks with looser matching rules to help rescue missed songs. */
    suspend fun retryMissed(
        missed: List<SpotifyImportTrack>,
        language: String?,
        progress: (Int, Int) -> Unit,
    ): Pair<List<Song>, List<SpotifyImportTrack>> {
        if (missed.isEmpty()) return Pair(emptyList(), emptyList())
        return SpotifyImporter.resolveToSongs(
            tracks = missed,
            language = language,
            allowLooseMatches = true,
            onProgress = progress,
        )
    }

    internal fun isApplePlaylistUrl(url: HttpUrl): Boolean {
        if (url.host.lowercase() != "music.apple.com") return false
        val segments = url.pathSegments.filter { it.isNotBlank() }
        return segments.size >= 3 &&
            segments[1] == "playlist" &&
            segments.last().matches(Regex("pl\\.[A-Za-z0-9-]+"))
    }

    internal fun extractQobuzPlaylistId(url: HttpUrl): String? {
        if (url.host.lowercase() !in QOBUZ_HOSTS) return null
        val segments = url.pathSegments.filter { it.isNotBlank() }
        val idx = segments.indexOf("playlist")
        if (idx == -1 || idx + 1 >= segments.size) return null
        return segments[idx + 1].takeIf { it.matches(Regex("[0-9]{1,20}")) }
    }

    internal fun extractDeezerPlaylistId(url: HttpUrl): String? {
        if (url.host.lowercase() !in DEEZER_HOSTS) return null
        val segments = url.pathSegments.filter { it.isNotBlank() }
        val idx = segments.indexOf("playlist")
        if (idx == -1 || idx + 1 >= segments.size) return null
        return segments[idx + 1].takeIf { it.matches(Regex("[0-9]{1,20}")) }
    }

    private suspend fun resolveDeezerShortLink(url: HttpUrl): String = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(url).build()
        val finalUrl = Http.client.newCall(request).execute().use { response ->
            response.request.url
        }
        extractDeezerPlaylistId(finalUrl)
            ?: error("That Deezer link does not point to a playlist.")
    }

    private suspend fun fetchDeezerPlaylist(playlistId: String): ExternalPlaylistFetch = withContext(Dispatchers.IO) {
        val firstUrl = "https://api.deezer.com/playlist/$playlistId"
        val firstBody = Http.client.newCall(Request.Builder().url(firstUrl).build()).execute().use { response ->
            check(response.isSuccessful) { "Deezer playlist unavailable (HTTP ${response.code})." }
            response.body?.string().orEmpty()
        }
        val firstPage = parseDeezerPlaylist(firstBody)
        val tracks = firstPage.tracks.toMutableList()
        var nextUrl = firstPage.nextUrl
        var partial = false
        val seen = mutableSetOf<String>()
        while (nextUrl != null) {
            currentCoroutineContext().ensureActive()
            if (!seen.add(nextUrl) || seen.size > 100) {
                partial = true
                break
            }
            val pageBody = runCatching {
                Http.client.newCall(Request.Builder().url(nextUrl).build()).execute().use { response ->
                    if (!response.isSuccessful) error("HTTP ${response.code}")
                    response.body?.string().orEmpty()
                }
            }.getOrNull()
            if (pageBody == null) {
                partial = true
                break
            }
            val parsed = runCatching { parseDeezerTracksPage(pageBody) }.getOrNull()
            if (parsed == null) {
                partial = true
                break
            }
            tracks.addAll(parsed.first)
            nextUrl = parsed.second
        }
        if (firstPage.expectedTotal != null && tracks.size < firstPage.expectedTotal) {
            partial = true
        }
        check(tracks.isNotEmpty()) { "No readable tracks in this Deezer playlist." }
        ExternalPlaylistFetch(
            title = firstPage.title,
            tracks = tracks,
            partial = partial,
            coverUrl = firstPage.coverUrl,
        )
    }

    internal data class DeezerPlaylistPage(
        val title: String,
        val coverUrl: String?,
        val tracks: List<SpotifyImportTrack>,
        val nextUrl: String?,
        val expectedTotal: Int?,
    )

    internal fun parseDeezerPlaylist(body: String): DeezerPlaylistPage {
        val root = json.parseToJsonElement(body) as? JsonObject
            ?: error("Deezer returned an unexpected response.")
        val err = root["error"] as? JsonObject
        if (err != null) {
            val code = (err["code"] as? JsonPrimitive)?.intOrNull
            if (code == 800) {
                error("This Deezer playlist is private or unavailable. Make it public to import by link.")
            }
            val msg = err.text("message") ?: "Deezer error"
            error(msg)
        }
        val title = root.text("title")?.takeIf(String::isNotBlank) ?: "Deezer"
        val coverUrl = root.text("picture_xl") ?: root.text("picture_big") ?: root.text("picture_medium")
        val expectedTotal = (root["nb_tracks"] as? JsonPrimitive)?.intOrNull
        val tracksObj = root["tracks"] as? JsonObject
        val items = (tracksObj?.get("data") as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
        val tracks = items.mapNotNull(::parseDeezerTrack)
        val nextUrl = tracksObj?.text("next")?.takeIf(String::isNotBlank)
        return DeezerPlaylistPage(title, coverUrl, tracks, nextUrl, expectedTotal)
    }

    internal fun parseDeezerTracksPage(body: String): Pair<List<SpotifyImportTrack>, String?> {
        val root = json.parseToJsonElement(body) as? JsonObject
            ?: error("Deezer tracks page was invalid.")
        val items = (root["data"] as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
        val tracks = items.mapNotNull(::parseDeezerTrack)
        val nextUrl = root.text("next")?.takeIf(String::isNotBlank)
        return Pair(tracks, nextUrl)
    }

    private fun parseDeezerTrack(item: JsonObject): SpotifyImportTrack? {
        val title = item.text("title")?.takeIf(String::isNotBlank) ?: return null
        val artist = (item["artist"] as? JsonObject)?.text("name").orEmpty()
        val durationSec = (item["duration"] as? JsonPrimitive)?.longOrNull
        return SpotifyImportTrack(
            title = title.trim(),
            artist = artist.trim(),
            durationMs = durationSec?.takeIf { it > 0 }?.times(1000L),
        )
    }

    // Public-page parsing adapted from Mochy-Music, GPL-3.0.
    // https://github.com/realidkroo/Mochy-Music/blob/fb929ecf5b7f358efc2c82eeb0e8bd364e1a574c/app/src/main/kotlin/com/mochyy/mochymusic/importer/LinkImporter.kt
    internal fun parseApplePage(html: String): Triple<String, List<SpotifyImportTrack>, Boolean> {
        val script = Regex("""<script[^>]*id="serialized-server-data"[^>]*>(.*?)</script>""", RegexOption.DOT_MATCHES_ALL)
            .find(html)?.groupValues?.get(1) ?: error("Apple Music did not expose playlist data.")
        val root = Json.parseToJsonElement(script)
        val data = (root as? JsonArray) ?: ((root as? JsonObject)?.get("data") as? JsonArray)
        val page = (data?.firstOrNull() as? JsonObject)?.get("data") as? JsonObject
        val sections = (page?.get("sections") as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
        val header = (sections.firstOrNull { it.text("itemKind") == "containerDetailHeaderLockup" }
            ?.get("items") as? JsonArray)?.firstOrNull() as? JsonObject
        val tracks = sections.filter { it.text("itemKind") == "trackLockup" }
            .flatMap { (it["items"] as? JsonArray).orEmpty() }
            .filterIsInstance<JsonObject>()
            .mapNotNull { item ->
                val title = item.text("title")?.takeIf(String::isNotBlank) ?: return@mapNotNull null
                val artists = (item["subtitleLinks"] as? JsonArray).orEmpty().filterIsInstance<JsonObject>()
                    .mapNotNull { it.text("title") }
                SpotifyImportTrack(title, item.text("artistName") ?: artists.joinToString(", "), item.text("duration")?.toLongOrNull())
            }
        check(tracks.isNotEmpty()) { "No readable tracks in this Apple Music playlist." }
        return Triple(header?.text("title") ?: "Apple Music", tracks,
            (header?.text("trackCount")?.toIntOrNull() ?: tracks.size) > tracks.size)
    }

    private fun JsonObject.text(key: String): String? = (get(key) as? JsonPrimitive)?.contentOrNull
}
