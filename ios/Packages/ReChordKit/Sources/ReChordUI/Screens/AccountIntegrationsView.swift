// ReChordUI — Account & Integrations screen (Android AccountAndScrobblingScreen.kt,
// SettingsPrimitives.kt AccountCard & DiscordScreen.kt parity).
// Strict monochrome inset-card grammar across Light / Dark / AMOLED Black.
// All credentials/tokens live exclusively in KeychainStore.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AuthenticationServices
import ReChordCore
import ReChordNetwork
import SwiftUI

// MARK: - Account & Integrations Screen

public struct AccountAndIntegrationsSettingsView: View {
    public let online: OnlineMusicStore
    public let settings: AppSettings
    @Binding public var showSignIn: Bool
    public var onOpenAccountSwitcher: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var isSpotifyConnected = false
    @State private var isDiscordConnected = false
    @State private var hasListenBrainzToken = false
    @State private var openListenBrainz = false
    @State private var showSwitchAccountOverlay = false
    @State private var showYouTubeSignOutConfirm = false
    @State private var showSpotifyDisconnectConfirm = false
    @State private var refreshTask: Task<Void, Never>?

    public init(
        online: OnlineMusicStore,
        settings: AppSettings,
        showSignIn: Binding<Bool>,
        onOpenAccountSwitcher: (() -> Void)? = nil
    ) {
        self.online = online
        self.settings = settings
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
        return "YouTube Music default profile"
    }

    private var discordSubtitle: String {
        guard isDiscordConnected else { return "Tap to connect" }
        guard settings.discordRpcEnabled else { return "Connected · Presence off" }
        let user = settings.discordUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        return user.isEmpty ? "Sharing listens" : "Sharing as \(user)"
    }

    private var listenBrainzSubtitle: String {
        if hasListenBrainzToken {
            return settings.listenBrainzEnabled ? "Connected · Scrobbling on" : "Connected · Paused"
        }
        return "Tap to configure"
    }

