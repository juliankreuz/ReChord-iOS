// ReChordUI — Account & Integrations screen (Android AccountAndScrobblingScreen.kt,
// SettingsPrimitives.kt AccountCard & DiscordScreen.kt parity).
// Strict monochrome inset-card grammar across Light / Dark / AMOLED Black.
// All credentials/tokens live exclusively in KeychainStore.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AuthenticationServices
import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

// MARK: - Account & Integrations Screen

public struct AccountAndIntegrationsSettingsView: View {
    public let online: OnlineMusicStore
    public let settings: AppSettings
    public let player: ReChordPlayerEngine?
    @Binding public var showSignIn: Bool
    public var onOpenAccountSwitcher: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var isSpotifyConnected = false
    @State private var isDiscordConnected = false
    @State private var isDiscordSessionExpired = false
    @State private var hasListenBrainzToken = false
    @State private var openListenBrainz = false
    @State private var openSpotifySettings = false
    @State private var showSwitchAccountOverlay = false
    @State private var showYouTubeSignOutConfirm = false
    @State private var showSpotifySignIn = false
    @State private var showSpotifyDisconnectConfirm = false
    @State private var refreshTask: Task<Void, Never>?

    public init(
        online: OnlineMusicStore,
        settings: AppSettings,
        player: ReChordPlayerEngine? = nil,
        showSignIn: Binding<Bool>,
        onOpenAccountSwitcher: (() -> Void)? = nil
    ) {
        self.online = online
        self.settings = settings
        self.player = player
        self._showSignIn = showSignIn
        self.onOpenAccountSwitcher = onOpenAccountSwitcher
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isLocalOnly: Bool {
        settings.appMode == .localOnly
    }

    private var activeChannelSubtitle: String {
        if let name = online.activeAccountDisplayName, !name.isEmpty {
            return name
        }
        return ReChordL10n.string("default_youtube_profile", fallback: "YouTube Music default profile")
    }

    private var discordSubtitle: String {
        if isDiscordSessionExpired {
            return ReChordL10n.string("discord_session_expired", fallback: "Session expired — tap to sign in again")
        }
        guard isDiscordConnected else {
            return ReChordL10n.string("tap_to_connect", fallback: "Tap to connect")
        }
        guard settings.discordRpcEnabled else {
            return ReChordL10n.string("connected_presence_off", fallback: "Connected · Presence off")
        }
        let user = settings.discordUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty {
            return ReChordL10n.format("sharing_as", fallback: "Sharing as @%@", user)
        }
        return ReChordL10n.string("sharing_listens", fallback: "Sharing listens")
    }

    private var listenBrainzSubtitle: String {
        if settings.listenBrainzEnabled && hasListenBrainzToken {
            return ReChordL10n.string("connected", fallback: "Connected")
        }
        return ReChordL10n.string("enter_token_to_enable", fallback: "Enter token to enable")
    }

    public var body: some View {
        ZStack {
            ScrollView {
                VStack(spacing: 0) {
                    // 1. YouTube Music Account Group (hidden in Local Only mode)
                    if !isLocalOnly {
                        ReChordSettingsGroup(
                            footer: online.isSignedInToYouTube
                                ? ReChordL10n.string(
                                    "account_profiles_help",
                                    fallback: "A Google account can have Personal and Brand profiles. Each has its own library, likes and history."
                                )
                                : nil,
                            topSpacing: 16,
                            colors: colors
                        ) {
                            ReChordAccountCard(
                                name: online.activeAccountDisplayName,
                                email: online.currentAccount?.email,
                                avatarURL: online.activeAvatarURL,
                                isSignedIn: online.isSignedInToYouTube,
                                colors: colors
                            ) {
                                if online.isSignedInToYouTube {
                                    triggerAccountSwitcher()
                                } else {
                                    showSignIn = true
                                }
                            }

                            if online.isSignedInToYouTube {
                                ReChordRowDivider(startInset: 0, colors: colors)

                                Button {
                                    triggerAccountSwitcher()
                                } label: {
                                    ReChordSettingsRow(
                                        icon: "person.2",
                                        title: ReChordL10n.string("listen_as", fallback: "Listen as"),
                                        subtitle: activeChannelSubtitle,
                                        showChevron: true,
                                        colors: colors
                                    )
                                }
                                .buttonStyle(.plain)

                                ReChordRowDivider(startInset: 0, colors: colors)

                                Button {
                                    showYouTubeSignOutConfirm = true
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "rectangle.portrait.and.arrow.right")
                                            .font(.system(size: 18, weight: .regular))
                                            .foregroundStyle(ReChordPalette.accentRed)
                                            .frame(width: 22, height: 22, alignment: .center)
                                        Text(ReChordL10n.string("sign_out", fallback: "Sign Out"))
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(ReChordPalette.accentRed)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .frame(minHeight: 52)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // 2. Spotify Group (hidden in Local Only mode)
                        ReChordSettingsGroup(
                            header: ReChordL10n.string("spotify", fallback: "Spotify"),
                            footer: ReChordL10n.string(
                                "spotify_connect_subtitle",
                                fallback: "Sign in to load your playlists. Playback uses YouTube Music."
                            ),
                            colors: colors
                        ) {
                            Button {
                                if isSpotifyConnected {
                                    openSpotifySettings = true
                                } else {
                                    showSpotifySignIn = true
                                }
                            } label: {
                                ReChordSettingsRow(
                                    icon: "music.note.list",
                                    title: ReChordL10n.string("spotify", fallback: "Spotify"),
                                    subtitle: isSpotifyConnected
                                        ? ReChordL10n.string("connected", fallback: "Connected")
                                        : ReChordL10n.string("tap_to_connect", fallback: "Tap to connect"),
                                    showChevron: true,
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)

                            if isSpotifyConnected {
                                ReChordRowDivider(startInset: 0, colors: colors)
                                Button {
                                    showSpotifyDisconnectConfirm = true
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: "rectangle.portrait.and.arrow.right")
                                            .font(.system(size: 18, weight: .regular))
                                            .foregroundStyle(ReChordPalette.accentRed)
                                            .frame(width: 22, height: 22, alignment: .center)
                                        Text(ReChordL10n.string("spotify_disconnect", fallback: "Disconnect"))
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(ReChordPalette.accentRed)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .frame(minHeight: 52)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 3. Rich Presence (Discord) Group
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("rich_presence", fallback: "Rich presence"),
                        footer: ReChordL10n.string(
                            "rich_presence_footer",
                            fallback: "Show what you are playing on your Discord profile."
                        ),
                        topSpacing: isLocalOnly ? 16 : 26,
                        colors: colors
                    ) {
                        NavigationLink {
                            DiscordSettingsView(
                                settings: settings,
                                player: player,
                                onStatusChanged: { connected in
                                    isDiscordConnected = connected
                                    if connected { isDiscordSessionExpired = false }
                                }
                            )
                        } label: {
                            ReChordSettingsRow(
                                icon: "gamecontroller",
                                title: ReChordL10n.string("discord", fallback: "Discord"),
                                subtitle: discordSubtitle,
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    // 4. Scrobbling (ListenBrainz) Group with inline monochrome switch
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("scrobbling", fallback: "Scrobbling"),
                        footer: ReChordL10n.string(
                            "listenbrainz_token_description",
                            fallback: "Paste your ListenBrainz user token to enable scrobbling."
                        ),
                        colors: colors
                    ) {
                        HStack(spacing: 12) {
                            Button {
                                openListenBrainz = true
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "cloud")
                                        .font(.system(size: 18, weight: .regular))
                                        .foregroundStyle(colors.onBackground)
                                        .frame(width: 22, height: 22, alignment: .center)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("ListenBrainz")
                                            .font(.system(size: 16, weight: .regular))
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        Text(listenBrainzSubtitle)
                                            .font(.system(size: 13))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Toggle("ListenBrainz", isOn: Binding(
                                get: { settings.listenBrainzEnabled && hasListenBrainzToken },
                                set: { wantOn in
                                    if wantOn {
                                        if hasListenBrainzToken {
                                            settings.listenBrainzEnabled = true
                                            NotificationCenter.default.post(name: .rechordListenBrainzTokenDidChange, object: nil)
                                        } else {
                                            openListenBrainz = true
                                        }
                                    } else {
                                        settings.listenBrainzEnabled = false
                                    }
                                }
                            ))
                            .labelsHidden()
                            .tint(colors.isDark ? Color(white: 0.45) : .black)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(minHeight: 52)

                        if settings.listenBrainzEnabled && hasListenBrainzToken {
                            ReChordRowDivider(colors: colors)

                            ReChordSettingsToggleRow(
                                icon: "waveform",
                                title: ReChordL10n.string(
                                    "scrobble_primary_artist_only",
                                    fallback: "Only scrobble primary artist"
                                ),
                                subtitle: ReChordL10n.string(
                                    "scrobble_primary_artist_only_subtitle",
                                    fallback: "Use the first artist when a track credits multiple artists"
                                ),
                                isOn: Binding(
                                    get: { settings.scrobblePrimaryArtistOnly },
                                    set: { settings.scrobblePrimaryArtistOnly = $0 }
                                ),
                                colors: colors
                            )
                        }
                    }
                }
                .padding(.bottom, 32)
            }
            .background(colors.background.ignoresSafeArea())

            if showSwitchAccountOverlay {
                AccountProfileSelectorView(
                    online: online,
                    onDismiss: {
                        withAnimation(.snappy(duration: 0.18)) {
                            showSwitchAccountOverlay = false
                        }
                    },
                    onAddAccount: {
                        showSignIn = true
                    },
                    onOpenSettings: {
                        withAnimation(.snappy(duration: 0.18)) {
                            showSwitchAccountOverlay = false
                        }
                    }
                )
                .zIndex(20)
            }
        }
        .navigationTitle(ReChordL10n.string("account_integrations", fallback: "Account & Integrations"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(isPresented: $openListenBrainz) {
            ListenBrainzSettingsView(settings: settings, onTokenChanged: { hasToken in
                hasListenBrainzToken = hasToken
            })
        }
        .navigationDestination(isPresented: $openSpotifySettings) {
            SpotifyConnectView(onStatusChanged: { connected in
                isSpotifyConnected = connected
            })
        }
        .task {
            await refreshIntegrationStates()
            for await _ in NotificationCenter.default.notifications(named: .rechordDiscordSessionDidExpire) {
                isDiscordSessionExpired = true
            }
        }
        .onChange(of: online.authRevision) { _, _ in
            refreshTask?.cancel()
            refreshTask = Task { await refreshIntegrationStates() }
        }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
        }
        .confirmationDialog(
            ReChordL10n.string("sign_out", fallback: "Sign Out"),
            isPresented: $showYouTubeSignOutConfirm,
            titleVisibility: .visible
        ) {
            Button(ReChordL10n.string("sign_out", fallback: "Sign Out"), role: .destructive) {
                Task { await online.saveYouTubeCookie(nil) }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(ReChordL10n.string("sign_out_youtube_message", fallback: "Sign out of your YouTube Music account on this device?"))
        }
        .sheet(isPresented: $showSpotifySignIn) {
            SpotifySignInSheet {
                isSpotifyConnected = true
            }
        }
        .confirmationDialog(
            ReChordL10n.string("spotify_disconnect", fallback: "Disconnect"),
            isPresented: $showSpotifyDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button(ReChordL10n.string("spotify_disconnect", fallback: "Disconnect"), role: .destructive) {
                Task {
                    await SpotifyAccountStore.shared.setCookie(nil)
                    await SpotifyWebSessionCleaner.clear()
                    isSpotifyConnected = false
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
    }

    private func triggerAccountSwitcher() {
        if let onOpenAccountSwitcher {
            onOpenAccountSwitcher()
        } else {
            withAnimation(.snappy(duration: 0.22)) {
                showSwitchAccountOverlay = true
            }
        }
    }

    private func refreshIntegrationStates() async {
        async let sp = SpotifyAccountStore.shared.isConnected()
        async let dcLegacy = DiscordAccountStore.shared.hasToken()
        async let dcOAuth = DiscordOAuthClient.shared.loadTokens()
        async let lb = ListenBrainzClient.shared.hasSavedToken()
        let (spotify, discordLegacy, discordOAuth, listenBrainz) = await (sp, dcLegacy, dcOAuth, lb)
        isSpotifyConnected = spotify
        if let tokens = discordOAuth {
            let expiredWithoutRefresh = tokens.isExpired() && (tokens.refreshToken?.isEmpty ?? true)
            isDiscordSessionExpired = expiredWithoutRefresh
            isDiscordConnected = !expiredWithoutRefresh
        } else {
            isDiscordSessionExpired = false
            isDiscordConnected = discordLegacy
        }
        hasListenBrainzToken = listenBrainz
        if online.isSignedInToYouTube && online.currentAccount == nil {
            await online.loadAccount()
        }
    }
}

// MARK: - Android SettingsPrimitives.kt AccountCard Parity

struct ReChordAccountCard: View {
    let name: String?
    let email: String?
    let avatarURL: URL?
    let isSignedIn: Bool
    let colors: ReChordColors
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                avatarView

                VStack(alignment: .leading, spacing: 2) {
                    Text(primaryTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)

                    Text(secondarySubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if !isSignedIn {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var primaryTitle: String {
        if isSignedIn {
            if let name, !name.isEmpty { return name }
            return ReChordL10n.string("signed_in", fallback: "Signed in")
        }
        return ReChordL10n.string("not_signed_in", fallback: "Not signed in")
    }

    private var secondarySubtitle: String {
        if isSignedIn {
            if let email, !email.isEmpty { return email }
            return ReChordL10n.string("default_youtube_profile", fallback: "YouTube Music account")
        }
        return ReChordL10n.string("tap_to_connect", fallback: "Tap to sign in with Google")
    }

    @ViewBuilder
    private var avatarView: some View {
        ZStack {
            Circle()
                .fill(colors.isAmoled ? Color(white: 0.14) : colors.onBackground.opacity(0.08))

            fallbackAvatarIcon

            if isSignedIn, let avatarURL {
                SongArtworkView(
                    remoteURL: avatarURL,
                    size: 52,
                    cornerRadius: 26,
                    showsPlaceholderSymbol: false,
                    placeholderColor: .clear,
                    showBorder: false
                )
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(Circle())
        .overlay(
            Circle()
                .stroke(colors.outline, lineWidth: 0.75)
        )
    }

    private var fallbackAvatarIcon: some View {
        Image(systemName: isSignedIn ? "person.fill" : "person")
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(colors.onSurfaceVariant)
    }
}
