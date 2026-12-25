// Settings — Local Music, Your Data & About/Credits category submenus.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Category 6: Local Music (Android SettingsLocalMusicSection Parity)

struct LocalMusicSettingsSubmenu: View {
    let library: LocalLibraryStore?
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var folderPickerRequest: LocalFolderPickerRequest?
    @State private var showClearIndexConfirm = false

    private let minDurationChoices = [0, 15, 30, 60]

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

                    // Ignore short audio (Android local_min_duration_title)
                    HStack {
                        ReChordSettingsRow(
                            icon: "clock",
                            title: ReChordL10n.string("local_min_duration_title", fallback: "Ignore short audio"),
                            subtitle: minDurationLabel(settings.localMinDurationSeconds),
                            colors: colors
                        )
                        Menu {
                            ForEach(minDurationChoices, id: \.self) { sec in
                                Button(minDurationLabel(sec)) {
                                    settings.localMinDurationSeconds = sec
                                    if let library, library.isConfigured {
                                        library.refresh(minDurationSeconds: sec)
                                    }
                                }
                            }
                        } label: {
                            Text(
                                settings.localMinDurationSeconds == 0
                                    ? ReChordL10n.string("local_min_duration_off", fallback: "Off")
                                    : "\(settings.localMinDurationSeconds)s"
                            )
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.trailing, 16)
                        }
                    }

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "arrow.triangle.2.circlepath",
                        title: "Auto-Scan on Launch",
                        subtitle: "Detect newly added files in ReChord folders automatically",
                        isOn: Binding(
                            get: { settings.autoScanLocalOnLaunch },
                            set: { settings.autoScanLocalOnLaunch = $0 }
                        ),
                        colors: colors
                    )

                    if let library, library.isConfigured {
                        ReChordRowDivider(colors: colors)

                        Button {
                            library.forceFullRescan(minDurationSeconds: settings.localMinDurationSeconds)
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
        .sheet(item: $folderPickerRequest) { request in
            if let library {
                LocalFolderPickerSheet(
                    library: library,
                    minDurationSeconds: settings.localMinDurationSeconds,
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

// MARK: - Category 8: Your Data

struct YourDataSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    let stats: ListeningStatsStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showClearConfirm = false

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "History & Portability", colors: colors) {
                    NavigationLink {
                        ReplayStatsView(
                            stats: stats,
                            holderName: online.isSignedInToYouTube ? online.activeAccountDisplayName : nil
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "chart.bar",
                            title: "Replay & Listening Stats",
                            value: "\(stats.summary.totalPlays) plays",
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
                            title: "Listening History",
                            value: "\(stats.recentPlays.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        BackupAndRestoreView(settings: player.settings, stats: stats, player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "externaldrive",
                            title: "Backup & Restore (v1)",
                            subtitle: "Cross-platform JSON backup for Android & iOS",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                ReChordSettingsGroup(header: "Reset", colors: colors) {
                    Button {
                        showClearConfirm = true
                    } label: {
                        Text("Clear Replay & Listening History")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Your Data")
        .confirmationDialog("Clear all local Replay stats and listening history?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear All Listening Data", role: .destructive) {
                stats.clearAll()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Category 12: Credits (Android CreditsSection.kt Parity)

struct ReChordCreditEntry: Identifiable {
    let id = UUID()
    let title: String
    let license: String?
    let description: String
    let url: String?

    var displayTitle: String {
        if let license {
            return "\(title) (\(license))"
        }
        return title
    }
}

struct AboutAndCreditsSettingsSubmenu: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private static let foundationCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "BitChord",
            license: "GPL-3.0",
            description: "Built on BitChord by Kushagra Singh (@kushagrasinghx) and contributors, including the upstream Android TV module by Nithyanantha. ReChord is a modified derivative work maintained in 2026 by @dabestakoh and contributors under GNU GPL-3.0.",
            url: "https://github.com/kushagrasinghx/BitChord"
        ),
        ReChordCreditEntry(
            title: "Upstream Contributors (MAINTAINERS)",
            license: nil,
            description: "Full list of upstream BitChord maintainers and contributors.",
            url: "https://github.com/dabestakoh/ReChord/blob/main/MAINTAINERS.md"
        ),
        ReChordCreditEntry(
            title: "Support BitChord",
            license: nil,
            description: "Consider starring or supporting the upstream BitChord project.",
            url: "https://github.com/kushagrasinghx/BitChord#support"
        ),
    ]

    private static let inspirationCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "Mochy Music",
            license: "GPL-3.0",
            description: "By @realidkroo. Original design inspiration for the Vinyl (black) and Poster Now Playing skin concepts.",
            url: "https://github.com/realidkroo/Mochy-Music"
        ),
        ReChordCreditEntry(
            title: "Auris",
            license: "GPL-3.0",
            description: "By @OreoMuncher45. Behavioral inspiration and adapted utilities for the Audio Fidelity UI & score, skeleton loading, and startup optimization.",
            url: "https://github.com/OreoMuncher45/Auris"
        ),
    ]

    private static let adaptedProjectCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "Mornye",
            license: "LGPL-3.0-only",
            description: "© 2026 zarzet. Bit-perfect USB DAC and exclusive audio output architecture.",
            url: "https://github.com/mornyeapp/Mornye"
        ),
        ReChordCreditEntry(
            title: "Echo Music",
            license: "GPL-3.0",
            description: "Floating navigation bar and Liquid Glass integration.",
            url: "https://github.com/EchoMusicApp/Echo-Music"
        ),
        ReChordCreditEntry(
            title: "Kyant0/backdrop",
            license: "Apache-2.0",
            description: "© 2025 Kyant0. Liquid Glass backdrop engine inspiration.",
            url: "https://github.com/Kyant0/backdrop"
        ),
        ReChordCreditEntry(
            title: "compose-floating-tab-bar",
            license: "Apache-2.0 · MIT",
            description: "By elyesmansour. Floating tab bar component (with GlassSelectionPill © 2025 Ahmed Gamil, MIT).",
            url: "https://github.com/elyesmansour/compose-floating-tab-bar"
        ),
        ReChordCreditEntry(
            title: "AutoMix",
            license: "AGPL-3.0 · §13",
            description: "© 2026 David Finnegan. LoopMix and smart transition audio analysis (combined under GPLv3 Section 13).",
            url: "https://github.com/heydavidf/automix"
        ),
        ReChordCreditEntry(
            title: "Orchard",
            license: "AGPL-3.0 · §13",
            description: "© 2026 SFG545. Track analysis and transition planning (combined under GPLv3 Section 13).",
            url: "https://github.com/SFG5453/Orchard"
        ),
        ReChordCreditEntry(
            title: "Convx",
            license: "GPL-3.0",
            description: "By cosmictaserdev-creator. Module loading and JS runtime execution utilities.",
            url: "https://github.com/cosmictaserdev-creator/Convx"
        ),
    ]

    private static let nativeAndAssetCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "Signalsmith Stretch",
            license: "MIT",
            description: "Audio time-stretching and pitch-shifting DSP by Signalsmith Audio.",
            url: "https://github.com/Signalsmith-Audio/signalsmith-stretch"
        ),
        ReChordCreditEntry(
            title: "Signalsmith Linear",
            license: "MIT",
            description: "Linear DSP and FFT utilities by Signalsmith Audio.",
            url: "https://github.com/Signalsmith-Audio/linear"
        ),
        ReChordCreditEntry(
            title: "Oboe",
            license: "Apache-2.0",
            description: "High-performance native Android audio library by Google.",
            url: "https://github.com/google/oboe"
        ),
        ReChordCreditEntry(
            title: "libusb",
            license: "LGPL-2.1+",
            description: "Userspace USB access for Direct USB DAC audio.",
            url: "https://github.com/libusb/libusb"
        ),
        ReChordCreditEntry(
            title: "DSD-Nexus / FFmpeg DST",
            license: "LGPL-2.1+",
            description: "DSD and DST lossless audio decoder.",
            url: "https://github.com/wichers/dsd-nexus"
        ),
        ReChordCreditEntry(
            title: "am-lyrics",
            license: nil,
            description: "By binimum. Synced lyrics animation reference.",
            url: "https://github.com/binimum/am-lyrics"
        ),
        ReChordCreditEntry(
            title: "Vazirmatn Font",
            license: "SIL OFL 1.1",
            description: "Open-source typeface bundled for Persian and Arabic script support.",
            url: nil
        ),
    ]

    private static let licenseAndSourceCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "ReChord iOS Source Code",
            license: "GPL-3.0",
            description: "Complete Corresponding Source for ReChord Unofficial iOS on GitHub.",
            url: "https://github.com/juliankreuz/ReChord-iOS"
        ),
        ReChordCreditEntry(
            title: "ReChord Upstream Source Code",
            license: "GPL-3.0",
            description: "Complete Corresponding Source for ReChord Android on GitHub.",
            url: "https://github.com/dabestakoh/ReChord"
        ),
        ReChordCreditEntry(
            title: "GNU General Public License v3.0",
            license: nil,
            description: "Read the full GPL-3.0 license text.",
            url: "https://github.com/dabestakoh/ReChord/blob/main/LICENSE"
        ),
        ReChordCreditEntry(
            title: "Full NOTICE File",
            license: nil,
            description: "Detailed third-party copyright and license notices.",
            url: "https://github.com/dabestakoh/ReChord/blob/main/NOTICE"
        ),
    ]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "ReChord iOS", topSpacing: 16, colors: colors) {
                    ReChordSettingsRow(
                        icon: "app.badge",
                        title: "Build",
                        value: ReChordVersion.displayLabel,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "waveform",
                        title: "Audio Engine",
                        value: "CoreAudio + C++17 DSP",
                        colors: colors
                    )
                    if let iosRepo = URL(string: "https://github.com/juliankreuz/ReChord-iOS") {
                        ReChordRowDivider(colors: colors)
                        Link(destination: iosRepo) {
                            ReChordSettingsRow(
                                icon: "chevron.left.forwardslash.chevron.right",
                                title: "GitHub",
                                value: "juliankreuz/ReChord-iOS",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                creditGroup(header: "Code foundation", entries: Self.foundationCredits, colors: colors)
                creditGroup(header: "Design & feature inspirations", entries: Self.inspirationCredits, colors: colors)
                creditGroup(header: "Adapted open-source projects", entries: Self.adaptedProjectCredits, colors: colors)
                creditGroup(header: "Native audio, decoders & fonts", entries: Self.nativeAndAssetCredits, colors: colors)
                creditGroup(
                    header: "License & source code",
                    entries: Self.licenseAndSourceCredits,
                    footer: "ReChord is free software licensed under GNU GPL-3.0, provided \"as is\" without warranty of any kind. Not affiliated with YouTube, Google, Spotify, Apple, or Qobuz.",
                    colors: colors
                )
            }
            .padding(.bottom, 32)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Credits")
    }

    @ViewBuilder
    private func creditGroup(
        header: String,
        entries: [ReChordCreditEntry],
        footer: String? = nil,
        colors: ReChordColors
    ) -> some View {
        ReChordSettingsGroup(header: header, footer: footer, topSpacing: 24, colors: colors) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    ReChordRowDivider(startInset: 18, colors: colors)
                }
                if let urlString = entry.url, let url = URL(string: urlString) {
                    Link(destination: url) {
                        creditRowContent(entry: entry, hasLink: true, colors: colors)
                    }
                    .buttonStyle(.plain)
                } else {
                    creditRowContent(entry: entry, hasLink: false, colors: colors)
                }
            }
        }
    }

    private func creditRowContent(
        entry: ReChordCreditEntry,
        hasLink: Bool,
        colors: ReChordColors
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.displayTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(entry.description)
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if hasLink {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
