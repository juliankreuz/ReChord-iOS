package com.music.bitchord.ui.components

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.music.bitchord.R
import com.music.bitchord.data.model.PlaylistPrivacy
import com.music.bitchord.data.model.Song
import com.music.bitchord.data.settings.AppSettings
import com.music.bitchord.data.spotify.PlaylistLinkImporter
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.materials.ExperimentalHazeMaterialsApi
import dev.chrisbanes.haze.materials.HazeMaterials
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

private val IMPORT_LANGUAGES = listOf(
    "Tamil",
    "Telugu",
    "Kannada",
    "Malayalam",
    "Hindi",
    "English",
    "Multilingual",
    "No Preference",
    "Manual / Other",
)

private val MODAL_SCRIM = Color(0x88000000)

/**
 * Preview tracks from a supported playlist link before saving.
 *
 * Wider centered frosted card (~90% width, max 420dp) with collapsible language
 * picker and side-by-side pill actions. Supports Apple Music, Deezer, Qobuz
 * (public & private), Spotify (public & private), and YouTube Music (public & private).
 */
@OptIn(ExperimentalHazeMaterialsApi::class)
@Composable
fun SpotifyImportAlert(
    hazeState: HazeState,
    signedIn: Boolean,
    initialLink: String? = null,
    /** Called once the user confirms saving; [privacy] is meaningful only when saving to YouTube Music. */
    onImported: (title: String, privacy: PlaylistPrivacy, songs: List<Song>, saveLocally: Boolean, coverUrl: String?) -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val reduceDynamicBlur by AppSettings.reduceDynamicBlur.collectAsStateWithLifecycle()

    var link by remember(initialLink) {
        mutableStateOf(initialLink?.let { PlaylistLinkImporter.extractSupportedUrl(it) ?: it }.orEmpty())
    }
    var editableTitle by remember { mutableStateOf("") }
    var privacy by remember { mutableStateOf(PlaylistPrivacy.PRIVATE) }
    var saveLocally by remember(signedIn) { mutableStateOf(!signedIn) }
    var selectedLanguage by remember { mutableStateOf("No Preference") }
    var languageExpanded by remember { mutableStateOf(false) }
    var customLanguageInput by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    var activeJob by remember { mutableStateOf<Job?>(null) }
    var status by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf(false) }
    var preview by remember { mutableStateOf<PlaylistLinkImporter.Preview?>(null) }
    var copiedNotice by remember { mutableStateOf(false) }

    LaunchedEffect(initialLink) {
        if (initialLink != null) {
            activeJob?.cancel()
            activeJob = null
            working = false
            preview = null
            editableTitle = ""
            status = null
            failed = false
            copiedNotice = false
            link = PlaylistLinkImporter.extractSupportedUrl(initialLink) ?: initialLink
        }
    }

    fun effectiveLanguage(): String? = if (selectedLanguage == "Manual / Other") {
        customLanguageInput.trim().ifBlank { null }
    } else {
        selectedLanguage
    }

    fun cancelWorkOrDismiss() {
        val job = activeJob
        if (working && job != null) {
            job.cancel()
            activeJob = null
            working = false
            status = null
            failed = false
        } else {
            onDismiss()
        }
    }

    fun start() {
        val cleaned = PlaylistLinkImporter.extractSupportedUrl(link) ?: link.trim()
        if (cleaned != link) link = cleaned
        val highestDone = AtomicInteger(0)
        working = true
        failed = false
        copiedNotice = false
        status = context.getString(R.string.playlist_link_fetching)
        activeJob = scope.launch {
            val thisJob = coroutineContext[Job]
            try {
                val result = PlaylistLinkImporter.load(cleaned, effectiveLanguage()) { done, total ->
                    val prev = highestDone.getAndAccumulate(done, ::maxOf)
                    if (done > prev) {
                        scope.launch(Dispatchers.Main.immediate) {
                            if (activeJob === thisJob && working) {
                                status = context.getString(R.string.spotify_import_matching, done, total)
                            }
                        }
                    }
                }
                if (result.songs.isEmpty()) error(context.getString(R.string.spotify_import_none))
                if (activeJob === thisJob) {
                    preview = result
                    editableTitle = result.title
                    if (result.songs.any { com.music.bitchord.data.sources.SourceRegistry.parseTrackKey(it.videoId) != null }) {
                        saveLocally = true
                    }
                    status = null
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (activeJob === thisJob) {
                    status = context.getString(R.string.spotify_import_failed, e.message.orEmpty())
                    failed = true
                }
            } finally {
                if (activeJob === thisJob) {
                    working = false
                    activeJob = null
                }
            }
        }
    }

    fun retryMissedLoose() {
        val current = preview ?: return
        if (current.missed.isEmpty() || working) return
        val highestDone = AtomicInteger(0)
        working = true
        failed = false
        copiedNotice = false
        status = context.getString(R.string.spotify_import_matching, 0, current.missed.size)
        activeJob = scope.launch {
            val thisJob = coroutineContext[Job]
            try {
                val (rescued, stillMissed) = PlaylistLinkImporter.retryMissed(
                    missed = current.missed,
                    language = effectiveLanguage(),
                ) { done, total ->
                    val prev = highestDone.getAndAccumulate(done, ::maxOf)
                    if (done > prev) {
                        scope.launch(Dispatchers.Main.immediate) {
                            if (activeJob === thisJob && working) {
                                status = context.getString(R.string.spotify_import_matching, done, total)
                            }
                        }
                    }
                }
                if (activeJob === thisJob) {
                    preview = current.copy(
                        songs = (current.songs + rescued).distinctBy { it.videoId },
                        missed = stillMissed,
                    )
                    status = null
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (activeJob === thisJob) {
                    status = context.getString(R.string.spotify_import_failed, e.message.orEmpty())
                    failed = true
                }
            } finally {
                if (activeJob === thisJob) {
                    working = false
                    activeJob = null
                }
            }
        }
    }

    BackHandler(enabled = true) {
        cancelWorkOrDismiss()
    }

    AlertScaffold(
        hazeState = hazeState,
        onDismiss = { if (!working) onDismiss() },
        wide = true,
        scrollable = false,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 22.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState()),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    text = stringResource(R.string.playlist_link_title),
                    style = MaterialTheme.typography.titleMedium.copy(fontSize = 18.sp, fontWeight = FontWeight.W600),
                    color = MaterialTheme.colorScheme.onSurface,
                    textAlign = TextAlign.Center,
                )
                val result = preview
                if (result != null) {
                    Spacer(Modifier.height(12.dp))
                    PillTextField(
                        value = editableTitle,
                        onValueChange = { editableTitle = it },
                        placeholder = result.title,
                        enabled = !working,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text, imeAction = ImeAction.Done),
                    )
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = status ?: stringResource(R.string.playlist_link_track_count, result.songs.size),
                        style = MaterialTheme.typography.bodyMedium.copy(fontSize = 13.sp),
                        color = when {
                            failed -> MaterialTheme.colorScheme.error
                            status != null -> MaterialTheme.colorScheme.primary
                            else -> MaterialTheme.colorScheme.onSurface
                        },
                        textAlign = TextAlign.Center,
                    )
                    if (result.partial) {
                        Text(
                            text = stringResource(R.string.playlist_link_partial),
                            modifier = Modifier.padding(top = 4.dp),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                    }
                    if (signedIn) {
                        Spacer(Modifier.height(12.dp))
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            listOf(
                                false to stringResource(R.string.playlist_link_dest_ytm),
                                true to stringResource(R.string.playlist_link_dest_device),
                            ).forEach { (isLocal, label) ->
                                val selected = saveLocally == isLocal
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .clip(RoundedCornerShape(percent = 50))
                                        .background(
                                            if (selected) MaterialTheme.colorScheme.primary
                                            else MaterialTheme.colorScheme.surfaceVariant,
                                        )
                                        .clickable(enabled = !working) { saveLocally = isLocal }
                                        .padding(vertical = 8.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text(
                                        text = label,
                                        style = MaterialTheme.typography.labelLarge.copy(fontSize = 12.sp),
                                        color = if (selected) MaterialTheme.colorScheme.onPrimary
                                        else MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                        }
                        if (!saveLocally) {
                            Text(
                                text = stringResource(R.string.who_can_see_it),
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(top = 12.dp, bottom = 6.dp),
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                PlaylistPrivacy.entries.forEach { option ->
                                    val selected = option == privacy
                                    Box(
                                        modifier = Modifier
                                            .weight(1f)
                                            .clip(RoundedCornerShape(percent = 50))
                                            .background(
                                                if (selected) MaterialTheme.colorScheme.primary
                                                else MaterialTheme.colorScheme.surfaceVariant,
                                            )
                                            .clickable(enabled = !working) { privacy = option }
                                            .padding(vertical = 8.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            text = option.label,
                                            style = MaterialTheme.typography.labelLarge.copy(fontSize = 12.sp),
                                            color = if (selected) MaterialTheme.colorScheme.onPrimary
                                            else MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    val missed = result.missed
                    if (missed.isNotEmpty()) {
                        Text(
                            text = stringResource(R.string.spotify_import_unmatched, missed.size),
                            modifier = Modifier.padding(top = 12.dp, bottom = 6.dp),
                            style = MaterialTheme.typography.bodyMedium.copy(fontSize = 13.sp, lineHeight = 17.sp),
                            color = MaterialTheme.colorScheme.onSurface,
                            textAlign = TextAlign.Center,
                        )
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(bottom = 8.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(percent = 50))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .clickable(enabled = !working) {
                                        val text = missed.joinToString("\n") { t ->
                                            if (t.artist.isBlank()) t.title else "${t.title} - ${t.artist}"
                                        }
                                        clipboard.setText(AnnotatedString(text))
                                        copiedNotice = true
                                    }
                                    .padding(vertical = 7.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = stringResource(
                                        if (copiedNotice) R.string.playlist_link_copied
                                        else R.string.playlist_link_copy_unmatched,
                                    ),
                                    style = MaterialTheme.typography.labelLarge.copy(fontSize = 11.sp),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Box(
                                modifier = Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(percent = 50))
                                    .background(MaterialTheme.colorScheme.surfaceVariant)
                                    .clickable(enabled = !working) { retryMissedLoose() }
                                    .padding(vertical = 7.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    text = stringResource(R.string.playlist_link_retry_loose),
                                    style = MaterialTheme.typography.labelLarge.copy(fontSize = 11.sp),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(max = 180.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .verticalScroll(rememberScrollState())
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            missed.forEach { track ->
                                Text(
                                    text = if (track.artist.isBlank()) track.title else "${track.title} · ${track.artist}",
                                    style = MaterialTheme.typography.bodySmall.copy(fontSize = 12.sp),
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                } else {
                    Text(
                        text = status ?: stringResource(R.string.playlist_link_services),
                        modifier = Modifier.padding(top = 6.dp, bottom = 16.dp),
                        style = MaterialTheme.typography.bodyMedium.copy(fontSize = 13.sp, lineHeight = 18.sp),
                        color = when {
                            status == null -> MaterialTheme.colorScheme.onSurfaceVariant
                            failed -> MaterialTheme.colorScheme.error
                            else -> MaterialTheme.colorScheme.primary
                        },
                        textAlign = TextAlign.Center,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(modifier = Modifier.weight(1f)) {
                            PillTextField(
                                value = link,
                                onValueChange = {
                                    link = it
                                    if (failed) {
                                        status = null
                                        failed = false
                                    }
                                },
                                placeholder = "https://",
                                enabled = !working,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Done),
                                keyboardActions = KeyboardActions(onDone = { if (link.isNotBlank() && !working) start() }),
                            )
                        }
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(percent = 50))
                                .background(MaterialTheme.colorScheme.surfaceVariant)
                                .clickable(enabled = !working) {
                                    val pasted = clipboard.getText()?.text.orEmpty()
                                    val extracted = PlaylistLinkImporter.extractSupportedUrl(pasted) ?: pasted.trim()
                                    if (extracted.isNotEmpty()) {
                                        link = extracted
                                        if (failed) {
                                            status = null
                                            failed = false
                                        }
                                    }
                                }
                                .padding(horizontal = 14.dp, vertical = 11.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = stringResource(R.string.playlist_link_paste),
                                style = MaterialTheme.typography.labelLarge.copy(fontSize = 12.sp),
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    val displayLang = if (selectedLanguage == "Manual / Other" && customLanguageInput.isNotBlank()) {
                        customLanguageInput.trim()
                    } else {
                        selectedLanguage
                    }
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.7f))
                            .clickable(enabled = !working) { languageExpanded = !languageExpanded }
                            .padding(horizontal = 14.dp, vertical = 11.dp),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = stringResource(R.string.spotify_import_language_preference),
                            style = MaterialTheme.typography.bodyMedium.copy(fontSize = 13.sp),
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            text = "$displayLang ${if (languageExpanded) "▴" else "▾"}",
                            style = MaterialTheme.typography.labelLarge.copy(fontSize = 12.sp),
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                    AnimatedVisibility(visible = languageExpanded) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(top = 10.dp),
                        ) {
                            FlowRow(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp),
                            ) {
                                IMPORT_LANGUAGES.forEach { lang ->
                                    val selected = lang == selectedLanguage
                                    Box(
                                        modifier = Modifier
                                            .clip(RoundedCornerShape(percent = 50))
                                            .background(
                                                if (selected) MaterialTheme.colorScheme.primary
                                                else MaterialTheme.colorScheme.surfaceVariant,
                                            )
                                            .clickable(enabled = !working) {
                                                selectedLanguage = lang
                                                if (lang != "Manual / Other") {
                                                    languageExpanded = false
                                                }
                                            }
                                            .padding(horizontal = 11.dp, vertical = 6.dp),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            text = lang,
                                            style = MaterialTheme.typography.labelLarge.copy(fontSize = 11.sp),
                                            color = if (selected) MaterialTheme.colorScheme.onPrimary
                                            else MaterialTheme.colorScheme.onSurfaceVariant,
                                        )
                                    }
                                }
                            }
                            if (selectedLanguage == "Manual / Other") {
                                Spacer(Modifier.height(8.dp))
                                PillTextField(
                                    value = customLanguageInput,
                                    onValueChange = { customLanguageInput = it },
                                    placeholder = stringResource(R.string.spotify_import_language_hint),
                                    enabled = !working,
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text, imeAction = ImeAction.Done),
                                )
                            }
                        }
                    }
                }
            }

            Spacer(Modifier.height(18.dp))
            val result = preview
            val primaryEnabled = if (result != null) !working else (link.isNotBlank() && !working)
            val primaryLabel = stringResource(
                if (result != null) R.string.spotify_import_button else R.string.playlist_link_preview,
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(percent = 50))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                        .clickable(onClick = ::cancelWorkOrDismiss)
                        .padding(vertical = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = stringResource(R.string.cancel),
                        style = MaterialTheme.typography.labelLarge.copy(fontSize = 14.sp, fontWeight = FontWeight.W500),
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(percent = 50))
                        .background(MaterialTheme.colorScheme.primary)
                        .alpha(if (primaryEnabled) 1f else 0.45f)
                        .clickable(enabled = primaryEnabled) {
                            if (result != null) {
                                val finalTitle = editableTitle.trim().ifBlank { result.title }
                                onImported(finalTitle, privacy, result.songs, saveLocally, result.coverUrl)
                                onDismiss()
                            } else {
                                start()
                            }
                        }
                        .padding(vertical = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = primaryLabel,
                        style = MaterialTheme.typography.labelLarge.copy(fontSize = 14.sp, fontWeight = FontWeight.W600),
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                }
            }
        }
    }
}
