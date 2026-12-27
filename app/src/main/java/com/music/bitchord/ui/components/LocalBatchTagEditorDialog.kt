package com.music.bitchord.ui.components

import android.app.Activity
import android.os.Build
import android.provider.MediaStore
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.music.bitchord.R
import com.music.bitchord.data.LocalTagWriter
import com.music.bitchord.data.model.Song
import com.music.bitchord.ui.theme.AccentRed
import kotlinx.coroutines.launch

internal data class BatchTagEditRequest(
    val title: String,
    val subtitle: String,
    val songs: List<Song>,
)

@Composable
internal fun LocalBatchTagEditorDialog(
    request: BatchTagEditRequest,
    onSaved: (List<Song>, String) -> Unit,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val scheme = MaterialTheme.colorScheme
    val songs = request.songs

    val commonAlbum = remember(songs) { commonStringOrNull(songs) { it.albumName.orEmpty() } }
    val commonArtist = remember(songs) { commonStringOrNull(songs) { it.artist } }
    val commonAlbumArtist = remember(songs) { commonStringOrNull(songs) { it.localAlbumArtist.orEmpty() } }
    val commonGenre = remember(songs) { commonStringOrNull(songs) { it.localGenre.orEmpty() } }
    val commonYear = remember(songs) { commonStringOrNull(songs) { it.localYear?.toString().orEmpty() } }
    val commonDisc = remember(songs) { commonStringOrNull(songs) { it.localDiscNumber?.toString().orEmpty() } }

    var album by remember(songs) { mutableStateOf(commonAlbum ?: "") }
    var artist by remember(songs) { mutableStateOf(commonArtist ?: "") }
    var albumArtist by remember(songs) { mutableStateOf(commonAlbumArtist ?: "") }
    var genre by remember(songs) { mutableStateOf(commonGenre ?: "") }
    var year by remember(songs) { mutableStateOf(commonYear ?: "") }
    var disc by remember(songs) { mutableStateOf(commonDisc ?: "") }

    var albumTouched by remember(songs) { mutableStateOf(false) }
    var artistTouched by remember(songs) { mutableStateOf(false) }
    var albumArtistTouched by remember(songs) { mutableStateOf(false) }
    var genreTouched by remember(songs) { mutableStateOf(false) }
    var yearTouched by remember(songs) { mutableStateOf(false) }
    var discTouched by remember(songs) { mutableStateOf(false) }

    var saving by remember { mutableStateOf(false) }
    var progressDone by remember { mutableIntStateOf(0) }
    var progressTotal by remember { mutableIntStateOf(songs.size) }
    var errorMessage by remember { mutableStateOf<String?>(null) }
    var offerAppOnlyFallback by remember { mutableStateOf(false) }
    var pendingPatch by remember { mutableStateOf<LocalTagWriter.BatchTagPatch?>(null) }

    fun resolvedTextPatch(touched: Boolean, value: String, common: String?): String? {
        if (!touched) return null
        val trimmed = value.trim()
        // If tracks started with mixed values and the field is now blank, treat as unchanged
        // so typing then deleting in a "Multiple values" field never wipes every track.
        if (common == null && trimmed.isEmpty()) return null
        return trimmed
    }

    fun buildPatch(): LocalTagWriter.BatchTagPatch {
        val discTrimmed = disc.trim()
        val discEffective = discTouched && (commonDisc != null || discTrimmed.isNotEmpty())
        return LocalTagWriter.BatchTagPatch(
            album = resolvedTextPatch(albumTouched, album, commonAlbum),
            artist = resolvedTextPatch(artistTouched, artist, commonArtist),
            albumArtist = resolvedTextPatch(albumArtistTouched, albumArtist, commonAlbumArtist),
            genre = resolvedTextPatch(genreTouched, genre, commonGenre),
            year = resolvedTextPatch(yearTouched, year, commonYear),
            discNumber = if (discEffective && discTrimmed.isNotEmpty()) discTrimmed.toIntOrNull() else null,
            clearDiscNumber = discEffective && discTrimmed.isEmpty(),
        )
    }

    lateinit var runSave: (LocalTagWriter.BatchTagPatch, Boolean, Boolean) -> Unit

    val writePermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.StartIntentSenderForResult(),
    ) { result ->
        val patch = pendingPatch
        pendingPatch = null
        if (result.resultCode == Activity.RESULT_OK && patch != null) {
            runSave(patch, Build.VERSION.SDK_INT >= Build.VERSION_CODES.R, false)
        } else {
            saving = false
            errorMessage = context.getString(R.string.local_edit_tags_permission_denied)
            offerAppOnlyFallback = true
        }
    }

    runSave = { patch, afterGrant, appOnly ->
        saving = true
        errorMessage = null
        offerAppOnlyFallback = false
        progressDone = 0
        progressTotal = songs.size
        scope.launch {
            when (
                val res = LocalTagWriter.saveBatchTags(
                    context = context,
                    songs = songs,
                    patch = patch,
                    afterSystemGrant = afterGrant,
                    appOnly = appOnly,
                    onProgress = { done, total ->
                        progressDone = done
                        progressTotal = total
                    },
                )
            ) {
                is LocalTagWriter.BatchTagResult.Saved -> {
                    saving = false
                    val notice = when {
                        res.fileWriteCount > 0 && res.appOnlyCount > 0 ->
                            context.getString(R.string.batch_tags_saved_mixed, res.fileWriteCount, res.appOnlyCount)
                        res.appOnlyCount > 0 ->
                            context.getString(R.string.batch_tags_saved_app_only, res.appOnlyCount)
                        else ->
                            context.getString(R.string.batch_tags_saved_files, res.fileWriteCount)
                    }
                    onSaved(res.updatedSongs, notice)
                    onDismiss()
                }
                is LocalTagWriter.BatchTagResult.NeedsWritePermission -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val intentSender = runCatching {
                            MediaStore.createWriteRequest(context.contentResolver, res.mediaUris).intentSender
                        }.getOrNull()
                        if (intentSender != null) {
                            pendingPatch = patch
                            writePermissionLauncher.launch(IntentSenderRequest.Builder(intentSender).build())
                        } else {
                            saving = false
                            errorMessage = context.getString(R.string.local_edit_tags_permission_denied)
                            offerAppOnlyFallback = true
                        }
                    } else {
                        runSave(patch, false, true)
                    }
                }
                is LocalTagWriter.BatchTagResult.NeedsSingleWritePermission -> {
                    pendingPatch = patch
                    writePermissionLauncher.launch(IntentSenderRequest.Builder(res.intentSender).build())
                }
                is LocalTagWriter.BatchTagResult.Error -> {
                    saving = false
                    errorMessage = res.message
                    offerAppOnlyFallback = true
                }
            }
        }
    }

    val fieldColors = OutlinedTextFieldDefaults.colors(
        focusedBorderColor = AccentRed,
        unfocusedBorderColor = scheme.outline.copy(alpha = 0.45f),
        focusedLabelColor = AccentRed,
        unfocusedLabelColor = scheme.onSurfaceVariant,
        cursorColor = AccentRed,
        focusedTextColor = scheme.onSurface,
        unfocusedTextColor = scheme.onSurface,
    )
    val mixedPlaceholder = stringResource(R.string.batch_tags_mixed_placeholder)
    val hasChanges = !buildPatch().isEmpty()

    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        containerColor = scheme.surface,
        titleContentColor = scheme.onSurface,
        textContentColor = scheme.onSurfaceVariant,
        tonalElevation = 0.dp,
        shape = RoundedCornerShape(22.dp),
        title = {
            Column {
                Text(
                    text = stringResource(R.string.edit_album_tags),
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(2.dp))
                Text(
                    text = "${request.title} · ${stringResource(R.string.artwork_tracks_count, songs.size)}",
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.onSurfaceVariant,
                    maxLines = 1,
                )
            }
        },
        text = {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedTextField(
                    value = album,
                    onValueChange = { album = it; albumTouched = true },
                    label = { Text(stringResource(R.string.local_edit_tags_field_album)) },
                    placeholder = if (commonAlbum == null && !albumTouched) ({ Text(mixedPlaceholder) }) else null,
                    singleLine = true,
                    enabled = !saving,
                    colors = fieldColors,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = artist,
                    onValueChange = { artist = it; artistTouched = true },
                    label = { Text(stringResource(R.string.local_edit_tags_field_artist)) },
                    placeholder = if (commonArtist == null && !artistTouched) ({ Text(mixedPlaceholder) }) else null,
                    singleLine = true,
                    enabled = !saving,
                    colors = fieldColors,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = albumArtist,
                    onValueChange = { albumArtist = it; albumArtistTouched = true },
                    label = { Text(stringResource(R.string.local_edit_tags_field_album_artist)) },
                    placeholder = if (commonAlbumArtist == null && !albumArtistTouched) ({ Text(mixedPlaceholder) }) else null,
                    singleLine = true,
                    enabled = !saving,
                    colors = fieldColors,
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = genre,
                    onValueChange = { genre = it; genreTouched = true },
                    label = { Text(stringResource(R.string.local_edit_tags_field_genre)) },
                    placeholder = if (commonGenre == null && !genreTouched) ({ Text(mixedPlaceholder) }) else null,
                    singleLine = true,
                    enabled = !saving,
                    colors = fieldColors,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    OutlinedTextField(
                        value = year,
                        onValueChange = { year = it.filter(Char::isDigit).take(4); yearTouched = true },
                        label = { Text(stringResource(R.string.local_edit_tags_field_year)) },
                        placeholder = if (commonYear == null && !yearTouched) ({ Text(mixedPlaceholder) }) else null,
                        singleLine = true,
                        enabled = !saving,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        colors = fieldColors,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedTextField(
                        value = disc,
                        onValueChange = { disc = it.filter(Char::isDigit).take(3); discTouched = true },
                        label = { Text(stringResource(R.string.local_edit_tags_field_disc)) },
                        placeholder = if (commonDisc == null && !discTouched) ({ Text(mixedPlaceholder) }) else null,
                        singleLine = true,
                        enabled = !saving,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                        colors = fieldColors,
                        modifier = Modifier.weight(1f),
                    )
                }

                if (saving) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(
                            text = stringResource(R.string.batch_tags_saving_progress, progressDone, progressTotal),
                            style = MaterialTheme.typography.bodySmall,
                            color = scheme.onSurfaceVariant,
                        )
                        LinearProgressIndicator(
                            progress = { if (progressTotal > 0) progressDone.toFloat() / progressTotal else 0f },
                            modifier = Modifier.fillMaxWidth(),
                            color = AccentRed,
                        )
                    }
                }

                errorMessage?.let { msg ->
                    Text(
                        text = msg,
                        style = MaterialTheme.typography.bodySmall,
                        color = AccentRed,
                        modifier = Modifier.padding(top = 2.dp),
                    )
                }
            }
        },
        confirmButton = {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (offerAppOnlyFallback && !saving) {
                    TextButton(
                        onClick = {
                            val patch = buildPatch()
                            if (!patch.isEmpty()) runSave(patch, false, true)
                        },
                    ) {
                        Text(stringResource(R.string.local_edit_tags_save_app_only_action), color = scheme.onSurface)
                    }
                }
                Button(
                    onClick = {
                        val patch = buildPatch()
                        if (!patch.isEmpty()) runSave(patch, false, false)
                    },
                    enabled = !saving && hasChanges,
                    colors = ButtonDefaults.buttonColors(
                        containerColor = AccentRed,
                        contentColor = Color.White,
                    ),
                ) {
                    if (saving) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.dp,
                            color = Color.White,
                        )
                    } else {
                        Text(stringResource(R.string.done))
                    }
                }
            }
        },
        dismissButton = {
            TextButton(
                onClick = onDismiss,
                enabled = !saving,
                colors = ButtonDefaults.textButtonColors(contentColor = scheme.onSurface),
            ) {
                Text(stringResource(R.string.cancel))
            }
        },
    )
}

private fun commonStringOrNull(songs: List<Song>, selector: (Song) -> String): String? {
    if (songs.isEmpty()) return ""
    val first = selector(songs.first())
    return if (songs.all { selector(it) == first }) first else null
}
