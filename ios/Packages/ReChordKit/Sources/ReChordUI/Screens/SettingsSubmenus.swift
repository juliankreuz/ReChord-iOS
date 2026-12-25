// ReChordUI — Additional Settings Category Submenus (Android SettingsGeneralSections.kt & SettingsChoicePages.kt parity).
// Covers Downloads Settings, Content Preferences, Storage, Miscellaneous, Diagnostics, Language, and Quality Choice Pages.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Streaming Audio Quality Picker (On Wi-Fi / On Mobile Data)

struct AudioQualityPickerView: View {
    let title: String
    @Binding var selection: StreamingAudioQuality
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: title,
                footer: "Higher quality uses more data. Downloaded and local lossless files always play at their original resolution.",
                colors: colors
            ) {
                ForEach(Array(StreamingAudioQuality.allCases.enumerated()), id: \.element.id) { idx, option in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = option
                    } label: {
                        HStack {
                            Text(option.displayName)
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            if selection == option {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.primary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
    }
}

// MARK: - Category 1: Downloads Settings + Library (Android SettingsAudioSections.kt & SettingsChoicePages.kt parity)

struct DownloadsSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var saveLocationValue: String {
        switch player.settings.downloadSaveMode {
        case .documentsFiles:
            return DownloadSaveMode.documentsFiles.displayName
        case .customFolder:
            return player.settings.downloadFolderDisplayName.isEmpty
                ? DownloadSaveMode.customFolder.displayName
                : player.settings.downloadFolderDisplayName
        case .appPrivate:
            return DownloadSaveMode.appPrivate.displayName
        }
    }

    private var wifiOnlyBlockingBadge: String? {
        (player.settings.downloadWifiOnly && NetworkPathMonitor.shared.isOnCellularOrExpensive)
            ? ReChordL10n.string("downloads_blocking_badge", fallback: "Blocking")
            : nil
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let effectiveSongTemplate = DownloadPathTemplate.effective(
            player.settings.downloadTemplate,
            isPlaylist: false
        )
        let effectivePlaylistTemplate = DownloadPathTemplate.effective(
            player.settings.downloadPlaylistTemplate,
            isPlaylist: true
        )

        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(colors: colors) {
                    // 1. Download quality
                    NavigationLink {
                        DownloadQualityPickerView(
                            selection: Binding(
                                get: { player.settings.downloadQuality },
                                set: { player.settings.downloadQuality = $0 }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "music.note",
                            title: ReChordL10n.string("download_quality", fallback: "Download quality"),
                            subtitle: ReChordL10n.string("download_quality_dialog_subtitle", fallback: "For files kept on this device"),
                            value: player.settings.downloadQuality.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    // 2. Download over Wi-Fi only (indented sub-row directly below Download quality)
                    ReChordSettingsSubRow(
                        icon: "wifi",
                        title: ReChordL10n.string("download_wifi_only", fallback: "Download over Wi-Fi only"),
                        subtitle: ReChordL10n.string("download_wifi_only_subtitle", fallback: "Pause downloads on mobile data"),
                        badge: wifiOnlyBlockingBadge,
                        isOn: Binding(
                            get: { player.settings.downloadWifiOnly },
                            set: { player.settings.downloadWifiOnly = $0 }
                        ),
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    // 3. Save to
                    NavigationLink {
                        DownloadSaveModePickerView(settings: player.settings)
                    } label: {
                        ReChordSettingsRow(
                            icon: "folder",
                            title: ReChordL10n.string("download_save_to", fallback: "Save to"),
                            subtitle: ReChordL10n.string("download_save_to_subtitle", fallback: "Existing downloads stay where they are."),
                            value: saveLocationValue,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    // 4. Folder & file naming (single tracks & albums)
                    NavigationLink {
                        DownloadTemplateEditorView(
                            title: ReChordL10n.string("download_template_title", fallback: "File and folder template"),
                            isPlaylist: false,
                            template: Binding(
                                get: { player.settings.downloadTemplate },
                                set: { player.settings.downloadTemplate = $0 }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "folder.badge.gearshape",
                            title: ReChordL10n.string("download_template_title", fallback: "File and folder template"),
                            subtitle: effectiveSongTemplate,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    // 5. Playlist folder & file naming
                    NavigationLink {
                        DownloadTemplateEditorView(
                            title: ReChordL10n.string("download_playlist_template_title", fallback: "Playlist template"),
                            isPlaylist: true,
                            template: Binding(
                                get: { player.settings.downloadPlaylistTemplate },
                                set: { player.settings.downloadPlaylistTemplate = $0 }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "music.note.list",
                            title: ReChordL10n.string("download_playlist_template_title", fallback: "Playlist template"),
                            subtitle: effectivePlaylistTemplate,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    // 6. Sync downloaded playlists
                    ReChordSettingsToggleRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: ReChordL10n.string("sync_downloaded_playlists", fallback: "Keep playlists updated"),
                        subtitle: ReChordL10n.string("sync_downloaded_playlists_subtitle", fallback: "Automatically download new tracks added to downloaded playlists"),
                        isOn: Binding(
                            get: { player.settings.syncDownloadedPlaylists },
                            set: { player.settings.syncDownloadedPlaylists = $0 }
                        ),
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    // 7. Auto-download liked songs
                    ReChordSettingsToggleRow(
                        icon: "heart.circle",
                        title: ReChordL10n.string("download_liked_songs", fallback: "Download liked songs"),
                        subtitle: ReChordL10n.string("download_liked_songs_subtitle", fallback: "Downloads your Liked Music and every song you like from now on"),
                        isOn: Binding(
                            get: { player.settings.autoDownloadLiked },
                            set: { player.settings.autoDownloadLiked = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("offline_library", fallback: "Offline Library"),
                    colors: colors
                ) {
                    NavigationLink {
                        DownloadsLibraryView(player: player, downloads: online.downloads, online: online)
                    } label: {
                        ReChordSettingsRow(
                            icon: "arrow.down.circle",
                            title: ReChordL10n.string("manage_downloads", fallback: "Manage Downloads"),
                            subtitle: ReChordL10n.string("manage_downloads_subtitle", fallback: "View and play saved offline tracks"),
                            value: "\(online.downloads.records.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("downloads", fallback: "Downloads"))
    }
}

// MARK: - Download Quality Picker (Android SettingsChoicePages.kt parity)

private struct DownloadQualityPickerView: View {
    @Binding var selection: DownloadQuality
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("download_quality", fallback: "Download quality"),
                footer: ReChordL10n.string(
                    "download_quality_footer",
                    fallback: "Lossless downloads preserve FLAC/ALAC when available from your configured sources and fall back to the highest available stream otherwise."
                ),
                colors: colors
            ) {
                ForEach(Array(DownloadQuality.bestFirst.enumerated()), id: \.element.id) { idx, option in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = option
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.displayName)
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(colors.onBackground)
                                Text("\(option.detail) · \(option.perTrackEstimate)")
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer()
                            if selection == option {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.primary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("download_quality", fallback: "Download quality"))
    }
}

// MARK: - Download Save Location Picker (Documents/Files · Custom Folder · App Private)

private struct DownloadSaveModePickerView: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showFolderPicker = false
    @State private var folderError: String?

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_save_to", fallback: "Save to"),
                    footer: ReChordL10n.string(
                        "download_save_to_footer",
                        fallback: "Existing downloads stay playable in place. Changing this applies to new downloads."
                    ),
                    colors: colors
                ) {
                    ForEach(Array(DownloadSaveMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            if mode == .customFolder {
                                if settings.downloadFolderBookmarkData != nil {
                                    settings.downloadSaveMode = .customFolder
                                } else {
                                    showFolderPicker = true
                                }
                            } else {
                                settings.downloadSaveMode = mode
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.displayName)
                                        .font(.system(size: 16))
                                        .foregroundStyle(colors.onBackground)
                                    Text(subtitle(for: mode))
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer()
                                if settings.downloadSaveMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                ReChordSettingsGroup(colors: colors) {
                    Button {
                        showFolderPicker = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "folder.badge.plus",
                            title: settings.downloadFolderDisplayName.isEmpty
                                ? ReChordL10n.string("download_choose_folder", fallback: "Choose custom folder…")
                                : ReChordL10n.string("download_change_folder", fallback: "Change custom folder…"),
                            subtitle: settings.downloadFolderDisplayName.isEmpty ? nil : settings.downloadFolderDisplayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                if let folderError {
                    Text(folderError)
                        .font(.system(size: 13))
                        .foregroundStyle(.red)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("download_save_to", fallback: "Save to"))
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    #if os(macOS)
                    let bookmark = try url.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    #else
                    let bookmark = try url.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    #endif
                    settings.downloadFolderBookmarkData = bookmark
                    settings.downloadFolderDisplayName = url.lastPathComponent
                    settings.downloadSaveMode = .customFolder
                    folderError = nil
                } catch {
                    folderError = error.localizedDescription
                }
            case .failure(let error):
                folderError = error.localizedDescription
            }
        }
    }

    private func subtitle(for mode: DownloadSaveMode) -> String {
        switch mode {
        case .documentsFiles:
            return ReChordL10n.string("download_save_documents_desc", fallback: "Visible in the Files app under On My iPhone › ReChord › Downloads")
        case .customFolder:
            if !settings.downloadFolderDisplayName.isEmpty {
                return "\(ReChordL10n.string("download_save_custom_selected", fallback: "Saving into")): \(settings.downloadFolderDisplayName)"
            }
            return ReChordL10n.string("download_save_custom_desc", fallback: "Pick any folder in Files, iCloud Drive, or external storage")
        case .appPrivate:
            return ReChordL10n.string("download_save_private_desc", fallback: "Stored privately inside ReChord's app container")
        }
    }
}

// MARK: - Folder & File Naming Template Editor (Android DownloadPathTemplate.kt + SettingsChoicePages.kt parity)

private struct DownloadTemplateEditorView: View {
    let title: String
    let isPlaylist: Bool
    @Binding var template: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String = ""

    private var defaultTemplate: String {
        isPlaylist ? DownloadPathTemplate.defaultPlaylistTemplate : DownloadPathTemplate.defaultTemplate
    }

    private var presets: [String] {
        isPlaylist ? DownloadPathTemplate.playlistPresets : DownloadPathTemplate.songPresets
    }

    private var availableTags: [String] {
        isPlaylist
            ? ["playlist", "tracknumber", "artist", "albumartist", "album", "title"]
            : ["artist", "albumartist", "album", "title", "tracknumber"]
    }

    private var validation: DownloadPathTemplate.ValidationResult {
        DownloadPathTemplate.validate(draft, isPlaylist: isPlaylist)
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let preview = DownloadPathTemplate.preview(template: draft, isPlaylist: isPlaylist)

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // 1. Editable template field + validation banner
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_input_label", fallback: "Path template"),
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField(defaultTemplate, text: $draft)
                            .font(.system(size: 14, design: .monospaced))
                            .foregroundStyle(colors.onBackground)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled(true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(colors.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        validation.error != nil ? Color.red.opacity(0.75) : colors.outline.opacity(0.35),
                                        lineWidth: 1
                                    )
                            )

                        if let error = validation.error {
                            Label(validationErrorMessage(error), systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.red)
                        } else if let warning = validation.warning {
                            Label(validationWarningMessage(warning), systemImage: "info.circle")
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .padding(14)
                }

                // 2. Clickable placeholder tag chips
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_tags", fallback: "Insert tag"),
                    colors: colors
                ) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(availableTags, id: \.self) { tag in
                                Button {
                                    draft = DownloadPathTemplate.insertTag(tag, into: draft)
                                } label: {
                                    Text("{\(tag)}")
                                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                                        .foregroundStyle(colors.onBackground)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(colors.background.opacity(0.8), in: Capsule())
                                        .overlay(Capsule().strokeBorder(colors.outline.opacity(0.35), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                }

                // 3. Live preview (with album and single without album)
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_preview_label", fallback: "Live preview"),
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ReChordL10n.string("download_preview_album", fallback: "Album track"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(preview.withAlbum)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(colors.onBackground)
                        }

                        ReChordRowDivider(startInset: 0, colors: colors)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(ReChordL10n.string("download_template_preview_no_album", fallback: "Without album"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(preview.withoutAlbum)
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(colors.onBackground)
                        }
                    }
                    .padding(14)
                }

                // 4. Built-in presets
                ReChordSettingsGroup(
                    header: ReChordL10n.string("download_template_presets", fallback: "Presets"),
                    colors: colors
                ) {
                    ForEach(Array(presets.enumerated()), id: \.offset) { idx, preset in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            draft = preset
                        } label: {
                            HStack(spacing: 12) {
                                Text(preset)
                                    .font(.system(size: 13.5, design: .monospaced))
                                    .foregroundStyle(colors.onBackground)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                                Spacer()
                                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == preset {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 5. Reset to default
                ReChordSettingsGroup(colors: colors) {
                    Button {
                        draft = defaultTemplate
                    } label: {
                        ReChordSettingsRow(
                            icon: "arrow.counterclockwise",
                            title: ReChordL10n.string("download_template_reset", fallback: "Reset"),
                            subtitle: defaultTemplate,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
        .onAppear {
            draft = template.isEmpty ? defaultTemplate : template
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(ReChordL10n.string("download_template_save", fallback: "Save")) {
                    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    template = trimmed.isEmpty ? defaultTemplate : trimmed
                    dismiss()
                }
                .fontWeight(.semibold)
                .disabled(!validation.isValid)
            }
        }
    }

    private func validationErrorMessage(_ error: DownloadPathTemplate.ValidationError) -> String {
        switch error {
        case .empty:
            return ReChordL10n.string("download_template_err_empty", fallback: error.defaultMessage)
        case .leadingSlash:
            return ReChordL10n.string("download_template_err_leading_slash", fallback: error.defaultMessage)
        case .trailingSlash:
            return ReChordL10n.string("download_template_err_trailing_slash", fallback: error.defaultMessage)
        case .emptySegment:
            return ReChordL10n.string("download_template_err_empty_segment", fallback: error.defaultMessage)
        case .parentTraversal:
            return ReChordL10n.string("download_template_err_parent_traversal", fallback: error.defaultMessage)
        case .driveOrSchemePrefix:
            return ReChordL10n.string("download_template_err_drive_prefix", fallback: error.defaultMessage)
        case .unclosedBrace:
            return ReChordL10n.string("download_template_err_unclosed_brace", fallback: error.defaultMessage)
        case .strayClosingBrace:
            return ReChordL10n.string("download_template_err_stray_brace", fallback: error.defaultMessage)
        case .nestedBrace:
            return ReChordL10n.string("download_template_err_nested_brace", fallback: error.defaultMessage)
        case .emptyTag:
            return ReChordL10n.string("download_template_err_empty_tag", fallback: error.defaultMessage)
        case let .unknownTag(found, suggestion):
            if let suggestion {
                let fmt = ReChordL10n.string("download_template_err_unknown_tag_suggest", fallback: "Unknown tag {%1$@}. Did you mean {%2$@}?")
                return String(format: fmt, found, suggestion)
            }
            let fmt = ReChordL10n.string("download_template_err_unknown_tag", fallback: "Unknown tag {%1$@}.")
            return String(format: fmt, found)
        case let .illegalCharacter(ch):
            let fmt = ReChordL10n.string("download_template_err_illegal_char", fallback: "Character '%1$@' is not allowed in file or folder names.")
            return String(format: fmt, String(ch))
        case .missingUniqueTag:
            return ReChordL10n.string("download_template_err_missing_unique", fallback: error.defaultMessage)
        }
    }

    private func validationWarningMessage(_ warning: DownloadPathTemplate.ValidationWarning) -> String {
        switch warning {
        case .playlistTagInSongTemplate:
            return ReChordL10n.string("download_template_warn_playlist", fallback: warning.defaultMessage)
        }
    }
}

// MARK: - Category 3: Content Preferences

struct ContentPreferencesSettingsSubmenu: View {
    let settings: AppSettings
    let online: OnlineMusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private let languages = ["System", "English", "Español", "Français", "Deutsch", "日本語", "한국어", "Português", "中文"]
    private let regions = ["Auto", "United States", "United Kingdom", "Canada", "Japan", "South Korea", "Germany", "France", "Philippines", "India", "Brazil"]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Regional Catalog", colors: colors) {
                    NavigationLink {
                        StringChoicePickerView(
                            title: "Content Language",
                            options: languages,
                            selection: Binding(
                                get: { settings.contentLanguage },
                                set: { newValue in
                                    settings.contentLanguage = newValue
                                    Task {
                                        await online.applyContentLocale(
                                            language: newValue,
                                            region: settings.contentRegion
                                        )
                                        await online.refreshHome(force: true)
                                        await online.refreshExplore(force: true)
                                    }
                                }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "globe",
                            title: "Content Language",
                            value: settings.contentLanguage,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        StringChoicePickerView(
                            title: "Content Region",
                            options: regions,
                            selection: Binding(
                                get: { settings.contentRegion },
                                set: { newValue in
                                    settings.contentRegion = newValue
                                    Task {
                                        await online.applyContentLocale(
                                            language: settings.contentLanguage,
                                            region: newValue
                                        )
                                        await online.refreshHome(force: true)
                                        await online.refreshExplore(force: true)
                                    }
                                }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "mappin.and.ellipse",
                            title: "Content Region",
                            value: settings.contentRegion,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                ReChordSettingsGroup(header: "Filtering & Playback", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "hand.raised",
                        title: "Hide Explicit Content",
                        subtitle: "Filter explicit tracks when metadata is provided",
                        isOn: Binding(
                            get: { settings.hideExplicitContent },
                            set: { newValue in
                                settings.hideExplicitContent = newValue
                                online.hideExplicitContent = newValue
                                Task {
                                    await online.refreshHome(force: true)
                                    await online.refreshExplore(force: true)
                                }
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "music.note",
                        title: "Prefer Audio-Only Versions",
                        subtitle: "Start online playback with album audio before switching to Music Video",
                        isOn: Binding(
                            get: { settings.preferAudioOnly },
                            set: { settings.preferAudioOnly = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "film",
                        title: "Hide Home Videos",
                        subtitle: "Filter music video shelves from the Home feed",
                        isOn: Binding(
                            get: { settings.hideHomeVideos },
                            set: { settings.hideHomeVideos = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "dot.radiowaves.left.and.right",
                        title: "Show Radio on Home",
                        subtitle: "Display the quick-start Radio section under Explore on Home",
                        isOn: Binding(
                            get: { settings.showHomeRadio },
                            set: { settings.showHomeRadio = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "square",
                        title: "Square Video Thumbnails",
                        subtitle: "Crop widescreen video artwork to match square album covers",
                        isOn: Binding(
                            get: { settings.squareVideoThumbnails },
                            set: { settings.squareVideoThumbnails = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Home", colors: colors) {
                    NavigationLink {
                        HomeSectionsSettingsSubmenu(settings: settings)
                    } label: {
                        ReChordSettingsRow(
                            icon: "rectangle.grid.1x2",
                            title: "Home Sections",
                            subtitle: "Choose which Featured cards and Home shelves appear",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Content Preferences")
    }
}

/// Home screen section visibility switches mirroring Android's `HomeSectionSettings`.
struct HomeSectionsSettingsSubmenu: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private let featuredEntries: [(key: String, icon: String, title: String)] = [
        (HomeSections.carousel, "sparkles.rectangle.stack", "Show Featured Carousel"),
        (HomeSections.continueListening, "play.circle", "Continue Listening"),
        (HomeSections.release, "sparkles", "New from Your Artists"),
        (HomeSections.song, "music.note", "Song Recommendations"),
        (HomeSections.artist, "person.2", "Artist Recommendations"),
    ]

    private let shelfEntries: [(key: String, icon: String, title: String)] = [
        (HomeSections.recents, "clock.arrow.circlepath", "Recents"),
        (HomeSections.explore, "square.grid.2x2", "Explore"),
        (HomeSections.radio, "dot.radiowaves.left.and.right", "Radio"),
        (HomeSections.quickPicks, "text.badge.star", "Quick Picks"),
        (HomeSections.moods, "tag", "Find Your Mood"),
        (HomeSections.topSongs, "chart.bar", "Top Songs"),
        (HomeSections.trending, "chart.line.uptrend.xyaxis", "Trending"),
    ]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 16) {
                ReChordSettingsGroup(header: "Featured Carousel", colors: colors) {
                    ForEach(Array(featuredEntries.enumerated()), id: \.element.key) { index, entry in
                        if index > 0 { ReChordRowDivider(colors: colors) }
                        ReChordSettingsToggleRow(
                            icon: entry.icon,
                            title: entry.title,
                            isOn: Binding(
                                get: { settings.isHomeSectionVisible(entry.key) },
                                set: { settings.setHomeSectionVisible(entry.key, $0) }
                            ),
                            colors: colors
                        )
                    }
                }

                ReChordSettingsGroup(header: "Home Shelves", colors: colors) {
                    ForEach(Array(shelfEntries.enumerated()), id: \.element.key) { index, entry in
                        if index > 0 { ReChordRowDivider(colors: colors) }
                        ReChordSettingsToggleRow(
                            icon: entry.icon,
                            title: entry.title,
                            isOn: Binding(
                                get: { settings.isHomeSectionVisible(entry.key) },
                                set: { settings.setHomeSectionVisible(entry.key, $0) }
                            ),
                            colors: colors
                        )
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Home Sections")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - Category 7: Storage

struct StorageSettingsSubmenu: View {
    let settings: AppSettings
    let online: OnlineMusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var artworkCacheBytes: Int64 = 0
    @State private var streamCacheBytes: Int64 = 0
    @State private var clearedBanner = false
    @State private var streamClearedBanner = false

    private let cacheLimitsMb = [64, 128, 256, 512]
    private let streamCacheLimitsMb = [256, 512, 1024, 2048, 4096]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Cache Usage", colors: colors) {
                    ReChordSettingsRow(
                        icon: "photo.stack",
                        title: "Artwork Cache",
                        subtitle: clearedBanner ? "Cache cleared" : "Downsampled local & remote album covers",
                        value: formatBytes(artworkCacheBytes),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "waveform.and.magnifyingglass",
                        title: "Stream Audio Cache",
                        subtitle: streamClearedBanner ? "Stream cache cleared" : "Recently streamed online audio kept for instant replay",
                        value: formatBytes(streamCacheBytes),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "arrow.down.doc",
                        title: "Downloaded Tracks",
                        value: "\(online.downloads.records.count) files",
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    Button {
                        Task {
                            await ArtworkCache.shared.purgeAll()
                            artworkCacheBytes = await ArtworkCache.shared.diskUsageBytes()
                            clearedBanner = true
                        }
                    } label: {
                        Text("Clear Artwork Cache")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    Button {
                        Task {
                            await StreamAudioCache.shared.clearAll()
                            streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
                            streamClearedBanner = true
                        }
                    } label: {
                        Text("Clear Stream Cache")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                ReChordSettingsGroup(header: "Cache Policy", colors: colors) {
                    ForEach(Array(cacheLimitsMb.enumerated()), id: \.element) { idx, mb in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            settings.maxArtworkCacheMb = mb
                            Task {
                                await ArtworkCache.shared.updateDiskCacheLimit(megabytes: mb)
                            }
                        } label: {
                            HStack {
                                Text("Max Artwork Cache: \(mb) MB")
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if settings.maxArtworkCacheMb == mb {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                ReChordSettingsGroup(header: "Stream Cache", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "internaldrive",
                        title: "Cache Recently Streamed Audio",
                        subtitle: "Keep recent online tracks ready for instant replay",
                        isOn: Binding(
                            get: { settings.cacheStreamedAudio },
                            set: { settings.cacheStreamedAudio = $0 }
                        ),
                        colors: colors
                    )
                    ForEach(Array(streamCacheLimitsMb.enumerated()), id: \.element) { _, mb in
                        ReChordRowDivider(startInset: 16, colors: colors)
                        Button {
                            settings.maxStreamAudioCacheMb = mb
                            Task {
                                await StreamAudioCache.shared.updateMaxMegabytes(mb)
                                streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
                            }
                        } label: {
                            HStack {
                                Text("Max Stream Cache: \(formatLimitMb(mb))")
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if settings.maxStreamAudioCacheMb == mb {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Storage")
        .task {
            artworkCacheBytes = await ArtworkCache.shared.diskUsageBytes()
            streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    private func formatLimitMb(_ mb: Int) -> String {
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024) GB"
        }
        return "\(mb) MB"
    }
}

// MARK: - Category 9: Miscellaneous

struct MiscellaneousSettingsSubmenu: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Keep Screen On", colors: colors) {
                    ForEach(Array(KeepScreenOnMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            settings.keepScreenOnMode = mode
                        } label: {
                            HStack {
                                Text(mode.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if settings.keepScreenOnMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                ReChordSettingsGroup(header: "Queue & Gestures", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "hand.draw",
                        title: "Play Next on Swipe",
                        subtitle: "Swiping a track queues it next instead of at the end",
                        isOn: Binding(
                            get: { settings.playNextOnSwipe },
                            set: { settings.playNextOnSwipe = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "repeat.1",
                        title: "Don't Repeat Songs",
                        subtitle: "Avoid re-adding recently played tracks in auto-generated queues",
                        isOn: Binding(
                            get: { settings.dontRepeatSongs },
                            set: { settings.dontRepeatSongs = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "clock.arrow.circlepath",
                        title: "Show Queue History",
                        subtitle: "Keep previously played tracks visible above the current song",
                        isOn: Binding(
                            get: { settings.showQueueHistory },
                            set: { settings.showQueueHistory = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Player & Interface", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "info.square",
                        title: "Show Nerd Stats in Now Playing",
                        subtitle: "Display live codec, sample rate, and output route telemetry",
                        isOn: Binding(
                            get: { settings.showNerdStats },
                            set: { settings.showNerdStats = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "eye.slash",
                        title: "Hide Song Status",
                        subtitle: "Hide the \"Playing from …\" origin label in Now Playing",
                        isOn: Binding(
                            get: { settings.hideSongStatus },
                            set: { settings.hideSongStatus = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "hand.tap",
                        title: "Haptic Feedback",
                        subtitle: "Subtle tactile confirmation on transport and scrubber actions",
                        isOn: Binding(
                            get: { settings.hapticFeedback },
                            set: { settings.hapticFeedback = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("network", fallback: "Network"),
                    footer: ReChordL10n.string(
                        "secure_dns_footer",
                        fallback: "Encrypts DNS lookups over HTTPS inside ReChord without changing system settings. Local and LAN addresses stay on system DNS."
                    ),
                    colors: colors
                ) {
                    NavigationLink {
                        SecureDnsSettingsView(settings: settings)
                    } label: {
                        ReChordSettingsRow(
                            icon: "lock.shield",
                            title: ReChordL10n.string("secure_dns", fallback: "Secure DNS"),
                            subtitle: settings.secureDnsMode == .off
                                ? "DNS-over-HTTPS"
                                : (settings.secureDnsMode == .custom && !settings.secureDnsCustomUrl.isEmpty
                                    ? settings.secureDnsCustomUrl
                                    : (settings.secureDnsMode.endpointURLString ?? settings.secureDnsMode.displayName)),
                            value: settings.secureDnsMode.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Miscellaneous")
    }
}

// MARK: - Secure DNS (DNS-over-HTTPS) Settings (Upstream v1.31.0 Parity)

struct SecureDnsSettingsView: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customUrlDraft: String = ""
    @State private var validationError: String?

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("secure_dns_provider", fallback: "DNS-over-HTTPS Provider"),
                    footer: "Applies encrypted DNS resolution natively via Apple Network.framework without requiring a VPN profile.",
                    topSpacing: 16,
                    colors: colors
                ) {
                    ForEach(Array(SecureDnsMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            selectMode(mode)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.displayName)
                                        .font(.system(size: 16))
                                        .foregroundStyle(colors.onBackground)
                                    if let endpoint = mode.endpointURLString {
                                        Text(endpoint)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if settings.secureDnsMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if settings.secureDnsMode == .custom {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("secure_dns_custom_url_label", fallback: "DNS-over-HTTPS URL"),
                        footer: "Must be a valid HTTPS URL (for example, https://dns.example.com/dns-query).",
                        colors: colors
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("https://dns.example.com/dns-query", text: $customUrlDraft)
                                .font(.system(size: 15))
                                .foregroundStyle(colors.onBackground)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                #endif
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.background.opacity(0.6))
                                )

                            Button {
                                applyCustomURL()
                            } label: {
                                Text(ReChordL10n.string("apply", fallback: "Apply"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.onPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(colors.primary)
                                    )
                            }
                            .buttonStyle(.plain)

                            if let validationError {
                                Text(validationError)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(ReChordPalette.accentRed)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("secure_dns", fallback: "Secure DNS"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            customUrlDraft = settings.secureDnsCustomUrl
        }
    }

    private func selectMode(_ mode: SecureDnsMode) {
        validationError = nil
        settings.secureDnsMode = mode
        if mode != .custom {
            SecureDnsManager.shared.apply(mode: mode, customUrl: settings.secureDnsCustomUrl)
        } else if let normalized = SecureDnsConfig.normalizeCustomURL(customUrlDraft) {
            settings.secureDnsCustomUrl = normalized.absoluteString
            SecureDnsManager.shared.apply(mode: .custom, customUrl: normalized.absoluteString)
        }
    }

    private func applyCustomURL() {
        guard let normalized = SecureDnsConfig.normalizeCustomURL(customUrlDraft) else {
            validationError = ReChordL10n.string(
                "secure_dns_custom_url_invalid",
                fallback: "Enter a valid https:// URL without credentials"
            )
            return
        }
        validationError = nil
        customUrlDraft = normalized.absoluteString
        settings.secureDnsCustomUrl = normalized.absoluteString
        settings.secureDnsMode = .custom
        SecureDnsManager.shared.apply(mode: .custom, customUrl: normalized.absoluteString)
    }
}

// MARK: - Category 10: Diagnostics

struct DiagnosticsSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var copied = false

    private var diagnosticText: String {
        let fmt = player.activeFormat
        let score = player.fidelityAssessment
        return """
        \(ReChordVersion.displayLabel) (iOS)
        App Mode: \(player.settings.appMode.displayName)
        Skin: \(player.settings.nowPlayingSkin.displayName) · Theme: \(player.settings.preferredTheme.displayName)
        Active Track: \(player.currentSong?.title ?? "None") — \(player.currentSong?.artist ?? "—")
        Audio Route: \(fmt.outputPortName) (\(fmt.routeKind.displayName))
        Format: \(fmt.codecName ?? "—") · Source \(fmt.sourceSampleRateHz ?? 0) Hz / \(fmt.sourceBitDepth ?? 0)-bit → Output \(fmt.outputSampleRateHz ?? 0) Hz
        Fidelity Score: \(score.score)/100 (\(score.outputLabel))
        Pure Path: \(player.isEffectivePurePathActive ? (player.isAutoUsbPurePathActive ? "Auto (USB DAC)" : "On") : "Off") · Direct Output: \(player.isDirectOutputGraphActive ? "Yes" : "No") · EQ: \(player.activeEqualizerStatusLabel)
        Video Track Available: \(player.hasActiveVideoTrack ? "Yes" : "No")
        Last Error: \(player.lastError ?? "None")
        """
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Live Telemetry", colors: colors) {
                    ReChordSettingsRow(
                        icon: "waveform.path.ecg",
                        title: "Fidelity Score",
                        subtitle: player.fidelityAssessment.outputLabel,
                        value: "\(player.fidelityAssessment.score)/100",
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "hifispeaker",
                        title: "Active Output Route",
                        value: player.activeFormat.outputPortName,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "cpu",
                        title: "On-Device MetricKit",
                        subtitle: "Zero external telemetry · local hitch & crash logs only",
                        badge: "Active",
                        colors: colors
                    )
                    if let err = player.lastError {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsRow(
                            icon: "exclamationmark.triangle",
                            title: "Last Playback Message",
                            subtitle: err,
                            colors: colors
                        )
                    }
                }

                ReChordSettingsGroup(header: "Export Report", colors: colors) {
                    Button {
                        copyPlaybackDiagnosticLog(player: player)
                        copied = true
                    } label: {
                        ReChordSettingsRow(
                            icon: copied ? "checkmark.circle" : "doc.on.clipboard",
                            title: copied ? "Copied Diagnostic Snapshot" : "Copy Diagnostic Log",
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    ShareLink(item: diagnosticText) {
                        ReChordSettingsRow(
                            icon: "square.and.arrow.up",
                            title: "Share Diagnostic Report",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Diagnostics")
    }
}

// MARK: - Category 11: Language

struct LanguageSettingsSubmenu: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var locales: [(code: String, label: String)] {
        [
            ("system", ReChordL10n.string("system_default", fallback: "System Default")),
            ("en", "English"),
            ("de", "Deutsch"),
            ("es", "Español"),
            ("fr", "Français"),
            ("he", "עברית"),
            ("hi", "हिन्दी"),
            ("id", "Bahasa Indonesia"),
            ("it", "Italiano"),
            ("ja", "日本語"),
            ("ko", "한국어"),
            ("pl", "Polski"),
            ("pt", "Português"),
            ("ru", "Русский"),
            ("th", "ไทย"),
            ("tr", "Türkçe"),
            ("vi", "Tiếng Việt"),
            ("zh-Hans", "简体中文"),
            ("zh-Hant", "繁體中文"),
            ("zh-HK", "繁體中文（香港）"),
            ("zh-TW", "繁體中文（台灣）"),
        ]
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                #if os(iOS)
                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("ios_per_app_language", fallback: "iOS App Language"),
                        footer: ReChordL10n.string(
                            "ios_per_app_language_footer",
                            fallback: "iOS applies app interface localization via Settings › ReChord › Language."
                        ),
                        colors: colors
                    ) {
                        Link(destination: settingsURL) {
                            ReChordSettingsRow(
                                icon: "gear",
                                title: ReChordL10n.string("open_ios_language_settings", fallback: "Open iOS Language Settings"),
                                showChevron: true,
                                colors: colors
                            )
                        }
                    }
                }
                #endif

                ReChordSettingsGroup(
                    header: ReChordL10n.string("preferred_content_language", fallback: "Preferred Content & Lyrics Language"),
                    footer: ReChordL10n.string(
                        "preferred_content_language_footer",
                        fallback: "Sets your preferred language for music metadata and lyrics. Change the app interface language in iOS Settings above."
                    ),
                    colors: colors
                ) {
                    ForEach(Array(locales.enumerated()), id: \.element.code) { idx, item in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            settings.appLanguageCode = item.code
                        } label: {
                            HStack {
                                Text(item.label)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if settings.appLanguageCode == item.code {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("language", fallback: "Language"))
    }
}

// MARK: - Generic Monochrome Choice Picker

struct StringChoicePickerView: View {
    let title: String
    let options: [String]
    @Binding var selection: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(colors: colors) {
                ForEach(Array(options.enumerated()), id: \.element) { idx, opt in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = opt
                    } label: {
                        HStack {
                            Text(opt)
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            if selection == opt {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.primary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
    }
}