    public var body: some View {
        ZStack {
            ScrollView {
                VStack(spacing: 0) {
                    // 1. YouTube Music Account Group (hidden in Local Only mode)
                    if !isLocalOnly {
                        ReChordSettingsGroup(
                            footer: online.isSignedInToYouTube
                                ? "A Google account can have Personal and Brand profiles. Each has its own library, likes and history."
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
                                        title: "Listen as",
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
                                        Text("Sign Out")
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
                            header: "Spotify",
                            footer: "Sign in to load your playlists. Playback uses YouTube Music.",
                            colors: colors
                        ) {
                            NavigationLink {
                                SpotifyConnectView(onStatusChanged: { connected in
                                    isSpotifyConnected = connected
                                })
                            } label: {
                                ReChordSettingsRow(
                                    icon: "music.note.list",
                                    title: "Spotify",
                                    subtitle: isSpotifyConnected ? "Connected" : "Tap to connect",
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
                                        Text("Disconnect Spotify")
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
                        header: "Rich Presence",
                        footer: "Show what you are playing on your Discord profile.",
                        topSpacing: isLocalOnly ? 16 : 26,
                        colors: colors
                    ) {
                        NavigationLink {
                            DiscordSettingsView(
                                settings: settings,
                                onStatusChanged: { connected in
                                    isDiscordConnected = connected
                                }
                            )
                        } label: {
                            ReChordSettingsRow(
                                icon: "gamecontroller",
                                title: "Discord",
                                subtitle: discordSubtitle,
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    // 4. Scrobbling (ListenBrainz) Group with inline monochrome switch
                    ReChordSettingsGroup(
                        header: "Scrobbling",
                        footer: "Scrobble your listens to ListenBrainz.",
                        colors: colors
                    ) {
                        HStack(spacing: 12) {
                            Button {
                                openListenBrainz = true
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "waveform.path.ecg")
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

                            Toggle("ListenBrainz scrobbling", isOn: Binding(
                                get: { settings.listenBrainzEnabled && hasListenBrainzToken },
                                set: { wantOn in
                                    if wantOn {
                                        if hasListenBrainzToken {
                                            settings.listenBrainzEnabled = true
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
        .navigationTitle("Account & Integrations")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(isPresented: $openListenBrainz) {
            ListenBrainzSettingsView(settings: settings, onTokenChanged: { hasToken in
                hasListenBrainzToken = hasToken
            })
        }
        .task {
            await refreshIntegrationStates()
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
        .confirmationDialog(
            "Disconnect Spotify?",
            isPresented: $showSpotifyDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button("Disconnect Spotify", role: .destructive) {
                Task {
                    await SpotifyAccountStore.shared.setCookie(nil)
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
        isDiscordConnected = (discordOAuth != nil) || discordLegacy
        hasListenBrainzToken = listenBrainz
        if online.isSignedInToYouTube && online.currentAccount == nil {
            await online.loadAccount()
        }
    }
}

// MARK: - Android SettingsPrimitives.kt AccountCard Parity

private struct ReChordAccountCard: View {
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
            return "Signed in"
        }
        return "Not signed in"
    }

    private var secondarySubtitle: String {
        if isSignedIn {
            if let email, !email.isEmpty { return email }
            return "YouTube Music account"
        }
        return "Tap to sign in with Google"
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

// MARK: - Discord Rich Presence Settings (Android DiscordScreen.kt Parity)

public struct DiscordSettingsView: View {
    public let settings: AppSettings
    public var onStatusChanged: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @State private var tokenInput = ""
    @State private var showManualTokenEntry = false
    @State private var authMode: DiscordAuthMode = .disconnected
    @State private var isAuthenticating = false
    @State private var statusMessage: String?
    @State private var showDisconnectDiscordConfirm = false
    @State private var authTask: Task<Void, Never>?

    public init(settings: AppSettings, onStatusChanged: ((Bool) -> Void)? = nil) {
        self.settings = settings
        self.onStatusChanged = onStatusChanged
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isConnected: Bool {
        authMode == .oauth || authMode == .legacyToken
    }

    private let statusOptions: [(id: String, label: String)] = [
        ("online", "Online"),
        ("idle", "Idle"),
        ("dnd", "Do Not Disturb"),
    ]

    private let activityOptions: [(id: String, label: String)] = [
        ("listening", "Listening"),
        ("playing", "Playing"),
        ("watching", "Watching"),
        ("competing", "Competing"),
    ]

    private let artworkOptions: [(id: String, label: String)] = [
        ("auto", "Auto"),
        ("apple", "Apple Music"),
        ("deezer", "Deezer"),
        ("youtube", "YouTube Music"),
        ("off", "Off"),
    ]

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if authMode == .sessionExpired {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("discord_session_expired_title", fallback: "Session Expired"),
                        footer: "Reconnect with Discord OAuth2 to resume sharing your live listening activity.",
                        topSpacing: 16,
                        colors: colors
                    ) {
                        Button {
                            signInWithOAuth()
                        } label: {
                            ReChordSettingsRow(
                                icon: "arrow.triangle.2.circlepath",
                                title: ReChordL10n.string("discord_reconnect", fallback: "Reconnect with Discord"),
                                subtitle: isAuthenticating ? "Opening Discord…" : "Sign in securely via OAuth2 PKCE",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isAuthenticating)
                    }
                }

                if isConnected {
                    if authMode == .legacyToken {
                        ReChordSettingsGroup(
                            header: "Upgrade Connection",
                            footer: "You are connected with a legacy manual token. Reconnect with Discord OAuth2 for safer automatic refresh.",
                            topSpacing: 16,
                            colors: colors
                        ) {
                            Button {
                                signInWithOAuth()
                            } label: {
                                ReChordSettingsRow(
                                    icon: "lock.shield",
                                    title: ReChordL10n.string("discord_reconnect", fallback: "Reconnect with Discord"),
                                    subtitle: isAuthenticating ? "Opening Discord…" : "Switch to official OAuth2 PKCE",
                                    showChevron: true,
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isAuthenticating)
                        }
                    }

                    ReChordSettingsGroup(
                        header: "Account",
                        footer: "Your Discord credentials are encrypted in iOS Keychain and never stored in backups.",
                        topSpacing: authMode == .legacyToken ? 20 : 16,
                        colors: colors
                    ) {
                        ReChordSettingsRow(
                            icon: "checkmark.seal",
                            title: settings.discordUsername.isEmpty ? "Discord Connected" : settings.discordUsername,
                            subtitle: settings.discordRpcEnabled ? "Rich Presence active" : "Rich Presence paused",
                            badge: authMode == .oauth ? "OAuth2" : "Keychain",
                            colors: colors
                        )
                        ReChordRowDivider(startInset: 0, colors: colors)
                        Button {
                            showDisconnectDiscordConfirm = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18, weight: .regular))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 22, height: 22)
                                Text("Disconnect Discord")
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

                    ReChordSettingsGroup(header: "Rich Presence", colors: colors) {
                        ReChordSettingsToggleRow(
                            icon: "waveform",
                            title: "Share Listening Activity",
                            subtitle: "Display current track, artist, and artwork on Discord",
                            isOn: Binding(
                                get: { settings.discordRpcEnabled },
                                set: { settings.discordRpcEnabled = $0 }
                            ),
                            colors: colors
                        )
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "hifispeaker",
                            title: ReChordL10n.string("discord_show_output_device", fallback: "Show output device"),
                            subtitle: ReChordL10n.string(
                                "discord_show_output_device_desc",
                                fallback: "Include active headphones, DAC, or speaker route in presence"
                            ),
                            isOn: Binding(
                                get: { settings.discordShowOutputDevice },
                                set: { settings.discordShowOutputDevice = $0 }
                            ),
                            colors: colors
                        )
                        ReChordRowDivider(colors: colors)
                        pickerRow(
                            icon: "circle.fill",
                            title: "Status",
                            selection: Binding(
                                get: { settings.discordStatus },
                                set: { settings.discordStatus = $0 }
                            ),
                            options: statusOptions
                        )
                        ReChordRowDivider(colors: colors)
                        pickerRow(
                            icon: "headphones",
                            title: "Activity Type",
                            selection: Binding(
                                get: { settings.discordActivityKind },
                                set: { settings.discordActivityKind = $0 }
                            ),
                            options: activityOptions
                        )
                        ReChordRowDivider(colors: colors)
                        pickerRow(
                            icon: "photo",
                            title: "Artwork Source",
                            selection: Binding(
                                get: { settings.discordArtworkSource },
                                set: { settings.discordArtworkSource = $0 }
                            ),
                            options: artworkOptions
                        )
                    }
                } else {
                    ReChordSettingsGroup(
                        header: "Connect Discord",
                        footer: "Sign in via Discord OAuth2 PKCE. Tokens are stored exclusively in iOS Keychain and never included in backups.",
                        topSpacing: authMode == .sessionExpired ? 20 : 16,
                        colors: colors
                    ) {
                        VStack(alignment: .leading, spacing: 12) {
                            Button {
                                signInWithOAuth()
                            } label: {
                                HStack(spacing: 8) {
                                    if isAuthenticating {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(colors.onPrimary)
                                    } else {
                                        Image(systemName: "person.badge.key")
                                            .font(.system(size: 15, weight: .semibold))
                                    }
                                    Text(
                                        isAuthenticating
                                            ? "Connecting…"
                                            : ReChordL10n.string("discord_sign_in", fallback: "Sign in with Discord")
                                    )
                                    .font(.system(size: 15, weight: .semibold))
                                }
                                .foregroundStyle(colors.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.primary)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isAuthenticating)

                            Button {
                                withAnimation(.snappy(duration: 0.2)) {
                                    showManualTokenEntry.toggle()
                                }
                            } label: {
                                HStack {
                                    Text(showManualTokenEntry ? "Hide Advanced Token Login" : "Advanced: Legacy User Token")
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                    Spacer()
                                    Image(systemName: showManualTokenEntry ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                .padding(.top, 4)
                            }
                            .buttonStyle(.plain)

                            if showManualTokenEntry {
                                SecureField("Discord User Token", text: $tokenInput)
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    #endif
                                    .autocorrectionDisabled()
                                    .font(.system(size: 15))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(colors.background.opacity(0.6))
                                    )

                                Button {
                                    connectLegacyToken()
                                } label: {
                                    Text(isAuthenticating ? "Verifying…" : "Verify & Connect Token")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(colors.onBackground)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(colors.surfaceContainerHigh)
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAuthenticating)
                                .opacity(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1.0)
                            }
                        }
                        .padding(16)
                    }
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 32)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Discord")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await loadConnectionState()
        }
        .onDisappear {
            authTask?.cancel()
            authTask = nil
        }
        .confirmationDialog(
            "Disconnect Discord?",
            isPresented: $showDisconnectDiscordConfirm,
            titleVisibility: .visible
        ) {
            Button("Disconnect Discord", role: .destructive) {
                authTask?.cancel()
                authTask = Task {
                    await DiscordOAuthClient.shared.clearTokens()
                    await DiscordAccountStore.shared.setToken(nil)
                    guard !Task.isCancelled else { return }
                    settings.discordRpcEnabled = false
                    settings.discordUsername = ""
                    tokenInput = ""
                    authMode = .disconnected
                    statusMessage = "Disconnected from Discord."
                    onStatusChanged?(false)
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
    }

    private func loadConnectionState() async {
        if let tokens = await DiscordOAuthClient.shared.loadTokens() {
            if tokens.isExpired() {
                if let refresh = tokens.refreshToken, !refresh.isEmpty {
                    let outcome = await DiscordOAuthClient.shared.refreshAccessToken(refreshToken: refresh)
                    switch outcome {
                    case .refreshed:
                        authMode = .oauth
                        onStatusChanged?(true)
                        return
                    case .revoked:
                        authMode = .sessionExpired
                        onStatusChanged?(false)
                        return
                    case .transientFailure:
                        authMode = .oauth
                        onStatusChanged?(true)
                        return
                    }
                } else {
                    authMode = .sessionExpired
                    onStatusChanged?(false)
                    return
                }
            } else {
                authMode = .oauth
                onStatusChanged?(true)
                return
            }
        }
        let hasLegacy = await DiscordAccountStore.shared.hasToken()
        authMode = hasLegacy ? .legacyToken : .disconnected
        onStatusChanged?(hasLegacy)
    }

    private func signInWithOAuth() {
        guard let session = DiscordOAuthClient.startAuthorizationSession() else {
            statusMessage = "Could not build Discord authorization URL."
            return
        }
        isAuthenticating = true
        statusMessage = nil
        authTask?.cancel()
        authTask = Task {
            defer { isAuthenticating = false }
            do {
                let callbackURL = try await webAuthenticationSession.authenticate(
                    using: session.authorizeURL,
                    callbackURLScheme: DiscordApplication.redirectScheme
                )
                guard !Task.isCancelled else { return }
                switch DiscordOAuthClient.parseCallback(url: callbackURL, expectedState: session.state) {
                case .code(let code):
                    let tokens = try await DiscordOAuthClient.shared.exchangeCode(
                        code: code,
                        codeVerifier: session.codeVerifier,
                        redirectURI: session.redirectURI
                    )
                    let profile = try await DiscordOAuthClient.shared.fetchUserProfile(accessToken: tokens.accessToken)
                    await DiscordAccountStore.shared.setToken(nil)
                    guard !Task.isCancelled else { return }
                    settings.discordUsername = profile.displayName
                    settings.discordRpcEnabled = true
                    authMode = .oauth
                    statusMessage = "Connected as \(profile.displayName)."
                    onStatusChanged?(true)
                case .invalidState:
                    statusMessage = "Discord sign-in state mismatch. Please try again."
                case .error(let msg):
                    statusMessage = "Discord sign-in failed: \(msg)"
                }
            } catch ASWebAuthenticationSessionError.canceledLogin {
                statusMessage = nil
            } catch {
                if !Task.isCancelled {
                    statusMessage = "Discord sign-in failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func connectLegacyToken() {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isAuthenticating = true
        statusMessage = nil
        authTask?.cancel()
        authTask = Task {
            defer { isAuthenticating = false }
            do {
                let username = try await DiscordAccountStore.shared.verifyToken(trimmed)
                guard !Task.isCancelled else { return }
                await DiscordAccountStore.shared.setToken(trimmed)
                settings.discordUsername = username
                settings.discordRpcEnabled = true
                authMode = .legacyToken
                statusMessage = "Connected as \(username)."
                onStatusChanged?(true)
            } catch {
                if !Task.isCancelled {
                    // Save only if verified — fail closed on invalid token
                    statusMessage = "Could not verify Discord token. Check the token and try again."
                }
            }
        }
    }

    private func pickerRow(
        icon: String,
        title: String,
        selection: Binding<String>,
        options: [(id: String, label: String)]
    ) -> some View {
        let currentLabel = options.first(where: { $0.id == selection.wrappedValue })?.label ?? options.first?.label ?? ""
        return Menu {
            ForEach(options, id: \.id) { option in
                Button {
                    selection.wrappedValue = option.id
                } label: {
                    if selection.wrappedValue == option.id {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            ReChordSettingsRow(
                icon: icon,
                title: title,
                value: currentLabel,
                showChevron: true,
                colors: colors
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Spotify Connect View

public struct SpotifyConnectView: View {
    public var onStatusChanged: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var cookieInput = ""
    @State private var isConnected = false
    @State private var statusMessage: String?
    @State private var showDisconnectConfirm = false

    public init(onStatusChanged: ((Bool) -> Void)? = nil) {
        self.onStatusChanged = onStatusChanged
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: "Spotify Session",
                    footer: "Sign in to load your Spotify playlists into Library. Audio playback always uses YouTube Music or your configured Add-ons. Credentials are stored exclusively in iOS Keychain.",
                    topSpacing: 16,
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        SecureField("Spotify sp_dc cookie", text: $cookieInput)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .font(.system(size: 15))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(colors.background.opacity(0.6))
                            )

                        Button {
                            let trimmed = cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task {
                                await SpotifyAccountStore.shared.setCookie(trimmed)
                                isConnected = !trimmed.isEmpty
                                statusMessage = isConnected
                                    ? "Spotify session saved securely to iOS Keychain."
                                    : "Spotify session cleared."
                                onStatusChanged?(isConnected)
                            }
                        } label: {
                            Text(isConnected ? "Update Session" : "Connect Spotify")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.primary)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1.0)
                    }
                    .padding(16)

                    if isConnected {
                        ReChordRowDivider(startInset: 0, colors: colors)
                        Button {
                            showDisconnectConfirm = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18, weight: .regular))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 22, height: 22)
                                Text("Disconnect Spotify")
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

                if let statusMessage {
                    Text(statusMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 32)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Spotify")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            let saved = await SpotifyAccountStore.shared.savedCookie()
            cookieInput = saved
            isConnected = !saved.isEmpty
            onStatusChanged?(isConnected)
        }
        .confirmationDialog(
            "Disconnect Spotify?",
            isPresented: $showDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button("Disconnect Spotify", role: .destructive) {
                Task {
                    await SpotifyAccountStore.shared.setCookie(nil)
                    cookieInput = ""
                    isConnected = false
                    statusMessage = "Disconnected Spotify."
                    onStatusChanged?(false)
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
    }
}
