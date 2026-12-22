// ReChordUI — Additional Settings Category Submenus (Android SettingsGeneralSections.kt & SettingsChoicePages.kt parity).
// Covers Downloads Settings, Content Preferences, Storage, Miscellaneous, Diagnostics, Language, and Quality Choice Pages.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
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

// MARK: - Category 1: Downloads Settings + Library

struct DownloadsSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Download Behavior", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "wifi",
                        title: "Download over Wi-Fi Only",
                        subtitle: "Pause automatic downloads on cellular networks",
                        isOn: Binding(
                            get: { player.settings.downloadWifiOnly },
                            set: { player.settings.downloadWifiOnly = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "heart.circle",
                        title: "Auto-Download Liked Songs",
                        subtitle: "Save newly liked tracks offline automatically",
                        isOn: Binding(
                            get: { player.settings.autoDownloadLiked },
                            set: { player.settings.autoDownloadLiked = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Offline Library", colors: colors) {
                    NavigationLink {
                        DownloadsLibraryView(player: player, downloads: online.downloads)
                    } label: {
                        ReChordSettingsRow(
                            icon: "arrow.down.circle",
                            title: "Manage Downloads",
                            subtitle: "View and play saved offline tracks",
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
        .navigationTitle("Downloads")
    }
}

// MARK: - Category 3: Content Preferences

struct ContentPreferencesSettingsSubmenu: View {
    let settings: AppSettings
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
                                set: { settings.contentLanguage = $0 }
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
                                set: { settings.contentRegion = $0 }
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
                            set: { settings.hideExplicitContent = $0 }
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
    @State private var clearedBanner = false

    private let cacheLimitsMb = [64, 128, 256, 512]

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
                }

                ReChordSettingsGroup(header: "Cache Policy", colors: colors) {
                    ForEach(Array(cacheLimitsMb.enumerated()), id: \.element) { idx, mb in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            settings.maxArtworkCacheMb = mb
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
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Storage")
        .task {
            artworkCacheBytes = await ArtworkCache.shared.diskUsageBytes()
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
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
        Pure Path: \(player.settings.purePathBitPerfect ? "On" : "Off") · EQ: \(player.settings.activeEqualizerLabel)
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

    private let locales: [(code: String, label: String)] = [
        ("system", "System Default"),
        ("en", "English"),
        ("es", "Español"),
        ("fr", "Français"),
        ("de", "Deutsch"),
        ("it", "Italiano"),
        ("pt", "Português"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("ru", "Русский"),
        ("ar", "العربية"),
        ("hi", "हिन्दी"),
        ("id", "Bahasa Indonesia"),
        ("vi", "Tiếng Việt"),
        ("th", "ไทย"),
        ("tr", "Türkçe"),
        ("pl", "Polski"),
        ("uk", "Українська"),
    ]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                #if os(iOS)
                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    ReChordSettingsGroup(
                        header: "iOS Per-App Language",
                        footer: "iOS applies full system localization immediately via Settings › ReChord › Language.",
                        colors: colors
                    ) {
                        Link(destination: settingsURL) {
                            ReChordSettingsRow(
                                icon: "gear",
                                title: "Open iOS Language Settings",
                                showChevron: true,
                                colors: colors
                            )
                        }
                    }
                }
                #endif

                ReChordSettingsGroup(header: "Preferred App Language", colors: colors) {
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
        .navigationTitle("Language")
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
