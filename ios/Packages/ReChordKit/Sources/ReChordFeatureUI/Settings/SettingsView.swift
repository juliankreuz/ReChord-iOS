// ReChordUI — Settings Hub & Submenus (Android SettingsSheet.kt, SettingsPrimitives.kt, SettingsChoicePages.kt parity).
// Strict monochrome inset-card grammar across Light / Dark / AMOLED Black.
// Retains Android's EXACT top hub ordering and EXACT 12 SettingsCategory order.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI

public struct SettingsView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore
    public let library: LocalLibraryStore?
    public let showDoneButton: Bool

    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.rechordThemePreference) var themePreference

    @State var searchQuery = ""
    @State var showPipeline = false
    @State var showEqualizer = false
    @State var showSpeedPitch = false
    @State var showSignIn = false
    @State var remoteLibraries: RemoteLibraryStore
    @State var jellyfin: JellyfinStore
    @State var statsStore: ListeningStatsStore
    @State var listenTogether: ListenTogetherStore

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

    var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var inListenTogetherParty: Bool {
        listenTogether.state == .connected && !listenTogether.party.roomCode.isEmpty
    }

    func matches(_ keywords: String...) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return keywords.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    func matchesSearchOnly(_ keywords: String...) -> Bool {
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
            .sheet(isPresented: $showSpeedPitch) {
                SpeedAndPitchSheet(player: player)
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

    var appModeCard: some View {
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
    var accountAndPartyGroup: some View {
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

}
