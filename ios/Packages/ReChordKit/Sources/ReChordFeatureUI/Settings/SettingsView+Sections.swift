// SettingsView — Audio, Appearance, Content, Storage, System & About hub sections.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension SettingsView {
    // MARK: - Top Hub: Audio Quality / Source (Android SettingsSheet.kt exact order)

    @ViewBuilder
    var audioQualityAndSourcesGroup: some View {
        let groupHeader = isLocalOnly ? "Source" : "Audio quality"
        let showSources = matches(groupHeader, "Sources", "Source", "Add-ons", "Addons", "Bulk", "Import", "WebDAV", "SMB", "Jellyfin", "Lossless")
        let showDirect = !isLocalOnly && matches(groupHeader, "Direct Source Stream", "Addon", "Direct", "Prefetch", "Read-ahead")
        let showUpgrade = !isLocalOnly && matches(groupHeader, "Seamless Quality Upgrade", "Quality", "Upgrade", "Crossfade", "Gapless")
        let showWifi = !isLocalOnly && matches(groupHeader, "On Wi-Fi", "Wi-Fi", "Streaming quality")
        let showMobile = !isLocalOnly && matches(groupHeader, "On mobile data", "Cellular", "Mobile", "Streaming quality")
        let showAtmos = !isLocalOnly && matches(groupHeader, "Dolby Atmos", "Dolby", "Atmos", "Surround", "Spatial")
        let showJioSaavn = !isLocalOnly && matchesSearchOnly("JioSaavn", "Saavn")
        let showPipelineRow = matchesSearchOnly("Audio Pipeline", "Pipeline", "Fidelity", "Bit-Perfect", "DAC", "Score")

        let entries: [CategoryRowEntry] = {
            var list: [CategoryRowEntry] = []
            if showSources {
                list.append(CategoryRowEntry(id: "sources", divided: true, view: AnyView(
                    NavigationLink {
                        SourcesSettingsView(
                            online: online,
                            remoteLibraries: remoteLibraries,
                            jellyfin: jellyfin,
                            player: player
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "puzzlepiece.extension",
                            title: "Sources",
                            subtitle: isLocalOnly
                                ? "Jellyfin · WebDAV · SMB"
                                : "Where audio comes from and the order used",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                )))
            }
            if showDirect {
                list.append(CategoryRowEntry(id: "direct", divided: false, view: AnyView(
                    ReChordSettingsSubRow(
                        icon: "cloud",
                        title: "Direct Source Stream",
                        subtitle: inListenTogetherParty ? "Paused while in a Listen Together party" : nil,
                        isOn: Binding(
                            get: { player.settings.directSourceStream && !inListenTogetherParty },
                            set: { player.settings.directSourceStream = $0 }
                        ),
                        disabled: inListenTogetherParty,
                        colors: colors
                    )
                )))
            }
            if showUpgrade {
                list.append(CategoryRowEntry(id: "upgrade", divided: false, view: AnyView(
                    ReChordSettingsSubRow(
                        icon: "arrow.up.circle",
                        title: "Seamless Quality Upgrade",
                        subtitle: "Keep music playing while a better addon stream is prepared. Exclusive DAC output stays Bit-Perfect.",
                        isOn: Binding(
                            get: { player.settings.seamlessQualityUpgrade },
                            set: { player.settings.seamlessQualityUpgrade = $0 }
                        ),
                        colors: colors
                    )
                )))
            }
            if showWifi {
                list.append(CategoryRowEntry(id: "wifi", divided: true, view: AnyView(
                    NavigationLink {
                        AudioQualityPickerView(
                            title: "On Wi-Fi",
                            isCellular: false,
                            hapticsEnabled: player.settings.hapticFeedback,
                            selection: Binding(
                                get: { player.settings.wifiAudioQuality },
                                set: { player.settings.wifiAudioQuality = $0 }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "wifi",
                            title: "On Wi-Fi",
                            value: player.settings.wifiAudioQuality.shortLabel,
                            badge: NetworkPathMonitor.shared.activeKind == .wifi ? "In Use" : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                )))
            }
            if showMobile {
                list.append(CategoryRowEntry(id: "mobile", divided: true, view: AnyView(
                    NavigationLink {
                        AudioQualityPickerView(
                            title: "On mobile data",
                            isCellular: true,
                            hapticsEnabled: player.settings.hapticFeedback,
                            selection: Binding(
                                get: { player.settings.mobileAudioQuality },
                                set: { player.settings.mobileAudioQuality = $0 }
                            )
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "cellularbars",
                            title: "On mobile data",
                            value: player.settings.mobileAudioQuality.shortLabel,
                            badge: NetworkPathMonitor.shared.activeKind == .cellular ? "In Use" : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                )))
            }
            if showAtmos {
                list.append(CategoryRowEntry(id: "atmos", divided: false, view: AnyView(
                    ReChordSettingsToggleRow(
                        icon: "dot.radiowaves.left.and.right",
                        title: ReChordL10n.string("dolby_atmos", fallback: "Dolby Atmos"),
                        subtitle: player.isEffectivePurePathActive
                            ? ReChordL10n.string(
                                "bit_perfect_bypassed_footer",
                                fallback: "Bypassed while Pure Path is active"
                            )
                            : ReChordL10n.string(
                                "dolby_atmos_subtitle",
                                fallback: "Play the more immersive, surround version of a song when there is one."
                            ),
                        isOn: Binding(
                            get: { !player.isEffectivePurePathActive && player.settings.dolbyAtmosSpatial },
                            set: { newValue in
                                guard !player.isEffectivePurePathActive else { return }
                                player.settings.dolbyAtmosSpatial = newValue
                            }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )
                )))
            }
            if showJioSaavn {
                list.append(CategoryRowEntry(id: "jiosaavn", divided: true, view: AnyView(
                    ReChordSettingsToggleRow(
                        icon: "waveform",
                        title: "JioSaavn",
                        subtitle: "May match the wrong version of a song. Enable at your own risk.",
                        isOn: Binding(
                            get: { player.settings.jioSaavnEnabled },
                            set: { newValue in
                                if newValue {
                                    showJioSaavnConfirm = true
                                } else {
                                    player.settings.jioSaavnEnabled = false
                                }
                            }
                        ),
                        colors: colors
                    )
                )))
            }
            if showPipelineRow {
                list.append(CategoryRowEntry(id: "pipeline", divided: true, view: AnyView(
                    Button {
                        showPipeline = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "waveform.path.ecg",
                            title: "Audio Pipeline",
                            subtitle: player.fidelityAssessment.outputLabel,
                            value: "\(player.fidelityAssessment.score)/100",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                )))
            }
            return list
        }()

        if !entries.isEmpty {
            ReChordSettingsGroup(header: groupHeader, colors: colors) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                    if idx > 0 && entry.divided {
                        ReChordRowDivider(colors: colors)
                    } else if idx == 0 && !entry.divided {
                        Spacer().frame(height: 6)
                    }
                    entry.view
                }
            }
        }
    }

    struct CategoryRowEntry: Identifiable {
        let id: String
        let divided: Bool
        let view: AnyView

        init(id: String, divided: Bool = true, view: AnyView) {
            self.id = id
            self.divided = divided
            self.view = view
        }
    }

    /// Exact 12 Android `SettingsCategory` rows in exact order (clean glyph + title + chevron):
    /// 1. Downloads · 2. Playback · 3. Content Preferences · 4. Appearance · 5. Performance ·
    /// 6. Local Music · 7. Storage · 8. Your Data · 9. Miscellaneous · 10. Diagnostics ·
    /// 11. Language · 12. Credits
    func buildCategoryEntries() -> [CategoryRowEntry] {
        var list: [CategoryRowEntry] = []

        // 1. Downloads (hidden in Local Only)
        let downloadsTitle = ReChordL10n.string("downloads", fallback: "Downloads")
        if !isLocalOnly && matches(downloadsTitle, "Downloads", "Offline", "Wi-Fi", "Auto-Download", "Quality", "Save to", "Folder", "Template", "Naming", "Sync", "Liked") {
            list.append(CategoryRowEntry(id: "downloads", view: AnyView(
                NavigationLink {
                    DownloadsSettingsSubmenu(player: player, online: online)
                } label: {
                    ReChordSettingsRow(
                        icon: "arrow.down.circle",
                        title: downloadsTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 1b. Offline Library (directly below Downloads; visible even in Local Only mode)
        let offlineLibraryTitle = ReChordL10n.string("offline_library", fallback: "Offline Library")
        if matches(offlineLibraryTitle, "Offline Library", "Offline", "Downloaded", "Manage Downloads", "Saved", "Downloads") {
            list.append(CategoryRowEntry(id: "offlineLibrary", view: AnyView(
                NavigationLink {
                    DownloadsLibraryView(player: player, downloads: online.downloads, online: online)
                } label: {
                    ReChordSettingsRow(
                        icon: "tray.and.arrow.down",
                        title: offlineLibraryTitle,
                        value: "\(online.downloads.records.count)",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 2. Playback
        let playbackTitle = ReChordL10n.string("playback", fallback: "Playback")
        if matches(playbackTitle, "Playback", "Pure Path", "USB", "DAC", "DoP", "ReplayGain", "Preamp", "Clipping", "Crossfade", "Gapless", "Skip Silence", "Shuffle", "Fade", "Sleep Timer", "Equalizer", "EQ", "PEQ", "Parametric", "AutoEQ", "Speed", "Pitch", "Tempo", "432", "432Hz", "528", "528Hz", "Tuning", "Concert tuning", "Spatial", "Spatial audio", "Stereo Expand", "Stereo Widener", "Surround", "Automix", "AutoMix", "Beatmatch", "Harmonic", "Smart queue", "Transition style", "Loudness matching") {
            list.append(CategoryRowEntry(id: "playback", view: AnyView(
                NavigationLink {
                    PlaybackSettingsSubmenu(
                        player: player,
                        showEqualizer: $showEqualizer,
                        showSpeedPitch: $showSpeedPitch,
                        showPipeline: $showPipeline
                    )
                } label: {
                    ReChordSettingsRow(
                        icon: "play.circle",
                        title: playbackTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 3. Content Preferences (hidden in Local Only)
        let contentTitle = ReChordL10n.string("content_preferences", fallback: "Content Preferences")
        if !isLocalOnly && matches(contentTitle, "Content Preferences", "Content", "Region", "Explicit", "Audio Only", "Videos", "Thumbnails") {
            list.append(CategoryRowEntry(id: "content", view: AnyView(
                NavigationLink {
                    ContentPreferencesSettingsSubmenu(settings: player.settings, online: online)
                } label: {
                    ReChordSettingsRow(
                        icon: "film",
                        title: contentTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 4. Appearance
        let appearanceTitle = ReChordL10n.string("appearance", fallback: "Appearance")
        if matches(appearanceTitle, "Appearance", "Theme", "AMOLED", "Light", "Dark", "Skin", "Now Playing", "Full-screen", "Cover Art", "Animated", "Canvas", "Vinyl", "Whole Disc", "Poster", "Tape Deck", "Speaker", "Lyrics", "Romanize", "Swap", "Blur", "Volume Bar", "Visualizer", "Keep Screen On", "App icon", "Font", "Liquid Glass", "Blend", "Signatures", "Home sections") {
            list.append(CategoryRowEntry(id: "appearance", view: AnyView(
                NavigationLink {
                    AppearanceSettingsSubmenu(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "circle.lefthalf.filled",
                        title: appearanceTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 5. Performance
        let performanceTitle = ReChordL10n.string("performance", fallback: "Performance")
        if matches(performanceTitle, "Performance", "120Hz", "Blur", "Animation", "Preload", "Battery") {
            list.append(CategoryRowEntry(id: "performance", view: AnyView(
                NavigationLink {
                    PerformanceSettingsSubmenu(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "bolt",
                        title: performanceTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 6. Local Music
        let localMusicTitle = ReChordL10n.string("local_music", fallback: "Local Music")
        if matches(
            localMusicTitle,
            "Local Music", "Folders", "Select music folders", "FLAC", "Hi-Res",
            "Menu", "Hub", "Tabs", "Articles", "Ignore short audio",
            "Scan", "Full rescan", "Clear library"
        ) {
            list.append(CategoryRowEntry(id: "local", view: AnyView(
                NavigationLink {
                    LocalMusicSettingsSubmenu(library: library, settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "music.note.house",
                        title: localMusicTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 7. Storage
        let storageTitle = ReChordL10n.string("storage", fallback: "Storage")
        if matches(storageTitle, "Storage", "Cache", "Artwork", "Disk", "Clear") {
            list.append(CategoryRowEntry(id: "storage", view: AnyView(
                NavigationLink {
                    StorageSettingsSubmenu(settings: player.settings, online: online)
                } label: {
                    ReChordSettingsRow(
                        icon: "internaldrive",
                        title: storageTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 8. Backup and Restore
        let yourDataTitle = ReChordL10n.string("your_data", fallback: "Backup and Restore")
        if matches(yourDataTitle, "Backup and Restore", "Your Data", "Replay", "Stats", "History", "Backup", "Restore", "iCloud") {
            list.append(CategoryRowEntry(id: "data", view: AnyView(
                NavigationLink {
                    YourDataSettingsSubmenu(player: player, online: online, stats: statsStore)
                } label: {
                    ReChordSettingsRow(
                        icon: "chart.bar",
                        title: yourDataTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 9. Miscellaneous
        let miscTitle = ReChordL10n.string("miscellaneous", fallback: "Miscellaneous")
        if matches(miscTitle, "Miscellaneous", "Misc", "Status Bar", "Hide status bar", "Nerd Stats", "Haptic", "Swipe", "Queue", "Repeat", "Status", "Version alignment", "Best part") {
            list.append(CategoryRowEntry(id: "misc", view: AnyView(
                NavigationLink {
                    MiscellaneousSettingsSubmenu(settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "ellipsis.circle",
                        title: miscTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 10. Diagnostics
        let diagnosticsTitle = ReChordL10n.string("diagnostics", fallback: "Diagnostics")
        if matches(diagnosticsTitle, "Diagnostics", "Logs", "MetricKit", "Crash", "Telemetry", "Report") {
            list.append(CategoryRowEntry(id: "diagnostics", view: AnyView(
                NavigationLink {
                    DiagnosticsSettingsSubmenu(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "stethoscope",
                        title: diagnosticsTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 11. Language
        let languageTitle = ReChordL10n.string("language", fallback: "Language")
        if matches(languageTitle, "Language", "Locale", "Translation") {
            list.append(CategoryRowEntry(id: "language", view: AnyView(
                NavigationLink {
                    LanguageSettingsSubmenu(settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "globe",
                        title: languageTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 12. Credits
        let creditsTitle = ReChordL10n.string("credits", fallback: "Credits")
        if matches(creditsTitle, "Credits", "About", "GitHub", "Version", "License") {
            list.append(CategoryRowEntry(id: "credits", view: AnyView(
                NavigationLink {
                    AboutAndCreditsSettingsSubmenu()
                } label: {
                    ReChordSettingsRow(
                        icon: "person.2",
                        title: creditsTitle,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        return list
    }

    var settingsColophon: some View {
        HStack(spacing: 6) {
            Text(ReChordVersion.displayLabel)
                .foregroundStyle(colors.onSurfaceVariant)
            Text("·")
                .foregroundStyle(colors.onSurfaceVariant)
            if let githubURL = URL(string: "https://github.com/juliankreuz/ReChord-iOS") {
                Link("GitHub", destination: githubURL)
                    .underline()
                    .foregroundStyle(colors.primary)
            }
            Text("·")
                .foregroundStyle(colors.onSurfaceVariant)
            if let licenseURL = URL(string: "https://github.com/juliankreuz/ReChord-iOS/blob/main/LICENSE") {
                Link("GPL-3.0", destination: licenseURL)
                    .underline()
                    .foregroundStyle(colors.primary)
            }
            Text("·")
                .foregroundStyle(colors.onSurfaceVariant)
            NavigationLink {
                AboutAndCreditsSettingsSubmenu()
            } label: {
                Text("Credits")
                    .underline()
                    .foregroundStyle(colors.primary)
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 24)
        .padding(.bottom, 16)
    }
}
