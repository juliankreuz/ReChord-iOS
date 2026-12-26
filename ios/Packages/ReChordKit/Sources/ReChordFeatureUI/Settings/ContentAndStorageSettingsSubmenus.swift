// Settings — Content Preferences, Home Sections & Storage category submenus.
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

// MARK: - Category 7: Storage (Android SettingsStorageSection Parity)

struct StorageSettingsSubmenu: View {
    let settings: AppSettings
    let online: OnlineMusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var artworkCacheBytes: Int64 = 0
    @State private var streamCacheBytes: Int64 = 0
    @State private var sliderIndex: Double = 0
    @State private var lastSyncedStopIndex: Int?
    @State private var isEditingSlider = false
    @State private var didSyncInitialSlider = false
    @State private var clearedBanner = false
    @State private var streamClearedBanner = false
    @State private var showClearSongCacheConfirm = false

    /// 9 stepped stops: Off (0), 128 MB … 10 GB, plus Unlimited (index 8).
    private static let cacheStopsMb: [Int] = [0, 128, 256, 512, 1024, 2048, 4096, 10240]
    private static let unlimitedIndex = 8

    private var isLocalOnly: Bool {
        settings.appMode == .localOnly
    }

    private var currentStopIndex: Int {
        min(Self.unlimitedIndex, max(0, Int(sliderIndex.rounded())))
    }

    private var currentLimitLabel: String {
        if currentStopIndex == 0 {
            return ReChordL10n.string("local_min_duration_off", fallback: "Off")
        }
        if currentStopIndex >= Self.unlimitedIndex {
            return ReChordL10n.string("song_cache_unlimited", fallback: "Unlimited")
        }
        return formatLimitMb(Self.cacheStopsMb[currentStopIndex])
    }

    private var showLargeCacheWarning: Bool {
        currentStopIndex >= 6 // 4 GB, 10 GB, or Unlimited
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("storage", fallback: "Storage"),
                    footer: ReChordL10n.string(
                        "storage_downloads_untouched_footer",
                        fallback: "Clearing caches frees temporary space without touching your Offline Library downloads or local music files."
                    ),
                    colors: colors
                ) {
                    if !isLocalOnly {
                        ReChordSettingsToggleRow(
                            icon: "folder.badge.questionmark",
                            title: ReChordL10n.string("show_cache_folder", fallback: "Show cache folder"),
                            subtitle: ReChordL10n.string(
                                "show_cache_folder_subtitle",
                                fallback: "Include ReChord's stream cache folder when browsing Local Music"
                            ),
                            isOn: Binding(
                                get: { settings.showCacheFolder },
                                set: { settings.showCacheFolder = $0 }
                            ),
                            colors: colors
                        )
                        ReChordRowDivider(colors: colors)
                    }

                    // Song cache limit stepped slider (Off, 128 MB … 10 GB · Unlimited)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 14) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 18))
                                .foregroundStyle(colors.onBackground)
                                .frame(width: 22, height: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(ReChordL10n.string("song_cache_limit", fallback: "Song cache limit"))
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Text("\(formatBytes(streamCacheBytes)) \(ReChordL10n.string("storage_used_suffix", fallback: "used"))")
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }

                            Spacer(minLength: 8)

                            Text(currentLimitLabel)
                                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                .foregroundStyle(colors.onBackground)
                        }

                        Slider(
                            value: $sliderIndex,
                            in: 0...Double(Self.unlimitedIndex),
                            step: 1
                        ) {
                            Text(ReChordL10n.string("song_cache_limit", fallback: "Song cache limit"))
                        } onEditingChanged: { editing in
                            isEditingSlider = editing
                            if !editing {
                                commitSliderStop()
                            }
                        }
                        .onChange(of: sliderIndex) { _, _ in
                            if didSyncInitialSlider && !isEditingSlider && currentStopIndex != lastSyncedStopIndex {
                                commitSliderStop()
                            }
                        }
                        .tint(colors.primary)
                        .padding(.leading, 36)

