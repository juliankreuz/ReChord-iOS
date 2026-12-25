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
