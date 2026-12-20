// ReChordUI — Settings Hub & Submenus (Android SettingsSheet.kt, SettingsPrimitives.kt, SettingsChoicePages.kt parity).
// Strict monochrome inset-card grammar across Light / Dark / AMOLED Black.
// Retains Android's EXACT top hub ordering and EXACT 12 SettingsCategory order.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Network
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

private enum ActiveNetworkKind: Sendable {
    case wifi
    case cellular
    case unknown
}

private final class PathMonitorBox: @unchecked Sendable {
    let monitor = NWPathMonitor()
}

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
    @State private var activeNetworkKind: ActiveNetworkKind = .unknown
    @State private var remoteLibraries: RemoteLibraryStore
    @State private var statsStore: ListeningStatsStore
    @State private var listenTogether: ListenTogetherStore

    public init(
        player: ReChordPlayerEngine,
        online: OnlineMusicStore,
        library: LocalLibraryStore? = nil,
        stats: ListeningStatsStore? = nil,
        remoteLibraries: RemoteLibraryStore? = nil,
        listenTogether: ListenTogetherStore? = nil,
        showDoneButton: Bool = false
    ) {
        self.player = player
        self.online = online
        self.library = library
        self.showDoneButton = showDoneButton
        _statsStore = State(initialValue: stats ?? ListeningStatsStore())
        _remoteLibraries = State(initialValue: remoteLibraries ?? RemoteLibraryStore())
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
                    if matches("App mode", "App Mode", "Online", "Local only", "Local Only", "Offline", "Mode", "Streaming") {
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
                    if matches("Support the developer", "Support", "Developer", "Coffee", "Buy me a coffee", "Donate", "Tip") {
                        ReChordSettingsGroup(colors: colors) {
                            if let supportURL = URL(string: "https://buymeacoffee.com/dabestakoh") {
                                Link(destination: supportURL) {
                                    ReChordSettingsRow(
                                        icon: "heart",
                                        title: "Support the developer",
                                        subtitle: "Buy me a coffee",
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
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                if showDoneButton {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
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
            .task {
                await monitorNetworkInterface()
            }
        }
        .tint(colors.primary)
    }

    private func monitorNetworkInterface() async {
        let stream = AsyncStream<ActiveNetworkKind> { continuation in
            let box = PathMonitorBox()
            box.monitor.pathUpdateHandler = { path in
                if path.usesInterfaceType(.cellular) {
                    continuation.yield(.cellular)
                } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                    continuation.yield(.wifi)
                } else {
                    continuation.yield(.unknown)
                }
            }
            box.monitor.start(queue: DispatchQueue(label: "rechord.settings.network"))
            continuation.onTermination = { _ in
                box.monitor.cancel()
            }
        }
        for await kind in stream {
            activeNetworkKind = kind
        }
    }

    // MARK: - Top Hub: App Mode Card (Android SettingsSheet.kt parity)

    private var appModeCard: some View {
        ReChordSettingsGroup(topSpacing: 16, colors: colors) {
            VStack(spacing: 0) {
                ReChordSettingsRow(
                    icon: "slider.horizontal.3",
                    title: "App mode",
                    subtitle: "Choose between online streaming with local music, or local files only",
                    colors: colors
                )
                HStack(spacing: 4) {
                    ForEach(AppMode.allCases) { mode in
                        let selected = player.settings.appMode == mode
                        let labelText = mode == .localOnly ? "Local only" : "Online & Local"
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
        let showAccount = matches("Account & Integrations", "Account", "YouTube", "ListenBrainz", "Scrobbling", "Discord", "Integrations")
        let showParty = !isLocalOnly && matches("Listen Together", "Jam", "Party", "Sync", "Friends")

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
                            title: "Account & Integrations",
                            subtitle: isLocalOnly
                                ? "ListenBrainz"
                                : (online.isSignedInToYouTube ? (online.activeAccountDisplayName ?? "Signed in") : "Not signed in"),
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
                        ListenTogetherView(store: listenTogether, player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "person.2",
                            title: "Listen Together",
                            subtitle: inListenTogetherParty
                                ? "In party · \(listenTogether.party.roomCode)"
                                : "Share a code and play the same music, in time",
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
        let showSources = matches(groupHeader, "Sources", "Source", "Add-ons", "Addons", "Bulk", "Import", "WebDAV", "SMB", "Lossless")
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
                            player: player
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "puzzlepiece.extension",
                            title: "Sources",
                            subtitle: isLocalOnly
                                ? "WebDAV · SMB"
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
                            badge: activeNetworkKind == .wifi ? "In Use" : nil,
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
                            badge: activeNetworkKind == .cellular ? "In Use" : nil,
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
        if !isLocalOnly && matches("Downloads", "Offline", "Wi-Fi", "Auto-Download") {
            list.append(CategoryRowEntry(id: "downloads", view: AnyView(
                NavigationLink {
                    DownloadsSettingsSubmenu(player: player, online: online)
                } label: {
                    ReChordSettingsRow(
                        icon: "arrow.down.circle",
                        title: "Downloads",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 2. Playback
        if matches("Playback", "Pure Path", "USB", "DAC", "DoP", "ReplayGain", "Preamp", "Clipping", "Crossfade", "Gapless", "Skip Silence", "Shuffle", "Fade", "Sleep Timer", "Equalizer", "EQ") {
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
                        title: "Playback",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 3. Content Preferences (hidden in Local Only)
        if !isLocalOnly && matches("Content Preferences", "Content", "Region", "Explicit", "Audio Only", "Videos", "Thumbnails") {
            list.append(CategoryRowEntry(id: "content", view: AnyView(
                NavigationLink {
                    ContentPreferencesSettingsSubmenu(settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "film",
                        title: "Content Preferences",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 4. Appearance
        if matches("Appearance", "Theme", "AMOLED", "Light", "Dark", "Skin", "Now Playing", "Vinyl", "Whole Disc", "Poster", "Tape Deck", "Lyrics", "Blur", "Volume Bar", "Status Bar", "Visualizer") {
            list.append(CategoryRowEntry(id: "appearance", view: AnyView(
                NavigationLink {
                    AppearanceSettingsSubmenu(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "circle.lefthalf.filled",
                        title: "Appearance",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 5. Performance
        if matches("Performance", "120Hz", "Blur", "Animation", "Preload", "Battery") {
            list.append(CategoryRowEntry(id: "performance", view: AnyView(
                NavigationLink {
                    PerformanceSettingsSubmenu(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "bolt",
                        title: "Performance",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 6. Local Music
        if matches("Local Music", "Folders", "FLAC", "Hi-Res", "Hub", "Tabs", "Articles", "Scan", "Clear Index") {
            list.append(CategoryRowEntry(id: "local", view: AnyView(
                NavigationLink {
                    LocalMusicSettingsSubmenu(library: library, settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "music.note.house",
                        title: "Local Music",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 7. Storage
        if matches("Storage", "Cache", "Artwork", "Disk", "Clear") {
            list.append(CategoryRowEntry(id: "storage", view: AnyView(
                NavigationLink {
                    StorageSettingsSubmenu(settings: player.settings, online: online)
                } label: {
                    ReChordSettingsRow(
                        icon: "internaldrive",
                        title: "Storage",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 8. Your Data
        if matches("Your Data", "Replay", "Stats", "History", "Backup", "Restore") {
            list.append(CategoryRowEntry(id: "data", view: AnyView(
                NavigationLink {
                    YourDataSettingsSubmenu(player: player, online: online, stats: statsStore)
                } label: {
                    ReChordSettingsRow(
                        icon: "chart.bar",
                        title: "Your Data",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 9. Miscellaneous
        if matches("Miscellaneous", "Misc", "Keep Screen On", "Nerd Stats", "Haptic", "Swipe", "Queue", "Repeat", "Status") {
            list.append(CategoryRowEntry(id: "misc", view: AnyView(
                NavigationLink {
                    MiscellaneousSettingsSubmenu(settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "ellipsis.circle",
                        title: "Miscellaneous",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 10. Diagnostics
        if matches("Diagnostics", "Logs", "MetricKit", "Crash", "Telemetry", "Report") {
            list.append(CategoryRowEntry(id: "diagnostics", view: AnyView(
                NavigationLink {
                    DiagnosticsSettingsSubmenu(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "stethoscope",
                        title: "Diagnostics",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 11. Language
        if matches("Language", "Locale", "Translation") {
            list.append(CategoryRowEntry(id: "language", view: AnyView(
                NavigationLink {
                    LanguageSettingsSubmenu(settings: player.settings)
                } label: {
                    ReChordSettingsRow(
                        icon: "globe",
                        title: "Language",
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            )))
        }

        // 12. Credits
        if matches("Credits", "About", "GitHub", "Version", "License") {
            list.append(CategoryRowEntry(id: "credits", view: AnyView(
                NavigationLink {
                    AboutAndCreditsSettingsSubmenu()
                } label: {
                    ReChordSettingsRow(
                        icon: "person.2",
                        title: "Credits",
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
            Text("ReChord Unofficial 1.30.1")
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

            Spacer(minLength: 8)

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

            Toggle("", isOn: $isOn)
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

            Toggle("", isOn: $isOn)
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
            TextField("Search settings", text: $query)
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

// MARK: - Submenu: Account & Integrations

private struct AccountAndIntegrationsSettingsView: View {
    let online: OnlineMusicStore
    let settings: AppSettings
    @Binding var showSignIn: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "YouTube Music", colors: colors) {
                    if online.isSignedInToYouTube {
                        ReChordSettingsRow(
                            icon: "checkmark.seal",
                            title: "YouTube Music",
                            subtitle: "Signed in via Keychain session",
                            badge: "Active",
                            colors: colors
                        )
                        ReChordRowDivider(colors: colors)
                        Button {
                            Task { await online.saveYouTubeCookie(nil) }
                        } label: {
                            Text("Sign Out")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(ReChordPalette.accentRed)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            showSignIn = true
                        } label: {
                            ReChordSettingsRow(
                                icon: "person.crop.circle.badge.plus",
                                title: "Sign In to YouTube Music",
                                subtitle: "Sync Home mixes, Liked Songs, and playlists",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                ReChordSettingsGroup(header: "Scrobbling", colors: colors) {
                    NavigationLink {
                        ListenBrainzSettingsView()
                    } label: {
                        ReChordSettingsRow(
                            icon: "waveform.path.ecg",
                            title: "ListenBrainz",
                            subtitle: "Private listen history & offline retry outbox",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "person",
                        title: "Scrobble Primary Artist Only",
                        subtitle: "Strip featured collaborators when submitting listens",
                        isOn: Binding(
                            get: { settings.scrobblePrimaryArtistOnly },
                            set: { settings.scrobblePrimaryArtistOnly = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Account & Integrations")
    }
}

// MARK: - Category 2: Playback (Android SettingsAudioSections.kt Parity)

private struct PlaybackSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showEqualizer: Bool
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: "CoreAudio & USB DAC",
                    footer: "Pure Path bypasses software EQ and ReplayGain so iOS CoreAudio delivers uncolored PCM to external USB-C / Lightning DACs.",
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "waveform",
                        title: "Pure Path (Bit-Perfect Bypass)",
                        subtitle: "Bypass all software DSP stages",
                        isOn: Binding(
                            get: { player.settings.purePathBitPerfect },
                            set: {
                                player.settings.purePathBitPerfect = $0
                                player.syncDspSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "cable.connector",
                        title: "USB only · Native Sample-Rate Matching",
                        subtitle: "Match USB DAC hardware clock to track sample rate",
                        isOn: Binding(
                            get: { player.settings.nativeSampleRateMatching },
                            set: { player.settings.nativeSampleRateMatching = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "cpu",
                        title: "USB only · DSD over PCM (DoP)",
                        subtitle: "Encapsulate DSD streams for compatible USB DACs",
                        isOn: Binding(
                            get: { player.settings.enableDoP },
                            set: { player.settings.enableDoP = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Sound Processing", colors: colors) {
                    NavigationLink {
                        ReplayGainModePickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "speaker.wave.2",
                            title: "ReplayGain",
                            subtitle: player.settings.purePathBitPerfect
                                ? "Bypassed while Pure Path is active"
                                : "Balance loudness across tracks and albums",
                            value: player.settings.replayGainMode.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(player.settings.purePathBitPerfect)
                    .opacity(player.settings.purePathBitPerfect ? 0.45 : 1.0)

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "waveform.badge.magnifyingglass",
                        title: "Audio Normalization",
                        subtitle: "Keep perceived volume steady across mixed playlists",
                        isOn: Binding(
                            get: { player.settings.audioNormalization },
                            set: { player.settings.audioNormalization = $0 }
                        ),
                        disabled: player.settings.purePathBitPerfect,
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    Button {
                        showEqualizer = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "slider.vertical.3",
                            title: "12-Band Equalizer & Tone Pad",
                            value: player.settings.activeEqualizerLabel,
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
                            value: "\(player.fidelityAssessment.score)/100",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                ReChordSettingsGroup(header: "Transitions", colors: colors) {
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
                            set: { player.settings.skipSilence = $0 }
                        ),
                        disabled: player.settings.purePathBitPerfect,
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
                        disabled: player.settings.purePathBitPerfect,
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
                        .disabled(player.settings.purePathBitPerfect)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .opacity(player.settings.purePathBitPerfect ? 0.45 : 1.0)
                }

                ReChordSettingsGroup(header: "Queue & Behavior", colors: colors) {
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
        .navigationTitle("Playback")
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

                // Visual Now Playing Layout Selector (Default / Vinyl / Poster / Tape Deck)
                ReChordSettingsGroup(header: "Now Playing Layout", colors: colors) {
                    ForEach(Array(NowPlayingSkin.allCases.enumerated()), id: \.element.id) { idx, skin in
                        if idx > 0 {
                            ReChordRowDivider(colors: colors)
                        }
                        Button {
                            player.settings.nowPlayingSkin = skin
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: skinIcon(skin))
                                    .font(.system(size: 18))
                                    .foregroundStyle(colors.onBackground)
                                    .frame(width: 22, height: 22)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(skin.displayName)
                                        .font(.system(size: 16))
                                        .foregroundStyle(colors.onBackground)
                                    Text(skinSubtitle(skin))
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                Spacer()
                                if player.settings.nowPlayingSkin == skin {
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

                // Vinyl, Poster & Tape Deck Customization
                ReChordSettingsGroup(header: "Skin Finishes", colors: colors) {
                    NavigationLink {
                        VinylFinishPickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "opticaldisc",
                            title: "Vinyl Appearance",
                            value: player.settings.vinylFinish.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        TapeDeckFinishPickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "recordingtape",
                            title: "Tape Deck Appearance",
                            value: player.settings.tapeDeckFinish.displayName,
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
                }

                // Player Chrome options (Android Appearance toggles)
                ReChordSettingsGroup(header: "Now Playing Display", colors: colors) {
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
    }

    private func skinIcon(_ skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return "square.inset.filled"
        case .vinyl: return "opticaldisc"
        case .poster: return "photo"
        case .tapeDeck: return "recordingtape"
        }
    }

    private func skinSubtitle(_ skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return "Full artwork with dynamic backdrop"
        case .vinyl: return "Spinning record platter & turntable tonearm"
        case .poster: return "Full-bleed curved cover with rim visualizer"
        case .tapeDeck: return "Open reel-to-reel deck with magnetic tape transport"
        }
    }
}

private struct VinylFinishPickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                VinylSkinView(
                    song: player.currentSong,
                    isPlaying: true,
                    finish: player.settings.vinylFinish,
                    reduceAnimation: player.settings.reduceAnimation,
                    wholeDisc: player.settings.vinylFullDisc
                )
                .frame(height: 220)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(white: 0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 12)

                ReChordSettingsGroup(header: "Platter Framing", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "circle.dashed",
                        title: "Show Whole Disc",
                        subtitle: "Fit the complete vinyl platter on screen instead of edge-cropped",
                        isOn: Binding(
                            get: { player.settings.vinylFullDisc },
                            set: { player.settings.vinylFullDisc = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Pressing Finish", colors: colors) {
                    ForEach(Array(VinylFinish.allCases.enumerated()), id: \.element.id) { idx, finish in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            player.settings.vinylFinish = finish
                        } label: {
                            HStack {
                                Text(finish.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if player.settings.vinylFinish == finish {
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
        .navigationTitle("Vinyl Appearance")
    }
}

private struct TapeDeckFinishPickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                TapeDeckSkinView(
                    song: player.currentSong,
                    isPlaying: true,
                    finish: player.settings.tapeDeckFinish,
                    reduceAnimation: player.settings.reduceAnimation,
                    clock: player.clock,
                    wholeReels: player.settings.tapeDeckWholeReels
                )
                .frame(height: 210)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(white: 0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 12)

                ReChordSettingsGroup(header: "Deck Framing", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "arrow.up.left.and.arrow.down.right",
                        title: "Show Whole Reels",
                        subtitle: "Fit both magnetic reels completely inside the deck stage",
                        isOn: Binding(
                            get: { player.settings.tapeDeckWholeReels },
                            set: { player.settings.tapeDeckWholeReels = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Reel Finish", colors: colors) {
                    ForEach(Array(TapeDeckFinish.allCases.enumerated()), id: \.element.id) { idx, finish in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            player.settings.tapeDeckFinish = finish
                        } label: {
                            HStack {
                                Text(finish.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if player.settings.tapeDeckFinish == finish {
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
        .navigationTitle("Tape Deck Appearance")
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

// MARK: - Category 6: Local Music

private struct LocalMusicSettingsSubmenu: View {
    let library: LocalLibraryStore?
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showClearIndexConfirm = false

    private let minDurationChoices = [0, 15, 30, 60]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "On-Device Library", colors: colors) {
                    ReChordSettingsRow(
                        icon: "iphone",
                        title: "Built-in Folder",
                        subtitle: "On My Device › ReChord",
                        colors: colors
                    )
                    if let library {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsRow(
                            icon: "music.note.list",
                            title: "Indexed Tracks",
                            value: "\(library.snapshot.songs.count)",
                            colors: colors
                        )
                        ReChordRowDivider(colors: colors)
                        Button {
                            library.refresh()
                        } label: {
                            ReChordSettingsRow(
                                icon: "arrow.clockwise",
                                title: library.isScanning ? "Scanning Library…" : "Rescan Local Folders",
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(library.isScanning)
                    }
                }

                ReChordSettingsGroup(header: "Browsing & Sorting", colors: colors) {
                    HStack {
                        Text("Layout Style")
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                        Spacer()
                        Picker("Layout", selection: Binding(
                            get: { settings.localMusicLayout },
                            set: { settings.localMusicLayout = $0 }
                        )) {
                            ForEach(LocalMusicLayout.allCases) { layout in
                                Text(layout.displayName).tag(layout)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 150)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    ReChordRowDivider(colors: colors)

                    ForEach(Array(LocalIgnoreArticlesMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            settings.localIgnoreArticles = mode
                        } label: {
                            HStack {
                                Text("Sort Articles: \(mode.displayName)")
                                    .font(.system(size: 15))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if settings.localIgnoreArticles == mode {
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

                ReChordSettingsGroup(header: "Scanner Rules", colors: colors) {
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
                    ReChordRowDivider(colors: colors)
                    HStack {
                        Text("Minimum Track Duration")
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                        Spacer()
                        Menu {
                            ForEach(minDurationChoices, id: \.self) { sec in
                                Button(sec == 0 ? "Any length" : "\(sec) seconds") {
                                    settings.localMinDurationSeconds = sec
                                }
                            }
                        } label: {
                            Text(settings.localMinDurationSeconds == 0 ? "Any" : "\(settings.localMinDurationSeconds)s")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }

                if let library {
                    ReChordSettingsGroup(
                        header: "Reset Index",
                        footer: "Removes indexed tracks and folder links from ReChord. Your audio files on disk are never deleted.",
                        colors: colors
                    ) {
                        Button {
                            showClearIndexConfirm = true
                        } label: {
                            Text("Clear Local Library Index")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(ReChordPalette.accentRed)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .confirmationDialog(
                            "Clear local library index and folder bookmarks?",
                            isPresented: $showClearIndexConfirm,
                            titleVisibility: .visible
                        ) {
                            Button("Clear Local Index", role: .destructive) {
                                library.clearIndex()
                            }
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Local Music")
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
                        ReplayStatsView(stats: stats)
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
                        BackupAndRestoreView(settings: player.settings, stats: stats)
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

// MARK: - Category 12: Credits

private struct AboutAndCreditsSettingsSubmenu: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "About ReChord iOS", colors: colors) {
                    ReChordSettingsRow(
                        icon: "app.badge",
                        title: "Build",
                        value: "ReChord Unofficial 1.30.1",
                        colors: colors
                    )
                    if let githubURL = URL(string: "https://github.com/juliankreuz/ReChord-iOS") {
                        ReChordRowDivider(colors: colors)
                        Link(destination: githubURL) {
                            ReChordSettingsRow(
                                icon: "chevron.left.forwardslash.chevron.right",
                                title: "GitHub",
                                value: "juliankreuz/ReChord-iOS",
                                showChevron: true,
                                colors: colors
                            )
                        }
                    }
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "waveform",
                        title: "Audio Engine",
                        value: "CoreAudio + C++17 DSP",
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "doc.text",
                        title: "License",
                        value: "GNU GPL-3.0",
                        colors: colors
                    )
                }

                ReChordSettingsGroup(
                    header: "Credits",
                    footer: "Built on BitChord by Kushagra Singh & contributors, with Vinyl/Poster inspiration from Mochy Music (@realidkroo), Fidelity Score inspiration from Auris (@OreoMuncher45), and Tape Deck by @jomzxc.",
                    colors: colors
                ) {
                    EmptyView()
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Credits")
    }
}
