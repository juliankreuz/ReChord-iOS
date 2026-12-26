// Settings — Streaming audio quality & Downloads category submenus.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Streaming Audio Quality Picker (On Wi-Fi / On Mobile Data)

struct AudioQualityPickerView: View {
    let title: String
    var isCellular: Bool = false
    var hapticsEnabled: Bool = true
    @Binding var selection: StreamingAudioQuality
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var footerText: String {
        if isCellular {
            return ReChordL10n.string(
                "mobile_audio_quality_footer",
                fallback: "Applies when streaming on mobile data. Lower quality saves data and reduces buffering on weak connections."
            )
        }
        return ReChordL10n.string(
            "wifi_audio_quality_footer",
            fallback: "Applies when streaming over Wi-Fi. Downloaded and local lossless files always play at their original resolution."
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: title,
                footer: footerText,
                colors: colors
            ) {
                ForEach(Array(StreamingAudioQuality.bestFirst.enumerated()), id: \.element.id) { idx, option in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = option
                        #if os(iOS)
                        if hapticsEnabled {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        #endif
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.displayName)
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(colors.onBackground)
                                Text("\(option.detail) · \(option.hourlyEstimate)")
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
                            ),
                            hapticsEnabled: player.settings.hapticFeedback
                        )
                    } label: {
                        let perTrackSuffix = ReChordL10n.string(
                            "download_quality_per_track_suffix",
                            fallback: "per track, whatever the connection"
                        )
                        ReChordSettingsRow(
                            icon: "music.note",
                            title: ReChordL10n.string("download_quality", fallback: "Download quality"),
                            subtitle: "\(player.settings.downloadQuality.perTrackEstimate) \(perTrackSuffix)",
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
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("downloads", fallback: "Downloads"))
    }
}

// MARK: - Download Quality Picker (Android SettingsChoicePages.kt parity)

struct DownloadQualityPickerView: View {
    @Binding var selection: DownloadQuality
    var hapticsEnabled: Bool = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let perTrackLabel = ReChordL10n.string("per_track_suffix", fallback: "per track")
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("download_quality", fallback: "Download quality"),
                footer: ReChordL10n.string(
                    "download_quality_dialog_subtitle",
                    fallback: "For files kept on this device"
                ),
                colors: colors
            ) {
                ForEach(Array(DownloadQuality.bestFirst.enumerated()), id: \.element.id) { idx, option in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = option
                        #if os(iOS)
                        if hapticsEnabled {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        #endif
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.displayName)
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(colors.onBackground)
                                Text("\(option.detail) · \(option.perTrackEstimate) \(perTrackLabel)")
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

struct DownloadSaveModePickerView: View {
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
                        .foregroundStyle(ReChordPalette.accentRed)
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