                        if showLargeCacheWarning {
                            Text(ReChordL10n.string(
                                "song_cache_large_warning",
                                fallback: "Large or unlimited caches can use significant storage on your device."
                            ))
                            .font(.system(size: 12))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.leading, 36)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    ReChordRowDivider(colors: colors)

                    // Clear song cache (with confirmation alert)
                    Button {
                        showClearSongCacheConfirm = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "trash",
                            title: ReChordL10n.string("clear_song_cache", fallback: "Clear song cache"),
                            subtitle: streamClearedBanner
                                ? ReChordL10n.string("song_cache_cleared", fallback: "Song cache cleared")
                                : ReChordL10n.string(
                                    "clear_song_cache_subtitle",
                                    fallback: "Remove cached online streams kept for instant replay"
                                ),
                            value: formatBytes(streamCacheBytes),
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    // Clear image cache
                    Button {
                        Task {
                            await ArtworkCache.shared.purgeAll()
                            artworkCacheBytes = await ArtworkCache.shared.diskUsageBytes()
                            clearedBanner = true
                        }
                    } label: {
                        ReChordSettingsRow(
                            icon: "photo.stack",
                            title: ReChordL10n.string("clear_image_cache", fallback: "Clear image cache"),
                            subtitle: clearedBanner
                                ? ReChordL10n.string("image_cache_cleared", fallback: "Image cache cleared")
                                : ReChordL10n.string(
                                    "clear_image_cache_subtitle",
                                    fallback: "Remove cached album covers and artist artwork"
                                ),
                            value: formatBytes(artworkCacheBytes),
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("storage", fallback: "Storage"))
        .task {
            syncSliderFromSettings()
            didSyncInitialSlider = true
            artworkCacheBytes = await ArtworkCache.shared.diskUsageBytes()
            streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
        }
        .alert(
            ReChordL10n.string("clear_song_cache_title", fallback: "Clear song cache?"),
            isPresented: $showClearSongCacheConfirm
        ) {
            Button(ReChordL10n.string("clear", fallback: "Clear"), role: .destructive) {
                Task {
                    await StreamAudioCache.shared.clearAll()
                    streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
                    streamClearedBanner = true
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(ReChordL10n.string(
                "clear_song_cache_warning",
                fallback: "All cached songs will be deleted. They will stream again the next time you play them."
            ))
        }
    }

    private func syncSliderFromSettings() {
        let resolved: Int
        if !settings.cacheStreamedAudio {
            resolved = 0
        } else if settings.streamAudioCacheUnlimited {
            resolved = Self.unlimitedIndex
        } else {
            let target = settings.maxStreamAudioCacheMb
            let positiveStops = Array(Self.cacheStopsMb.dropFirst())
            if let exact = positiveStops.firstIndex(of: target) {
                resolved = exact + 1
            } else {
                let nearest = positiveStops.enumerated().min {
                    abs($0.element - target) < abs($1.element - target)
                }?.offset ?? 2
                resolved = nearest + 1
            }
        }
        lastSyncedStopIndex = resolved
        sliderIndex = Double(resolved)
    }

    private func commitSliderStop() {
        let stop = currentStopIndex
        guard stop != lastSyncedStopIndex else { return }
        lastSyncedStopIndex = stop
        if stop == 0 {
            settings.cacheStreamedAudio = false
            settings.streamAudioCacheUnlimited = false
        } else if stop >= Self.unlimitedIndex {
            settings.cacheStreamedAudio = true
            settings.streamAudioCacheUnlimited = true
            Task {
                await StreamAudioCache.shared.updateMaxBytes(Int64.max / 2)
                streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
            }
        } else {
            let mb = Self.cacheStopsMb[stop]
            settings.cacheStreamedAudio = true
            settings.streamAudioCacheUnlimited = false
            settings.maxStreamAudioCacheMb = mb
            Task {
                await StreamAudioCache.shared.updateMaxMegabytes(mb)
                streamCacheBytes = await StreamAudioCache.shared.diskUsageBytes()
            }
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
