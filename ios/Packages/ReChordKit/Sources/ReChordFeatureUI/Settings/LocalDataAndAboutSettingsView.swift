// Settings — Local Music and Backup & Restore category submenus.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Category 6: Local Music (Android SettingsLocalMusicSection Parity)

struct LocalMusicSettingsSubmenu: View {
    let library: LocalLibraryStore?
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var folderPickerRequest: LocalFolderPickerRequest?
    @State private var showClearIndexConfirm = false
    @State private var minDurationSlider: Double = 0
    @State private var isEditingMinDurationSlider = false
    @State private var didSyncMinDurationSlider = false

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("local_music", fallback: "Local Music"),
                    colors: colors
                ) {
                    if let library {
                        Button {
                            folderPickerRequest = LocalFolderPickerRequest(initialMode: nil)
                        } label: {
                            ReChordSettingsRow(
                                icon: "folder",
                                title: ReChordL10n.string("local_music_folder", fallback: "Local music folder"),
                                subtitle: LocalFolderSummary.describe(library: library),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        ReChordRowDivider(colors: colors)
                    }

                    // Local Music layout (Menu / Tabs)
                    VStack(spacing: 0) {
                        ReChordSettingsRow(
                            icon: "slider.horizontal.3",
                            title: ReChordL10n.string("local_music_layout", fallback: "Local Music layout"),
                            subtitle: ReChordL10n.string(
                                "local_music_layout_subtitle",
                                fallback: "Choose between the category menu grid or classic horizontal tabs"
                            ),
                            colors: colors
                        )
                        monochromeSegmentedControl(
                            options: LocalMusicLayout.allCases.map {
                                ReChordL10n.string($0.localizationKey, fallback: $0.displayName)
                            },
                            selectedIndex: LocalMusicLayout.allCases.firstIndex(of: settings.localMusicLayout) ?? 0,
                            colors: colors
                        ) { idx in
                            withAnimation(.snappy(duration: 0.2)) {
                                settings.localMusicLayout = LocalMusicLayout.allCases[idx]
                            }
                        }
                    }

                    ReChordRowDivider(colors: colors)

                    // Library scroll style (A–Z / Scroll bar)
                    VStack(spacing: 0) {
                        ReChordSettingsRow(
                            icon: "list.bullet.indent",
                            title: ReChordL10n.string("library_scroll_style_title", fallback: "Library fast scroll"),
                            subtitle: ReChordL10n.string(
                                "library_scroll_style_subtitle",
                                fallback: "Choose between the A–Z letter index or a continuous scroll bar"
                            ),
                            colors: colors
                        )
                        monochromeSegmentedControl(
                            options: LibraryScrollStyle.allCases.map { $0.displayName },
                            selectedIndex: LibraryScrollStyle.allCases.firstIndex(of: settings.libraryScrollStyle) ?? 0,
                            colors: colors
                        ) { idx in
                            withAnimation(.snappy(duration: 0.2)) {
                                settings.libraryScrollStyle = LibraryScrollStyle.allCases[idx]
                            }
                        }
                    }

                    ReChordRowDivider(colors: colors)

                    // Ignore leading articles (Off / The / The, A, An)
                    VStack(spacing: 0) {
                        ReChordSettingsRow(
                            icon: "textformat.abc",
                            title: ReChordL10n.string(
                                "local_ignore_articles_title",
                                fallback: "Ignore leading articles"
                            ),
                            subtitle: ReChordL10n.string(
                                "local_ignore_articles_subtitle",
                                fallback: "How \"The\", \"A\", and \"An\" are handled when sorting Local Music"
                            ),
                            colors: colors
                        )
                        monochromeSegmentedControl(
                            options: LocalIgnoreArticlesMode.allCases.map {
                                ReChordL10n.string($0.localizationKey, fallback: $0.displayName)
                            },
                            selectedIndex: LocalIgnoreArticlesMode.allCases.firstIndex(of: settings.localIgnoreArticles) ?? 0,
                            colors: colors
                        ) { idx in
                            withAnimation(.snappy(duration: 0.2)) {
                                settings.localIgnoreArticles = LocalIgnoreArticlesMode.allCases[idx]
                            }
                        }
                    }

                    ReChordRowDivider(colors: colors)

                    // Filter non-music audio + Ignore short audio stepped slider (0...120 s)
                    ReChordSettingsToggleRow(
                        icon: "line.3.horizontal.decrease.circle",
                        title: ReChordL10n.string("filter_non_music_audio", fallback: "Filter non-music audio"),
                        subtitle: ReChordL10n.string(
                            "filter_non_music_audio_subtitle",
                            fallback: "Hide voice memos, ringtones, and short recordings"
                        ),
                        isOn: Binding(
                            get: { settings.filterNonMusicAudio },
                            set: { newValue in
                                settings.filterNonMusicAudio = newValue
                                if let library, library.isConfigured {
                                    library.refresh(minDurationSeconds: settings.effectiveLocalMinDurationSeconds)
                                }
                            }
                        ),
                        colors: colors
                    )

                    if settings.filterNonMusicAudio {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 12) {
                                Image(systemName: "clock")
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .frame(width: 20, height: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ReChordL10n.string("local_min_duration_title", fallback: "Ignore short audio"))
                                        .font(.system(size: 15))
                                        .foregroundStyle(colors.onBackground)
                                    Text(minDurationLabel(Int(minDurationSlider.rounded())))
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                Spacer(minLength: 8)
                                Text(
                                    Int(minDurationSlider.rounded()) == 0
                                        ? ReChordL10n.string("local_min_duration_off", fallback: "Off")
                                        : "\(Int(minDurationSlider.rounded()))s"
                                )
                                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                .foregroundStyle(colors.onBackground)
                            }

                            Slider(value: $minDurationSlider, in: 0...120, step: 5) {
                                Text(ReChordL10n.string("local_min_duration_title", fallback: "Ignore short audio"))
                            } onEditingChanged: { editing in
                                isEditingMinDurationSlider = editing
                                if !editing {
                                    commitMinDurationSlider()
                                }
                            }
                            .onChange(of: minDurationSlider) { _, _ in
                                if didSyncMinDurationSlider && !isEditingMinDurationSlider {
                                    commitMinDurationSlider()
                                }
                            }
                            .tint(colors.primary)
                        }
                        .padding(.leading, 52)
                        .padding(.trailing, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                    }

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: ReChordL10n.string("auto_scan_on_launch", fallback: "Auto-scan on launch"),
                        subtitle: ReChordL10n.string(
                            "auto_scan_on_launch_subtitle",
                            fallback: "Detect newly added files in ReChord folders automatically"
                        ),
                        isOn: Binding(
                            get: { settings.autoScanLocalOnLaunch },
                            set: { settings.autoScanLocalOnLaunch = $0 }
                        ),
                        colors: colors
                    )

                    if let library, library.isConfigured {
                        ReChordRowDivider(colors: colors)

                        Button {
                            library.forceFullRescan(minDurationSeconds: settings.effectiveLocalMinDurationSeconds)
                        } label: {
                            ReChordSettingsRow(
                                icon: "arrow.clockwise",
                                title: ReChordL10n.string("local_full_rescan", fallback: "Full rescan"),
                                subtitle: library.isScanning
                                    ? ReChordL10n.string("local_scan_running", fallback: "Updating music library…")
                                    : ReChordL10n.string("local_refresh_index", fallback: "Refresh music library"),
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(library.isScanning)

                        ReChordRowDivider(colors: colors)

                        if !library.hiddenSongKeys.isEmpty {
                            Button {
                                library.restoreHiddenSongs()
                            } label: {
                                ReChordSettingsRow(
                                    icon: "arrow.uturn.backward.circle",
                                    title: ReChordL10n.string("restore_hidden_songs", fallback: "Restore hidden tracks"),
                                    subtitle: "\(library.hiddenSongKeys.count)",
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)

                            ReChordRowDivider(colors: colors)
                        }

                        Button {
                            showClearIndexConfirm = true
                        } label: {
                            ReChordSettingsRow(
                                icon: "trash",
                                title: ReChordL10n.string("local_clear_library", fallback: "Clear library"),
                                subtitle: ReChordL10n.string(
                                    "local_clear_library_confirm_message",
                                    fallback: "This only clears ReChord's local index and cached thumbnails. Your audio files will not be deleted."
                                ),
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("local_music", fallback: "Local Music"))
        .onAppear {
            minDurationSlider = Double(min(120, max(0, settings.localMinDurationSeconds)))
            didSyncMinDurationSlider = true
        }
        .sheet(item: $folderPickerRequest) { request in
            if let library {
                LocalFolderPickerSheet(
                    library: library,
                    minDurationSeconds: settings.effectiveLocalMinDurationSeconds,
                    initialModeOverride: request.initialMode
                )
                .presentationDetents([.medium, .large])
            }
        }
        .alert(
            ReChordL10n.string("local_clear_library_confirm_title", fallback: "Clear local music library?"),
            isPresented: $showClearIndexConfirm
        ) {
            Button(
                ReChordL10n.string("local_clear_library", fallback: "Clear library"),
                role: .destructive
            ) {
                library?.clearIndex()
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(ReChordL10n.string(
                "local_clear_library_confirm_message",
                fallback: "This only clears ReChord's local index and cached thumbnails. Your audio files will not be deleted."
            ))
        }
    }

    private func commitMinDurationSlider() {
        let sec = Int(minDurationSlider.rounded())
        guard sec != settings.localMinDurationSeconds else { return }
        settings.localMinDurationSeconds = sec
        if let library, library.isConfigured {
            library.refresh(minDurationSeconds: settings.effectiveLocalMinDurationSeconds)
        }
    }

    private func minDurationLabel(_ seconds: Int) -> String {
        if seconds == 0 {
            return ReChordL10n.string("local_min_duration_off", fallback: "Off")
        }
        return ReChordL10n.format(
            "local_min_duration_seconds",
            fallback: "Shorter than %1$llds",
            Int64(seconds)
        )
    }

    private func monochromeSegmentedControl(
        options: [String],
        selectedIndex: Int,
        colors: ReChordColors,
        onSelect: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { idx, label in
                let selected = idx == selectedIndex
                Button {
                    onSelect(idx)
                } label: {
                    Text(label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            Capsule().fill(selected ? colors.primary : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(colors.onBackground.opacity(0.06))
                .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
        )
        .padding(.leading, 56)
        .padding(.trailing, 16)
        .padding(.bottom, 14)
    }
}

// MARK: - Category 8: Backup and Restore (Android SettingsYourDataSection Parity)

struct YourDataSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    let stats: ListeningStatsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var exportDocument: ReChordBackupDocument?
    @State private var showExporter = false
    @State private var showPreImportAlert = false
    @State private var showImporter = false
    @State private var pendingImportFile: ReChordBackupFile?
    @State private var showRestoreConfirm = false
    @State private var statusMessage: String?
    @State private var showResetSheet = false
    @State private var resetIncludeLocalHistory = false

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("replay", fallback: "Replay"),
                    colors: colors
                ) {
                    NavigationLink {
                        ReplayStatsView(
                            stats: stats,
                            holderName: online.isSignedInToYouTube ? online.activeAccountDisplayName : nil
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "chart.bar",
                            title: ReChordL10n.string("replay", fallback: "Replay"),
                            subtitle: ReChordL10n.string("replay_subtitle", fallback: "View your top songs, artists, and monthly recaps"),
                            value: "\(stats.summary.totalPlays)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        ListeningHistoryView(player: player, online: online, stats: stats)
                    } label: {
                        ReChordSettingsRow(
                            icon: "clock.arrow.circlepath",
                            title: ReChordL10n.string("listening_history", fallback: "Listening history"),
                            value: "\(stats.recentPlays.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "guitars",
                        title: ReChordL10n.string("work_out_genres", fallback: "Work out genres"),
                        subtitle: ReChordL10n.string(
                            "work_out_genres_subtitle",
                            fallback: "Analyze your listening history to group tracks by genre in Replay"
                        ),
                        isOn: Binding(
                            get: { player.settings.replayGenresEnabled },
                            set: { player.settings.replayGenresEnabled = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("your_data", fallback: "Backup and Restore"),
                    footer: ReChordL10n.string(
                        "backup_restore_footer",
                        fallback: "Exports all preferences (excluding Keychain secrets) and Replay history in ReChord Backup v1 JSON format via Files or iCloud Drive."
                    ),
                    colors: colors
                ) {
                    Button {
                        let snapshot = ReChordBackupCodec.exportSnapshot(settings: player.settings, stats: stats)
                        if let data = try? ReChordBackupCodec.encode(snapshot) {
                            exportDocument = ReChordBackupDocument(data: data)
                            showExporter = true
                        }
                    } label: {
                        ReChordSettingsRow(
                            icon: "square.and.arrow.up",
                            title: ReChordL10n.string("export_backup", fallback: "Export backup"),
                            subtitle: ReChordL10n.string(
                                "export_backup_subtitle",
                                fallback: "Save settings and Replay stats to Files or iCloud Drive"
                            ),
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    Button {
                        showPreImportAlert = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "square.and.arrow.down",
                            title: ReChordL10n.string("import_backup", fallback: "Import backup"),
                            subtitle: ReChordL10n.string(
                                "import_backup_subtitle",
                                fallback: "Restore a ReChord v1 backup from Files or iCloud Drive"
                            ),
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    if let statusMessage {
                        ReChordRowDivider(colors: colors)
                        HStack(spacing: 12) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(statusMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("reset", fallback: "Reset"),
                    colors: colors
                ) {
                    Button {
                        resetIncludeLocalHistory = false
                        showResetSheet = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "trash",
                            title: ReChordL10n.string("reset_listening_stats", fallback: "Reset listening stats"),
                            subtitle: ReChordL10n.string(
                                "reset_listening_stats_subtitle",
                                fallback: "Clear Replay totals with an option to clear local history"
                            ),
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("your_data", fallback: "Backup and Restore"))
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: ReChordBackupCodec.suggestedFilename()
        ) { result in
            switch result {
            case .success(let url):
                statusMessage = "Exported backup to \(url.lastPathComponent)."
            case .failure(let error):
                statusMessage = "Export failed: \(error.localizedDescription)"
            }
        }
        .alert(
            ReChordL10n.string("import_backup_title", fallback: "Import a backup?"),
            isPresented: $showPreImportAlert
        ) {
            Button(ReChordL10n.string("choose_file", fallback: "Choose file")) {
                showImporter = true
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(ReChordL10n.string(
                "import_backup_warning",
                fallback: "This replaces this device's settings and listening history with the contents of the file. Export the current data first if you want to keep it."
            ))
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            statusMessage = ReChordL10n.string("reading_backup", fallback: "Reading backup file…")
            Task {
                let outcome: Result<ReChordBackupFile, Error> = await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let maxBackupBytes = 32 * 1024 * 1024
                        if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                           fileSize > maxBackupBytes {
                            throw BackupError.invalidFormat
                        }
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        let data = try handle.read(upToCount: maxBackupBytes + 1) ?? Data()
                        guard !data.isEmpty, data.count <= maxBackupBytes else {
                            throw BackupError.invalidFormat
                        }
                        let decoded = try ReChordBackupCodec.decode(data)
                        return .success(decoded)
                    } catch {
                        return .failure(error)
                    }
                }.value

                switch outcome {
                case .success(let decoded):
                    pendingImportFile = decoded
                    showRestoreConfirm = true
                    statusMessage = nil
                case .failure(let error):
                    statusMessage = "Import rejected: \(error.localizedDescription)"
                }
            }
        }
        .confirmationDialog(
            ReChordL10n.string("restore_backup_title", fallback: "Restore ReChord backup?"),
            isPresented: $showRestoreConfirm,
            titleVisibility: .visible,
            presenting: pendingImportFile
        ) { file in
            Button(ReChordL10n.string("restore_merge_history", fallback: "Merge listening history & restore settings")) {
                applyBackup(file, mode: .merge)
            }
            Button(ReChordL10n.string("restore_replace_history", fallback: "Replace listening history & restore settings"), role: .destructive) {
                applyBackup(file, mode: .replace)
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                pendingImportFile = nil
            }
        } message: { file in
            Text("Backup from \(file.versionName) (\(file.exportedAt)) contains \(file.settings.count) settings and \(file.listening.count) Replay month(s).")
        }
        .sheet(isPresented: $showResetSheet) {
            ResetListeningStatsSheet(
                includeLocalHistory: $resetIncludeLocalHistory,
                colors: colors
            ) {
                if resetIncludeLocalHistory {
                    stats.clearAll()
                } else {
                    stats.replaceAll(with: [])
                }
                showResetSheet = false
            }
            .presentationDetents([.height(300), .medium])
            .presentationDragIndicator(.visible)
        }
    }

    @MainActor
    private func applyBackup(_ file: ReChordBackupFile, mode: BackupListeningRestoreMode) {
        let summary = ReChordBackupCodec.apply(file, to: player.settings, stats: stats, listeningMode: mode)
        pendingImportFile = nil
        player.syncDspSettings()
        let cacheLimitMb = player.settings.maxArtworkCacheMb
        let streamLimitMb = player.settings.maxStreamAudioCacheMb
        let streamUnlimited = player.settings.streamAudioCacheUnlimited
        let dnsMode = player.settings.secureDnsMode
        let dnsCustomUrl = player.settings.secureDnsCustomUrl
        Task {
            await ArtworkCache.shared.updateDiskCacheLimit(megabytes: cacheLimitMb)
            if streamUnlimited {
                await StreamAudioCache.shared.updateMaxBytes(Int64.max / 2)
            } else {
                await StreamAudioCache.shared.updateMaxMegabytes(streamLimitMb)
            }
            _ = await SecureDnsManager.shared.applyAsync(mode: dnsMode, customUrl: dnsCustomUrl)
        }
        let actionVerb = mode == .merge ? "merged" : "replaced"
        statusMessage = "Restored \(summary.settingsCount) settings & \(actionVerb) \(summary.months) Replay month(s)."
    }
}

private struct ResetListeningStatsSheet: View {
    @Binding var includeLocalHistory: Bool
    let colors: ReChordColors
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(ReChordL10n.string(
                    "reset_listening_stats_warning",
                    fallback: "This permanently clears all ReChord Replay listening stats and taste history stored on this device. Your songs, playlists, and settings stay untouched."
                ))
                .font(.system(size: 14.5))
                .foregroundStyle(colors.onSurfaceVariant)

                Toggle(isOn: $includeLocalHistory) {
                    Text(ReChordL10n.string(
                        "reset_listening_stats_include_local",
                        fallback: "Also reset Local Music play history"
                    ))
                    .font(.system(size: 15.5, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                }
                .tint(colors.isDark ? Color(white: 0.45) : .black)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button(role: .destructive) {
                    onConfirm()
                } label: {
                    Text(ReChordL10n.string("reset_listening_stats", fallback: "Reset listening stats"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(ReChordPalette.accentRed, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("reset_listening_stats", fallback: "Reset listening stats"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) { dismiss() }
                }
            }
        }
    }
}

