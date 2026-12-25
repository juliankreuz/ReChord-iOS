// ReChordUI — Settings Hub & Submenus (Android SettingsSheet.kt, SettingsPrimitives.kt, SettingsChoicePages.kt parity).
// Strict monochrome inset-card grammar across Light / Dark / AMOLED Black.
// Retains Android's EXACT top hub ordering and EXACT 12 SettingsCategory order.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

public struct SettingsView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore
    public let library: LocalLibraryStore?
    public let showDoneButton: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var searchQuery = ""
    @State private var showPipeline = false
    @State private var showEqualizer = false
    @State private var showSignIn = false
    @State private var remoteLibraries: RemoteLibraryStore
    @State private var jellyfin: JellyfinStore
    @State private var statsStore: ListeningStatsStore
    @State private var listenTogether: ListenTogetherStore

    public init(
        player: ReChordPlayerEngine,
        online: OnlineMusicStore,
        library: LocalLibraryStore? = nil,
        stats: ListeningStatsStore? = nil,
        remoteLibraries: RemoteLibraryStore? = nil,
        jellyfin: JellyfinStore? = nil,
        listenTogether: ListenTogetherStore? = nil,
        showDoneButton: Bool = false
    ) {
        self.player = player
        self.online = online
        self.library = library
        self.showDoneButton = showDoneButton
        _statsStore = State(initialValue: stats ?? ListeningStatsStore())
        _remoteLibraries = State(initialValue: remoteLibraries ?? RemoteLibraryStore())
        _jellyfin = State(initialValue: jellyfin ?? JellyfinStore())
        _listenTogether = State(initialValue: listenTogether ?? ListenTogetherStore())
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var inListenTogetherParty: Bool {
        listenTogether.state == .connected && !listenTogether.party.roomCode.isEmpty
    }

    private func matches(_ keywords: String...) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    private func matchesSearchOnly(_ keywords: String...) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return false }
        return keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Search bar matching Android SettingsSheet.kt (20pt horizontal inset)
                    ReChordSettingsSearchField(query: $searchQuery, colors: colors)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 4)

                    // Top Group 1: App Mode Card (Android SettingsSheet.kt exact structure:
                    // icon + title + subtitle row + indented pill segmented control inside one card)
                    if matches(
                        ReChordL10n.string("app_mode_title", fallback: "App mode"),
                        ReChordL10n.string("app_mode_online_local", fallback: "Online & Local"),
                        ReChordL10n.string("app_mode_local_only", fallback: "Local only"),
                        "App mode", "App Mode", "Online", "Local only", "Local Only", "Offline", "Mode", "Streaming"
                    ) {
                        appModeCard
                    }

                    // Top Group 2: Account & Integrations + Listen Together
                    // Account stays visible in Local Only mode (Android SettingsSheet.kt parity)
                    accountAndPartyGroup

                    // Top Group 3: Audio quality / Source (exact Android SettingsSheet order & sub-rows)
                    audioQualityAndSourcesGroup

                    // Group 4: All 12 Categories in exact Android SettingsCategory order (clean 1-line rows)
                    let rows = buildCategoryEntries()
                    if !rows.isEmpty {
                        ReChordSettingsGroup(colors: colors) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, entry in
                                if idx > 0 {
                                    ReChordRowDivider(colors: colors)
                                }
                                entry.view
                            }
                        }
                    }

                    // Group 5: Support the developer (Android SupportDeveloperGroup parity)
                    let supportTitle = ReChordL10n.string("support_developer", fallback: "Support the developer")
                    let supportSubtitle = ReChordL10n.string("support_developer_subtitle", fallback: "Buy me a coffee")
                    if matches(supportTitle, supportSubtitle, "Support the developer", "Support", "Developer", "Coffee", "Buy me a coffee", "Donate", "Tip") {
                        ReChordSettingsGroup(colors: colors) {
                            if let supportURL = URL(string: "https://buymeacoffee.com/dabestakoh") {
                                Link(destination: supportURL) {
                                    ReChordSettingsRow(
                                        icon: "heart",
                                        title: supportTitle,
                                        subtitle: supportSubtitle,
                                        showChevron: true,
                                        colors: colors
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Colophon footer (Android SettingsColophon single-line link style; preserving 1.30.1 & GitHub)
                    if !isSearching {
                        settingsColophon
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("settings", fallback: "Settings"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                if showDoneButton {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showPipeline) {
                AudioPipelineSheet(player: player)
            }
            .sheet(isPresented: $showEqualizer) {
                EqualizerSheet(player: player)
            }
            .sheet(isPresented: $showSignIn) {
                YouTubeSignInSheet(online: online)
            }
            .rechordInteractiveBackNavigation()
        }
        .tint(colors.primary)
        .presentationDragIndicator(.visible)
    }

    // MARK: - Top Hub: App Mode Card (Android SettingsSheet.kt parity)

    private var appModeCard: some View {
        ReChordSettingsGroup(topSpacing: 16, colors: colors) {
            VStack(spacing: 0) {
                ReChordSettingsRow(
                    icon: "slider.horizontal.3",
                    title: ReChordL10n.string("app_mode_title", fallback: "App mode"),
                    subtitle: ReChordL10n.string(
                        "app_mode_subtitle",
                        fallback: "Choose between online streaming with local music, or local files only"
                    ),
                    colors: colors
                )
                HStack(spacing: 4) {
                    ForEach(AppMode.allCases) { mode in
                        let selected = player.settings.appMode == mode
                        let labelText = mode == .localOnly
                            ? ReChordL10n.string("app_mode_local_only", fallback: "Local only")
                            : ReChordL10n.string("app_mode_online_local", fallback: "Online & Local")
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                player.settings.appMode = mode
                            }
                        } label: {
                            Text(labelText)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule()
                                        .fill(selected ? colors.primary : Color.clear)
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(
                    Capsule()
                        .fill(colors.isAmoled ? Color(white: 0.12) : colors.background.opacity(0.75))
                )
                .padding(.leading, 52)
                .padding(.trailing, 16)
                .padding(.bottom, 14)
            }
        }
    }

    // MARK: - Top Hub: Account & Integrations + Listen Together

    @ViewBuilder
    private var accountAndPartyGroup: some View {
        let accountTitle = ReChordL10n.string("account_integrations", fallback: "Account & Integrations")
        let partyTitle = ReChordL10n.string("listen_together", fallback: "Listen Together")
        let showAccount = matches(accountTitle, "Account & Integrations", "Account", "YouTube", "Spotify", "ListenBrainz", "Scrobbling", "Discord", "Rich Presence", "Integrations")
        let showParty = !isLocalOnly && matches(partyTitle, "Listen Together", "Jam", "Party", "Server", "Sync", "Friends")

        if showAccount || showParty {
            ReChordSettingsGroup(colors: colors) {
                if showAccount {
                    NavigationLink {
                        AccountAndIntegrationsSettingsView(
                            online: online,
                            settings: player.settings,
                            showSignIn: $showSignIn
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "person.crop.circle",
                            title: accountTitle,
                            subtitle: isLocalOnly
                                ? "Discord & ListenBrainz"
                                : (online.isSignedInToYouTube
                                    ? (online.activeAccountDisplayName ?? ReChordL10n.string("signed_in", fallback: "Signed in"))
                                    : ReChordL10n.string("not_signed_in", fallback: "Not signed in")),
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                if showAccount && showParty {
                    ReChordRowDivider(colors: colors)
                }

                if showParty {
                    NavigationLink {
                        ListenTogetherView(
                            store: listenTogether,
                            player: player,
                            avatarURL: online.activeAvatarURL,
                            defaultDisplayName: online.activeAccountDisplayName
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "person.2",
                            title: partyTitle,
                            subtitle: inListenTogetherParty
                                ? "In party · \(listenTogether.party.roomCode)"
                                : ReChordL10n.string("listen_together_subtitle", fallback: "Share a code and play the same music, in time"),
                            badge: inListenTogetherParty && listenTogether.party.members.count > 1
                                ? "\(listenTogether.party.members.count)"
                                : nil,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Top Hub: Audio Quality / Source (Android SettingsSheet.kt exact order)

    @ViewBuilder
    private var audioQualityAndSourcesGroup: some View {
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
                        title: "Dolby Atmos",
                        subtitle: "Play the more immersive, surround version of a song when there is one.",
                        isOn: Binding(
                            get: { player.settings.dolbyAtmosSpatial },
                            set: { player.settings.dolbyAtmosSpatial = $0 }
                        ),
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
                            set: { player.settings.jioSaavnEnabled = $0 }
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

    private struct CategoryRowEntry: Identifiable {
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
    private func buildCategoryEntries() -> [CategoryRowEntry] {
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

        // 2. Playback
        let playbackTitle = ReChordL10n.string("playback", fallback: "Playback")
        if matches(playbackTitle, "Playback", "Pure Path", "USB", "DAC", "DoP", "ReplayGain", "Preamp", "Clipping", "Crossfade", "Gapless", "Skip Silence", "Shuffle", "Fade", "Sleep Timer", "Equalizer", "EQ") {
            list.append(CategoryRowEntry(id: "playback", view: AnyView(
                NavigationLink {
                    PlaybackSettingsSubmenu(
                        player: player,
                        showEqualizer: $showEqualizer,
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
        if matches(appearanceTitle, "Appearance", "Theme", "AMOLED", "Light", "Dark", "Skin", "Now Playing", "Full-screen", "Cover Art", "Animated", "Canvas", "Vinyl", "Whole Disc", "Poster", "Tape Deck", "Speaker", "Lyrics", "Romanize", "Swap", "Blur", "Volume Bar", "Status Bar", "Visualizer") {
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

        // 8. Your Data
        let yourDataTitle = ReChordL10n.string("your_data", fallback: "Your Data")
        if matches(yourDataTitle, "Your Data", "Replay", "Stats", "History", "Backup", "Restore") {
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
        if matches(miscTitle, "Miscellaneous", "Misc", "Keep Screen On", "Nerd Stats", "Haptic", "Swipe", "Queue", "Repeat", "Status") {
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

    private var settingsColophon: some View {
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

// MARK: - Android SettingsPrimitives.kt SwiftUI Parity Components

public struct ReChordSettingsGroup<Content: View>: View {
    public let header: String?
    public let footer: String?
    public let topSpacing: CGFloat
    public let colors: ReChordColors
    private let content: () -> Content

    public init(
        header: String? = nil,
        footer: String? = nil,
        topSpacing: CGFloat = 26,
        colors: ReChordColors,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.header = header
        self.footer = footer
        self.topSpacing = topSpacing
        self.colors = colors
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header {
                Text(header.uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.35)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.leading, 20)
                    .padding(.trailing, 16)
                    .padding(.top, topSpacing)
                    .padding(.bottom, 8)
            } else {
                Spacer().frame(height: topSpacing)
            }

            VStack(spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay {
                if colors.isAmoled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)

            if let footer {
                Text(footer)
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
        }
    }
}

public struct ReChordRowDivider: View {
    public let startInset: CGFloat
    public let colors: ReChordColors

    public init(startInset: CGFloat = 52, colors: ReChordColors) {
        self.startInset = startInset
        self.colors = colors
    }

    public var body: some View {
        Rectangle()
            .fill(colors.outline)
            .frame(height: 0.5)
            .padding(.leading, startInset)
    }
}

public struct ReChordSettingsRow: View {
    public let icon: String?
    public let title: String
    public let subtitle: String?
    public let value: String?
    public let badge: String?
    public let showChevron: Bool
    public let colors: ReChordColors

    public init(
        icon: String? = nil,
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        badge: String? = nil,
        showChevron: Bool = false,
        colors: ReChordColors
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.badge = badge
        self.showChevron = showChevron
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 14) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)

                        if let badge {
                            Text(badge.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(colors.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(colors.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                }
            }

            if value != nil || showChevron {
                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    if let value {
                        Text(value)
                            .font(.system(size: 15))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    if showChevron {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                    }
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

/// Nested toggle row hanging directly beneath a parent setting with no divider and tighter top spacing
/// (matches Android `SettingsPrimitives.kt` `SettingsSubRow`).
public struct ReChordSettingsSubRow: View {
    public let icon: String?
    public let title: String
    public let subtitle: String?
    public let badge: String?
    @Binding public var isOn: Bool
    public let disabled: Bool
    public let colors: ReChordColors

    public init(
        icon: String? = nil,
        title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        isOn: Binding<Bool>,
        disabled: Bool = false,
        colors: ReChordColors
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self._isOn = isOn
        self.disabled = disabled
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(2)

                        if let badge {
                            Text(badge.uppercased())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(colors.primary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(colors.primary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }

                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(5)
                    }
                }

                Spacer(minLength: 10)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !disabled else { return }
                isOn.toggle()
            }

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(colors.isDark ? Color(white: 0.45) : .black)
                .disabled(disabled)
        }
        .padding(.leading, icon != nil ? 16 : 52)
        .padding(.trailing, 16)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(minHeight: 48)
        .opacity(disabled ? 0.45 : 1.0)
    }
}

public struct ReChordSettingsToggleRow: View {
    public let icon: String?
    public let title: String
    public let subtitle: String?
    @Binding public var isOn: Bool
    public let disabled: Bool
    public let colors: ReChordColors

    public init(
        icon: String? = nil,
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        disabled: Bool = false,
        colors: ReChordColors
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.disabled = disabled
        self.colors = colors
    }

    public var body: some View {
        HStack(spacing: 14) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                    .frame(width: 22, height: 22, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(2)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(4)
                }
            }

            Spacer(minLength: 10)

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .tint(colors.isDark ? Color(white: 0.45) : .black)
                .disabled(disabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .opacity(disabled ? 0.45 : 1.0)
    }
}

private struct ReChordSettingsSearchField: View {
    @Binding var query: String
    let colors: ReChordColors

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
            TextField(ReChordL10n.string("settings_search_hint", fallback: "Search settings"), text: $query)
                .font(.system(size: 15))
                .foregroundStyle(colors.onBackground)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ReChordL10n.string("clear_search", fallback: "Clear search"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
    }
}

// MARK: - Pinned Live Audio Fidelity Card (Upstream v1.32.0 SettingsAudioSections.kt Parity)

private struct LiveAudioFidelityCard: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors
    let onTapPipeline: () -> Void

    private var hasActiveTrack: Bool {
        player.currentSong != nil
    }

    private var assessment: AudioFidelity.Assessment {
        player.fidelityAssessment
    }

    private var routeLabel: String {
        switch player.activeFormat.routeKind {
        case .usbDAC: return "USB DAC"
        case .wiredHeadphones: return "Wired"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .speaker:
            return ReChordAudioOutputLabels.currentFormFactor == .pad ? "iPad Speaker" : "iPhone Speaker"
        case .unknown: return "Audio Output"
        }
    }

    private var accentColor: Color {
        guard hasActiveTrack else { return colors.onSurfaceVariant }
        if assessment.isBitPerfectCandidate || assessment.score >= 95 {
            return ReChordPalette.verifiedGreen
        }
        if assessment.score >= 80 {
            return colors.primary
        }
        return Color.orange
    }

    private var summarySubtitle: String {
        guard hasActiveTrack else {
            return ReChordL10n.string(
                "live_audio_fidelity_idle",
                fallback: "Play a track to see live score"
            )
        }
        if let topDeduction = assessment.deductions.first {
            return "\(topDeduction.label) (-\(topDeduction.points))"
        }
        return assessment.verificationDetail
    }

    var body: some View {
        Button(action: onTapPipeline) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(colors.outline, lineWidth: 3)
                            .frame(width: 46, height: 46)
                        if hasActiveTrack {
                            Circle()
                                .trim(from: 0, to: CGFloat(max(0, min(100, assessment.score))) / 100.0)
                                .stroke(accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 46, height: 46)
                        }
                        Text(hasActiveTrack ? "\(assessment.score)" : "—")
                            .font(.system(size: 15, weight: .bold).monospacedDigit())
                            .foregroundStyle(colors.onBackground)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(ReChordL10n.string("live_audio_fidelity_title", fallback: "Audio Fidelity"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                            if hasActiveTrack {
                                Text(assessment.grade)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(accentColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(accentColor.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(summarySubtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                }

                HStack(spacing: 8) {
                    Label(routeLabel, systemImage: player.activeFormat.routeKind == .usbDAC ? "cable.connector" : "speaker.wave.2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(colors.surfaceVariant, in: Capsule())

                    if player.isEffectivePurePathActive {
                        Label(
                            player.isAutoUsbPurePathActive ? "USB Pure Path" : "Pure Path",
                            systemImage: "waveform"
                        )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ReChordPalette.verifiedGreen)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(ReChordPalette.verifiedGreen.opacity(0.14), in: Capsule())
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint(
            ReChordL10n.string("live_audio_fidelity_tap_details", fallback: "Tap to inspect full audio pipeline")
        )
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }
}

// MARK: - Dedicated USB & DAC Audio Subpage (Upstream v1.32.0 SettingsAudioSections.kt Parity)

private struct UsbDacAudioSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                LiveAudioFidelityCard(player: player, colors: colors) {
                    showPipeline = true
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"),
                    footer: ReChordL10n.string(
                        "usb_dac_audio_footer",
                        fallback: "Pure Path connects CoreAudio directly to your USB DAC without software EQ or mixing. For full headroom, classify your USB DAC as \"Other Device\" in iOS Settings → Sounds & Haptics → Headphone Safety."
                    ),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "cable.connector.horizontal",
                        title: ReChordL10n.string("usb_dac_auto_pure_path", fallback: "Auto Pure Path on USB DAC"),
                        subtitle: ReChordL10n.string(
                            "usb_dac_auto_pure_path_subtitle",
                            fallback: "Automatically bypass EQ & effects on USB DACs while keeping them for Bluetooth & speakers"
                        ),
                        isOn: Binding(
                            get: { player.settings.usbDacAutoPurePath },
                            set: {
                                player.settings.usbDacAutoPurePath = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "waveform",
                        title: "Pure Path (Always Bypass DSP)",
                        subtitle: "Bypass all software DSP stages on every output",
                        isOn: Binding(
                            get: { player.settings.purePathBitPerfect },
                            set: {
                                player.settings.purePathBitPerfect = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "cable.connector",
                        title: ReChordL10n.string("bit_perfect_action_match_dac_rate", fallback: "Match DAC sample rate"),
                        subtitle: ReChordL10n.string(
                            "match_dac_sample_rate_subtitle",
                            fallback: "Match USB DAC hardware clock to track sample rate"
                        ),
                        isOn: Binding(
                            get: { player.settings.nativeSampleRateMatching },
                            set: {
                                player.settings.nativeSampleRateMatching = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "cpu",
                        title: "USB only · DSD over PCM (DoP)",
                        subtitle: "Encapsulate DSD streams for compatible USB DACs (requires 100% volume)",
                        isOn: Binding(
                            get: { player.settings.enableDoP },
                            set: {
                                player.settings.enableDoP = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"))
    }
}

// MARK: - Category 2: Playback (Android SettingsAudioSections.kt v1.32.0 Parity)

private struct PlaybackSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showEqualizer: Bool
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var usbDacStatusValue: String {
        if player.settings.purePathBitPerfect {
            return "Pure Path"
        }
        if player.isAutoUsbPurePathActive {
            return "USB Pure Path"
        }
        if player.settings.usbDacAutoPurePath {
            return "Auto USB"
        }
        if player.settings.nativeSampleRateMatching {
            return "Native Rate"
        }
        return "Standard"
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                // Pinned live Audio Fidelity card at top of Playback
                LiveAudioFidelityCard(player: player, colors: colors) {
                    showPipeline = true
                }

                // Group 1: Audio Output
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_audio_output", fallback: "Audio Output"),
                    colors: colors
                ) {
                    NavigationLink {
                        UsbDacAudioSettingsSubmenu(player: player, showPipeline: $showPipeline)
                    } label: {
                        ReChordSettingsRow(
                            icon: "cable.connector",
                            title: ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"),
                            subtitle: ReChordL10n.string(
                                "usb_dac_audio_subtitle",
                                fallback: "Pure Path, native sample-rate matching, and DSD over PCM"
                            ),
                            value: usbDacStatusValue,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    Button {
                        showPipeline = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "waveform.path.ecg",
                            title: "Audio Pipeline Diagnostics",
                            value: player.currentSong != nil ? "\(player.fidelityAssessment.score)/100" : "Idle",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Group 2: Sound & Effects
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_sound_effects", fallback: "Sound & Effects"),
                    colors: colors
                ) {
                    NavigationLink {
                        ReplayGainModePickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "speaker.wave.2",
                            title: "ReplayGain",
                            subtitle: player.isEffectivePurePathActive
                                ? (player.isAutoUsbPurePathActive ? "Auto-bypassed on USB DAC" : "Bypassed while Pure Path is active")
                                : "Balance loudness across tracks and albums",
                            value: player.settings.replayGainMode.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(player.isEffectivePurePathActive)
                    .opacity(player.isEffectivePurePathActive ? 0.45 : 1.0)

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "waveform.badge.magnifyingglass",
                        title: "Audio Normalization",
                        subtitle: "Keep perceived volume steady across mixed playlists",
                        isOn: Binding(
                            get: { player.settings.audioNormalization },
                            set: {
                                player.settings.audioNormalization = $0
                                player.syncDspSettings()
                            }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    Button {
                        showEqualizer = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "slider.vertical.3",
                            title: "12-Band Equalizer & Tone Pad",
                            value: player.activeEqualizerStatusLabel,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Group 3: Transitions
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_transitions", fallback: "Transitions"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "link",
                        title: "Gapless Playback",
                        subtitle: "Seamless transitions across live albums and continuous mixes",
                        isOn: Binding(
                            get: { player.settings.gaplessPlayback },
                            set: { player.settings.gaplessPlayback = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "forward.end",
                        title: "Skip Silence",
                        subtitle: "Trim extended silent intros and outros",
                        isOn: Binding(
                            get: { player.settings.skipSilence },
                            set: {
                                player.settings.skipSilence = $0
                                player.syncDspSettings()
                            }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "waveform.path",
                        title: "Playback Fade",
                        subtitle: "Smooth short fade when starting or pausing playback",
                        isOn: Binding(
                            get: { player.settings.playbackFade },
                            set: { player.settings.playbackFade = $0 }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Crossfade", systemImage: "shuffle.circle")
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Text(player.settings.crossfadeSeconds == 0 ? "Off" : "\(Int(player.settings.crossfadeSeconds))s")
                                .font(.system(size: 15).monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Slider(
                            value: Binding(
                                get: { player.settings.crossfadeSeconds },
                                set: {
                                    player.settings.crossfadeSeconds = $0.rounded()
                                    player.syncDspSettings()
                                }
                            ),
                            in: 0...12,
                            step: 1
                        )
                        .tint(colors.primary)
                        .disabled(player.isEffectivePurePathActive)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .opacity(player.isEffectivePurePathActive ? 0.45 : 1.0)
                }

                // Group 4: Queue & Behavior
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_queue_behavior", fallback: "Queue & Behavior"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "shuffle",
                        title: "Play Resets Shuffle",
                        subtitle: "Turn shuffle off when starting a specific track or album",
                        isOn: Binding(
                            get: { player.settings.playResetsShuffle },
                            set: { player.settings.playResetsShuffle = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "square.stack",
                        title: "Continue to Next Album",
                        subtitle: "Automatically queue the next album when the current one finishes",
                        isOn: Binding(
                            get: { player.settings.continueNextAlbum },
                            set: { player.settings.continueNextAlbum = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "moon.zzz",
                        title: "Sleep Timer Fade Out",
                        subtitle: "Gently lower volume before pausing when Sleep Timer ends",
                        isOn: Binding(
                            get: { player.settings.sleepTimerFadeOut },
                            set: { player.settings.sleepTimerFadeOut = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("playback", fallback: "Playback"))
    }
}

private struct ReplayGainModePickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "ReplayGain Mode", colors: colors) {
                    ForEach(Array(ReplayGainMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            player.settings.replayGainMode = mode
                            player.syncDspSettings()
                        } label: {
                            HStack {
                                Text(mode.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if player.settings.replayGainMode == mode {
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

                ReChordSettingsGroup(
                    header: "Gain & Headroom",
                    footer: "Preamp shifts target loudness for ReplayGain tracks. Prevent Clipping limits positive gain using peak metadata.",
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Preamp")
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Text(String(format: "%+.1f dB", player.settings.replayGainPreampDb))
                                .font(.system(size: 15).monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Slider(
                            value: Binding(
                                get: { player.settings.replayGainPreampDb },
                                set: {
                                    player.settings.replayGainPreampDb = ($0 * 2).rounded() / 2
                                    player.syncDspSettings()
                                }
                            ),
                            in: -6.0...6.0,
                            step: 0.5
                        )
                        .tint(colors.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    ReChordRowDivider(startInset: 16, colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "shield.lefthalf.filled",
                        title: "Prevent Clipping",
                        subtitle: "Protect dynamic peaks from digital distortion",
                        isOn: Binding(
                            get: { player.settings.replayGainPreventClipping },
                            set: {
                                player.settings.replayGainPreventClipping = $0
                                player.syncDspSettings()
                            }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("ReplayGain")
    }
}

// MARK: - Category 4: Appearance (Theme + Now Playing Skins & Finishes + Player Chrome)

private struct AppearanceSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showLayoutPicker = false

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Theme", colors: colors) {
                    ForEach(Array(AppThemePreference.allCases.enumerated()), id: \.element.id) { idx, theme in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            player.settings.preferredTheme = theme
                        } label: {
                            HStack {
                                Text(theme.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if player.settings.preferredTheme == theme {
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

                // Visual Now Playing Layout Picker (Default / Vinyl / Poster / Tape deck)
                ReChordSettingsGroup(header: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"), colors: colors) {
                    Button {
                        showLayoutPicker = true
                    } label: {
                        ReChordSettingsRow(
                            icon: skinIcon(player.settings.nowPlayingSkin),
                            title: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"),
                            subtitle: skinSubtitle(player.settings.nowPlayingSkin),
                            value: player.settings.nowPlayingSkin.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Vinyl, Poster & Tape Deck Customization
                ReChordSettingsGroup(header: "Skin Finishes", colors: colors) {
                    NavigationLink {
                        VinylAppearanceEditorView(
                            settings: player.settings,
                            song: player.currentSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "opticaldisc",
                            title: ReChordL10n.string("vinyl_appearance", fallback: "Vinyl appearance"),
                            value: player.settings.vinylCustomColorHex != nil ? "Custom" : player.settings.vinylFinish.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        TapeDeckAppearanceEditorView(
                            settings: player.settings,
                            song: player.currentSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "recordingtape",
                            title: ReChordL10n.string("tape_deck_appearance", fallback: "Tape deck appearance"),
                            value: player.settings.tapeDeckCustomColorHex != nil ? "Custom" : player.settings.tapeDeckFinish.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        SpeakerAppearanceEditorView(
                            settings: player.settings,
                            song: player.currentSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "hifispeaker",
                            title: ReChordL10n.string("speaker_appearance", fallback: "Speaker appearance"),
                            value: player.settings.speakerConeFinish.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "waveform.path",
                        title: "Poster Rim Visualizer",
                        subtitle: "Show live spectrum bars along the curved Poster edge",
                        isOn: Binding(
                            get: { player.settings.posterVisualizer },
                            set: { player.settings.posterVisualizer = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "text.bubble",
                        title: "Poster Interactive Lyrics",
                        subtitle: "Show live synced lyrics directly beneath the curved Poster artwork",
                        isOn: Binding(
                            get: { player.settings.posterInteractiveLyrics },
                            set: { player.settings.posterInteractiveLyrics = $0 }
                        ),
                        colors: colors
                    )
                    if player.settings.appMode != .localOnly {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "sparkles.tv",
                            title: ReChordL10n.string("poster_animated_artwork", fallback: "Animated artwork on Poster"),
                            subtitle: ReChordL10n.string(
                                "poster_animated_artwork_subtitle",
                                fallback: "Show looping motion artwork inside the curved Poster frame"
                            ),
                            isOn: Binding(
                                get: { player.settings.animatedCoverArt && player.settings.posterAnimatedArtwork },
                                set: { player.settings.posterAnimatedArtwork = $0 }
                            ),
                            colors: colors
                        )
                        .disabled(!player.settings.animatedCoverArt)
                        .opacity(player.settings.animatedCoverArt ? 1.0 : 0.45)
                    }
                }

                // Lyrics Customization
                ReChordSettingsGroup(header: "Lyrics", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "captions.bubble",
                        title: "Synced Lyrics",
                        subtitle: "Fetch and synchronize time-stamped lyrics during playback",
                        isOn: Binding(
                            get: { player.settings.syncedLyricsEnabled },
                            set: { player.settings.syncedLyricsEnabled = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        LyricsStylePickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "quote.bubble",
                            title: "Lyrics Style",
                            value: player.settings.lyricsStyle.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "eye.slash",
                        title: "Hide Lyrics Preview",
                        subtitle: "Hide the inline live lyric line in Now Playing",
                        isOn: Binding(
                            get: { player.settings.hideLyricsPreview },
                            set: { player.settings.hideLyricsPreview = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "drop",
                        title: "Blur Unfocused Lyrics",
                        subtitle: "Softly defocus surrounding lines in full-screen synced lyrics",
                        isOn: Binding(
                            get: { player.settings.blurUnfocusedLyrics },
                            set: { player.settings.blurUnfocusedLyrics = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "character.book.closed",
                        title: ReChordL10n.string("auto_romanize_lyrics", fallback: "Auto-romanize lyrics"),
                        subtitle: ReChordL10n.string(
                            "auto_romanize_lyrics_subtitle",
                            fallback: "Automatically show romanized pronunciation for non-Latin lyrics"
                        ),
                        isOn: Binding(
                            get: { player.settings.autoRomanizeLyrics },
                            set: { player.settings.autoRomanizeLyrics = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "arrow.up.arrow.down",
                        title: ReChordL10n.string("swap_translated_lyrics", fallback: "Swap translated lyrics"),
                        subtitle: ReChordL10n.string(
                            "swap_translated_lyrics_subtitle",
                            fallback: "Show translated or romanized lyrics as the main text with the original underneath"
                        ),
                        isOn: Binding(
                            get: { player.settings.swapTranslatedLyrics },
                            set: { player.settings.swapTranslatedLyrics = $0 }
                        ),
                        colors: colors
                    )
                }

                // Player Chrome options (Android Appearance toggles)
                ReChordSettingsGroup(header: "Now Playing Display", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "photo.fill",
                        title: ReChordL10n.string("full_screen_cover_art", fallback: "Full-screen cover art"),
                        subtitle: ReChordL10n.string(
                            "full_screen_cover_art_subtitle",
                            fallback: "Stretch album artwork edge-to-edge in Now Playing"
                        ),
                        isOn: Binding(
                            get: { player.settings.fullBleedArtwork },
                            set: { player.settings.fullBleedArtwork = $0 }
                        ),
                        colors: colors
                    )
                    if !player.settings.fullBleedArtwork {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "aspectratio",
                            title: ReChordL10n.string("native_aspect_cover_art", fallback: "Original cover aspect ratio"),
                            subtitle: ReChordL10n.string(
                                "native_aspect_cover_art_subtitle",
                                fallback: "Show non-square artwork in its original shape on the Default layout"
                            ),
                            isOn: Binding(
                                get: { player.settings.nativeAspectArtwork },
                                set: { player.settings.nativeAspectArtwork = $0 }
                            ),
                            colors: colors
                        )
                    }
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "rectangle.portrait.tophalf.inset.filled",
                        title: ReChordL10n.string("full_screen_detail_cover", fallback: "Full-screen detail cover"),
                        subtitle: ReChordL10n.string(
                            "full_screen_detail_cover_subtitle",
                            fallback: "Stretch cover artwork edge-to-edge on album, artist, and folder pages"
                        ),
                        isOn: Binding(
                            get: { player.settings.fullBleedDetailArtwork },
                            set: { player.settings.fullBleedDetailArtwork = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "circle.hexagongrid.fill",
                        title: ReChordL10n.string("detail_mesh_background", fallback: "Artwork mesh background"),
                        subtitle: ReChordL10n.string(
                            "detail_mesh_background_subtitle",
                            fallback: "Use Now Playing's multi-color artwork mesh behind album and artist pages"
                        ),
                        isOn: Binding(
                            get: { player.settings.detailMeshBackground },
                            set: { player.settings.detailMeshBackground = $0 }
                        ),
                        colors: colors
                    )
                    if player.settings.appMode != .localOnly {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "play.square.stack",
                            title: ReChordL10n.string("animated_cover_art", fallback: "Animated cover art"),
                            subtitle: ReChordL10n.string(
                                "animated_cover_art_subtitle",
                                fallback: "Loop motion artwork when available on Default and Poster skins"
                            ),
                            isOn: Binding(
                                get: { player.settings.animatedCoverArt },
                                set: { player.settings.animatedCoverArt = $0 }
                            ),
                            colors: colors
                        )
                        if player.settings.animatedCoverArt {
                            ReChordSettingsSubRow(
                                icon: "cellularbars",
                                title: ReChordL10n.string("animated_cover_cellular", fallback: "Load on mobile data"),
                                isOn: Binding(
                                    get: { player.settings.canvasOverCellular },
                                    set: { player.settings.canvasOverCellular = $0 }
                                ),
                                colors: colors
                            )
                        }
                    }
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "paintpalette",
                        title: "Dynamic Artwork Backdrop",
                        subtitle: "Derive dark player backdrop tones from active album cover",
                        isOn: Binding(
                            get: { player.settings.dynamicArtworkTint },
                            set: { player.settings.dynamicArtworkTint = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "speaker.slash",
                        title: "Hide Volume Bar",
                        subtitle: "Hide the volume slider row and center transport controls",
                        isOn: Binding(
                            get: { player.settings.hideVolumeBar },
                            set: { player.settings.hideVolumeBar = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "clock",
                        title: "Show Total Duration",
                        subtitle: "Show track length instead of remaining countdown",
                        isOn: Binding(
                            get: { player.settings.showTotalDuration },
                            set: { player.settings.showTotalDuration = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "rectangle.topthird.inset.filled",
                        title: "Hide Status Bar in Player",
                        subtitle: "Full-bleed immersive Now Playing view",
                        isOn: Binding(
                            get: { player.settings.hideStatusBarInPlayer },
                            set: { player.settings.hideStatusBarInPlayer = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Appearance")
        .sheet(isPresented: $showLayoutPicker) {
            NowPlayingLayoutPickerView(
                player: player,
                openedFromSettings: true
            ) { chosen in
                player.settings.nowPlayingSkin = chosen
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
        }
    }

    private func skinIcon(_ skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return "square.inset.filled"
        case .vinyl: return "opticaldisc"
        case .poster: return "photo"
        case .tapeDeck: return "recordingtape"
        case .speaker: return "hifispeaker"
        }
    }

    private func skinSubtitle(_ skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return "Full artwork with dynamic backdrop"
        case .vinyl: return "Spinning record platter & turntable tonearm"
        case .poster: return "Full-bleed curved cover with rim visualizer"
        case .tapeDeck: return "Open reel-to-reel deck with magnetic tape transport"
        case .speaker: return "Acoustic driver with live bass excursion & curved arc"
        }
    }
}

private struct LyricsStylePickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(header: "Synced Lyrics Animation", colors: colors) {
                ForEach(Array(LyricsStyle.allCases.enumerated()), id: \.element.id) { idx, style in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        player.settings.lyricsStyle = style
                    } label: {
                        HStack {
                            Text(style.displayName)
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            if player.settings.lyricsStyle == style {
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
        .navigationTitle("Lyrics Style")
    }
}

// MARK: - Category 5: Performance

private struct PerformanceSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: "Motion & Rendering",
                    footer: "High-Performance Mode simplifies player backdrops and pauses continuous reel/vinyl motion for maximum battery life.",
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "bolt",
                        title: "High-Performance Mode",
                        subtitle: "Prefer lightweight surfaces and low power draw",
                        isOn: Binding(
                            get: { player.settings.highPerformanceMode },
                            set: { player.settings.highPerformanceMode = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "circle.dotted",
                        title: "Reduce Dynamic Blur",
                        subtitle: "Use clean gradients instead of multi-point mesh blur",
                        isOn: Binding(
                            get: { player.settings.reduceDynamicBlur },
                            set: { player.settings.reduceDynamicBlur = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "figure.walk.motion",
                        title: "Reduce Animations",
                        subtitle: "Minimize spring transitions and platter spin",
                        isOn: Binding(
                            get: { player.settings.reduceAnimation },
                            set: { player.settings.reduceAnimation = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Streaming", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "forward.frame",
                        title: "Preload Next Track",
                        subtitle: "Warm up the next queued track for instant skip & gapless handoff",
                        isOn: Binding(
                            get: { player.settings.preloadNextTrack },
                            set: { player.settings.preloadNextTrack = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Performance")
    }
}

// MARK: - Category 6: Local Music (Android SettingsLocalMusicSection Parity)

private struct LocalMusicSettingsSubmenu: View {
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

private struct YourDataSettingsSubmenu: View {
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

private struct ReChordCreditEntry: Identifiable {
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

private struct AboutAndCreditsSettingsSubmenu: View {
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
