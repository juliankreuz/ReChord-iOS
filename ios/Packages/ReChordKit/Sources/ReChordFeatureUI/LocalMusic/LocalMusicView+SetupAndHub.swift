// LocalMusicView — Top-bar context menu, setup empty state, live scan banner & Walkman Adaptive Hub.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension LocalMusicView {
    // MARK: - Top-Bar Context Menu (Android FrostedFolderMenu Parity)

    var localMusicContextMenu: some View {
        let isHub = player.settings.localMusicLayout == .hub
        let activeTabViewMode = player.settings.localViewMode(for: selectedTab)
        let isGrid = activeTabViewMode == .grid
        let canToggleHiRes = !isHub && selectedTab != .hiRes && selectedTab != .playlists

        return Menu {
            // View section (Android FrostedFolderMenu order)
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    player.settings.localMusicLayout = isHub ? .tabs : .hub
                }
            } label: {
                Label(
                    isHub
                        ? ReChordL10n.string("local_switch_to_tabs", fallback: "Switch to Tabs")
                        : ReChordL10n.string("local_switch_to_hub", fallback: "Switch to Menu"),
                    systemImage: isHub ? "list.bullet" : "square.grid.2x2"
                )
            }

            if !isHub && selectedTab.supportsGridView {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.setLocalViewMode(activeTabViewMode.toggled, for: selectedTab)
                    }
                } label: {
                    Label(
                        isGrid
                            ? ReChordL10n.string("switch_to_list_view", fallback: "Switch to list view")
                            : ReChordL10n.string("switch_to_grid_view", fallback: "Switch to grid view"),
                        systemImage: isGrid ? "list.bullet" : "square.grid.2x2"
                    )
                }
            }

            if canToggleHiRes {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localHiResOnly.toggle()
                    }
                } label: {
                    if player.settings.localHiResOnly {
                        Label(
                            ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"),
                            systemImage: "checkmark"
                        )
                    } else {
                        Text(ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"))
                    }
                }
            }

            Divider()

            // Actions section (Android FrostedFolderMenu exact order)
            Button {
                showCustomizeSheet = true
            } label: {
                Label(
                    ReChordL10n.string("local_customize_categories", fallback: "Customize categories"),
                    systemImage: "slider.horizontal.3"
                )
            }

            if library.isConfigured {
                Button {
                    library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                } label: {
                    Label(
                        ReChordL10n.string("local_refresh_index", fallback: "Refresh music library"),
                        systemImage: "arrow.clockwise"
                    )
                }
                .disabled(library.isScanning)

                Button {
                    library.forceFullRescan(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                } label: {
                    Label(
                        ReChordL10n.string("local_full_rescan", fallback: "Full rescan"),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(library.isScanning)
            }

            Button {
                openFolderPicker()
            } label: {
                Label(
                    ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                    systemImage: "folder"
                )
            }

            if library.isConfigured {
                Button(role: .destructive) {
                    showClearLibraryConfirm = true
                } label: {
                    Label(
                        ReChordL10n.string("local_clear_library", fallback: "Clear library"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(colors.onBackground)
        }
        .accessibilityLabel(ReChordL10n.string("local_more_actions", fallback: "More actions"))
    }

    // MARK: - 1. Setup / Empty State (Android LocalMusicSetupView Parity)

    var setupEmptyView: some View {
        let compactLandscape = containerWidth >= 520
        return ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: compactLandscape ? 24 : 56)

                VStack(spacing: 0) {
                    ZStack {
                        Circle()
                            .fill(colors.onBackground.opacity(0.09))
                            .frame(width: compactLandscape ? 64 : 80, height: compactLandscape ? 64 : 80)
                            .rechordGlassCircle()
                            .overlay(Circle().stroke(colors.onBackground.opacity(0.14), lineWidth: 1))

                        Image(systemName: "magnifyingglass")
                            .font(.system(size: compactLandscape ? 28 : 34, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                    }

                    Text(ReChordL10n.string("local_setup_title", fallback: "Scan your local music"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .multilineTextAlignment(.center)
                        .padding(.top, compactLandscape ? 12 : 18)

                    Text(ReChordL10n.string(
                        "local_setup_subtitle",
                        fallback: "Choose whether to scan all audio folders on this device or pick specific folders."
                    ))
                    .font(.system(size: 14.5))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)

                    VStack(spacing: 10) {
                        Button {
                            library.startScanAll(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(ReChordL10n.string("local_search_all_folders", fallback: "Search all folders"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .background(colors.primary, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            openFolderPicker(initialMode: .specificFolders)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.system(size: 16, weight: .medium))
                                Text(ReChordL10n.string(
                                    "local_search_specific_folders",
                                    fallback: "Search specific folders"
                                ))
                                .font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                            }
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .background(colors.onBackground.opacity(0.10), in: Capsule())
                            .overlay(Capsule().stroke(colors.onBackground.opacity(0.16), lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, compactLandscape ? 16 : 24)
                }
                .frame(maxWidth: compactLandscape ? 520 : 360)

                Spacer(minLength: 48)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
        }
    }

    var scanningEmptyView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(colors.primary)
            Text(scanStatusText)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .multilineTextAlignment(.center)
            Button {
                library.cancelScan()
            } label: {
                Text(ReChordL10n.string("local_scan_cancel", fallback: "Cancel"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var configuredEmptyView: some View {
        let compactLandscape = containerWidth >= 520
        return ScrollView {
            VStack(spacing: 0) {
                scanProgressBanner

                Spacer(minLength: compactLandscape ? 24 : 56)

                VStack(spacing: 0) {
                    ZStack {
                        Circle()
                            .fill(colors.onBackground.opacity(0.09))
                            .frame(width: compactLandscape ? 64 : 80, height: compactLandscape ? 64 : 80)
                            .rechordGlassCircle()
                            .overlay(Circle().stroke(colors.onBackground.opacity(0.14), lineWidth: 1))

                        Image(systemName: "folder")
                            .font(.system(size: compactLandscape ? 26 : 32, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                    }

                    Spacer().frame(height: compactLandscape ? 16 : 24)

                    Text(ReChordL10n.string("no_local_audio_found", fallback: "No audio files found on this device"))
                        .font(.system(size: compactLandscape ? 19 : 21, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .multilineTextAlignment(.center)

                    Spacer().frame(height: 8)

                    Text(LocalFolderSummary.describe(library: library))
                        .font(.system(size: 14.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)

                    Spacer().frame(height: compactLandscape ? 20 : 28)

                    Button {
                        openFolderPicker()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.system(size: 15, weight: .semibold))
                            Text(ReChordL10n.string("local_manage_folders", fallback: "Manage folders"))
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(Capsule().fill(colors.primary))
                    }
                    .buttonStyle(.plain)

                    Spacer().frame(height: 10)

                    Button {
                        library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .medium))
                            Text(ReChordL10n.string("local_refresh_index", fallback: "Refresh music library"))
                                .font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(Capsule().fill(colors.onBackground.opacity(0.06)))
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, 28)

                Spacer(minLength: compactLandscape ? 24 : 56)
            }
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
        }
    }

    var scanStatusText: String {
        if library.scanTotalCount > 0 {
            let processed = max(1, min(library.scanProcessedCount, library.scanTotalCount))
            return ReChordL10n.format(
                "local_scan_adding_progress",
                fallback: "Adding music %1$lld out of %2$lld",
                Int64(processed),
                Int64(library.scanTotalCount)
            )
        }
        return ReChordL10n.string("local_scan_running", fallback: "Updating music library…")
    }

    // MARK: - Live Scan Progress Strip (Android LocalScanProgressBanner Parity)

    @ViewBuilder
    var scanProgressBanner: some View {
        if library.isScanning {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(colors.primary)
                    Text(scanStatusText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        library.cancelScan()
                    } label: {
                        Text(ReChordL10n.string("local_scan_cancel", fallback: "Cancel"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                }

                if library.scanTotalCount > 0 {
                    ProgressView(
                        value: Double(min(library.scanProcessedCount, library.scanTotalCount)),
                        total: Double(max(1, library.scanTotalCount))
                    )
                    .tint(colors.primary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
        } else if !library.expiredFolderIds.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ReChordPalette.accentRed)
                Text(ReChordL10n.string(
                    "local_folder_permission_expired",
                    fallback: "Folder access expired — re-select folder"
                ))
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(colors.onBackground)
                .lineLimit(2)
                Spacer()
                Button {
                    openFolderPicker()
                } label: {
                    Text(ReChordL10n.string("local_manage_folders", fallback: "Manage folders"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    // MARK: - 2. Walkman Adaptive Hub Layout (Android LocalMusicHub.kt Parity)

    var hubLayout: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 12),
            count: hubColumnCount
        )
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id("local-hub-top")

                    scanProgressBanner

                    LocalMusicRootHeader(
                        songs: allSongs,
                        colors: colors,
                        onPlay: {
                            player.playCollection(allSongs, startIndex: 0, shuffle: false)
                        },
                        onShuffle: {
                            player.playCollection(allSongs, startIndex: 0, shuffle: true)
                        }
                    )

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visibleCategories) { category in
                        walkmanHubTile(category)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                if !recentlyAddedSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(ReChordL10n.string("local_recently_added", fallback: "Recently Added"))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Button {
                                activeHubCategory = .recentlyAdded
                            } label: {
                                Text(ReChordL10n.string("show_all", fallback: "Show all"))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 24)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(Array(recentlyAddedSongs.prefix(14).enumerated()), id: \.offset) { idx, song in
                                    Button {
                                        player.playCollection(recentlyAddedSongs, startIndex: idx)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            SongArtworkView(song: song, size: 140, cornerRadius: 10)
                                            Text(song.title)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(colors.onBackground)
                                                .lineLimit(1)
                                            Text(song.artist)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(colors.onSurfaceVariant)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 140, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        SongActionsMenuItems(
                                            song: song,
                                            player: player,
                                            online: online,
                                            onUploadToWebDAV: trackActions.onUploadToWebDAV.map { handler in { handler(song) } },
                                            onEditTags: AudioTagEditor.canEditTags(for: song) ? { trackActions.onEditTags(song) } : nil,
                                            onChangeArtwork: AudioTagEditor.canEditTags(for: song) ? { trackActions.onChangeArtwork(song) } : nil,
                                            onSaveLyrics: song.localURL != nil ? { trackActions.onSaveLyrics(song) } : nil,
                                            onRemoveFromLibrary: song.localURL != nil ? { trackActions.onRemoveFromLibrary(song) } : nil,
                                            onDeleteFromDevice: (song.localURL != nil && !song.isCueSplitTrack) ? { trackActions.onDeleteFromDevice(song) } : nil,
                                            onOpenFolder: song.localURL != nil ? { trackActions.onOpenFolder(song) } : nil,
                                            onOpenSongInfo: { trackActions.onOpenSongInfo(song) }
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .refreshable {
            library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
        }
        .onChange(of: scrollToTopToken) { _, _ in
            if effectiveReduceMotion {
                proxy.scrollTo("local-hub-top", anchor: .top)
            } else {
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("local-hub-top", anchor: .top)
                }
            }
        }
        }
    }

    func walkmanHubTile(_ category: LocalMusicCategory) -> some View {
        let isHiResTile = category == .hiRes
        return Button {
            activeHubCategory = category
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill((isHiResTile ? ReChordPalette.hiResGold : colors.primary).opacity(0.12))
                            .frame(width: 34, height: 34)
                        Image(systemName: category.systemImage)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isHiResTile ? ReChordPalette.hiResGold : colors.onBackground)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.55))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(localizedName(for: category))
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Text(categoryCountLabel(for: category))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

}
