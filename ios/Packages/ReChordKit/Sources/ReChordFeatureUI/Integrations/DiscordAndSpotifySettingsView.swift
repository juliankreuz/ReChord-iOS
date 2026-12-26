// Discord Rich Presence & Spotify Connect integration views.
// DiscordSettingsView aligned 1:1 with Android DiscordScreen.kt + Apple iOS HIG.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AuthenticationServices
import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

// MARK: - Discord Rich Presence Settings (Android DiscordScreen.kt Parity)

public struct DiscordSettingsView: View {
    public let settings: AppSettings
    public let player: ReChordPlayerEngine?
    public var onStatusChanged: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    private enum ActiveSheet: String, Identifiable {
        case token
        case status
        case activityType
        case activityName
        case button1
        case button2
        case artworkSource

        var id: String { rawValue }
    }

    @State private var authMode: DiscordAuthMode = .disconnected
    @State private var isAuthenticating = false
    @State private var authErrorMessage: String?
    @State private var tokenSheetError: String?
    @State private var activeSheet: ActiveSheet?
    @State private var showDisconnectDiscordConfirm = false
    @State private var authTask: Task<Void, Never>?

    public init(
        settings: AppSettings,
        player: ReChordPlayerEngine? = nil,
        onStatusChanged: ((Bool) -> Void)? = nil
    ) {
        self.settings = settings
        self.player = player
        self.onStatusChanged = onStatusChanged
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isConnected: Bool {
        authMode == .oauth || authMode == .legacyToken
    }

    private var isSessionExpired: Bool {
        authMode == .sessionExpired
    }

    private var resolvedStatus: DiscordPresenceStatus {
        DiscordPresenceStatus.fromStored(settings.discordStatus)
    }

    private var resolvedActivityKind: DiscordActivityKind {
        DiscordActivityKind.fromStored(settings.discordActivityKind)
    }

    private var resolvedArtworkSource: DiscordArtworkSource {
        DiscordArtworkSource.fromStored(settings.discordArtworkSource)
    }

    private var effectiveHeading: String {
        let trimmed = settings.discordActivityName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? DiscordRPCFormatter.defaultAppName : trimmed
    }

    private var avatarURL: URL? {
        let raw = settings.discordAvatarHash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private var previewAudioBottomLine: String? {
        DiscordRPCFormatter.presenceBottomLine(
            format: player?.activeFormat,
            showAudioQuality: settings.discordShowAudioQuality,
            showOutputDevice: settings.discordShowOutputDevice
        )
    }

    private var presenceControlsEnabled: Bool {
        isConnected && settings.discordRpcEnabled
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                DiscordAccountHeaderCard(
                    connected: isConnected,
                    sessionExpired: isSessionExpired,
                    authorizing: isAuthenticating,
                    displayName: settings.discordDisplayName,
                    username: settings.discordUsername,
                    avatarURL: avatarURL,
                    status: resolvedStatus,
                    colors: colors,
                    onConnect: signInWithOAuth
                )

                if let authErrorMessage, !authErrorMessage.isEmpty {
                    DiscordNoticeCard(text: authErrorMessage, colors: colors) {
                        withAnimation(.snappy(duration: 0.2)) {
                            self.authErrorMessage = nil
                        }
                    }
                }

                if authMode == .legacyToken {
                    ReChordSettingsGroup(topSpacing: 20, colors: colors) {
                        Button {
                            signInWithOAuth()
                        } label: {
                            ReChordSettingsRow(
                                icon: "gamecontroller",
                                title: ReChordL10n.string("discord_upgrade_oauth_title", fallback: "Reconnect with Discord"),
                                subtitle: ReChordL10n.string(
                                    "discord_upgrade_oauth_subtitle",
                                    fallback: "Switch to official Discord sign-in so album art displays reliably"
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isAuthenticating)
                    }
                }

                if !isConnected || isSessionExpired {
                    ReChordSettingsGroup(
                        footer: ReChordL10n.string(
                            "discord_sign_in_footer",
                            fallback: "Signing in opens Discord's login page. Nothing is typed into ReChord."
                        ),
                        topSpacing: 20,
                        colors: colors
                    ) {
                        Button {
                            tokenSheetError = nil
                            activeSheet = .token
                        } label: {
                            ReChordSettingsRow(
                                icon: "key",
                                title: ReChordL10n.string("enter_token_instead", fallback: "Enter token instead"),
                                subtitle: ReChordL10n.string(
                                    "enter_token_instead_subtitle",
                                    fallback: "Paste your Discord account token manually"
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isAuthenticating)
                    }
                }

                if !settings.discordInfoDismissed && authMode != .oauth {
                    DiscordNoticeCard(
                        text: ReChordL10n.string(
                            "discord_token_warning",
                            fallback: "Discord does not offer an API that lets apps set your presence, so this feature signs in as your account and uses Discord's protocol. Your token stays encrypted on this device and is sent only to Discord. It grants access to your full account, and account automation violates Discord's terms. Use it only if you accept that risk."
                        ),
                        colors: colors
                    ) {
                        withAnimation(.snappy(duration: 0.2)) {
                            settings.discordInfoDismissed = true
                        }
                    }
                }

                richPresenceGroup

                if presenceControlsEnabled && settings.discordAdvancedMode {
                    advancedPresenceGroups
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                previewGroup

                if isConnected || isSessionExpired {
                    ReChordSettingsGroup(colors: colors) {
                        Button {
                            showDisconnectDiscordConfirm = true
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .font(.system(size: 18, weight: .regular))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 22, height: 22)
                                Text(ReChordL10n.string("disconnect", fallback: "Disconnect"))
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
            .padding(.bottom, 32)
            .animation(.snappy(duration: 0.22), value: settings.discordAdvancedMode)
            .animation(.snappy(duration: 0.22), value: presenceControlsEnabled)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("discord", fallback: "Discord"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await loadConnectionState()
            for await _ in NotificationCenter.default.notifications(named: .rechordDiscordSessionDidExpire) {
                authMode = .sessionExpired
                onStatusChanged?(false)
            }
        }
        .onDisappear {
            authTask?.cancel()
            authTask = nil
        }
        .sheet(item: $activeSheet) { sheet in
            sheetContent(for: sheet)
        }
        .confirmationDialog(
            ReChordL10n.string("disconnect", fallback: "Disconnect"),
            isPresented: $showDisconnectDiscordConfirm,
            titleVisibility: .visible
        ) {
            Button(ReChordL10n.string("disconnect", fallback: "Disconnect"), role: .destructive) {
                disconnectAccount()
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
    }

    // MARK: - Rich Presence Group

    private var richPresenceGroup: some View {
        ReChordSettingsGroup(
            header: ReChordL10n.string("rich_presence", fallback: "Rich presence"),
            footer: ReChordL10n.string(
                "discord_presence_footer",
                fallback: "The card updates when the track, position or playback state changes. It clears when playback stops."
            ),
            colors: colors
        ) {
            ReChordSettingsToggleRow(
                icon: "gamecontroller",
                title: ReChordL10n.string("show_what_playing", fallback: "Show what you're playing"),
                subtitle: isConnected ? nil : ReChordL10n.string("connect_account_first", fallback: "Connect an account first"),
                isOn: Binding(
                    get: { settings.discordRpcEnabled && isConnected },
                    set: { settings.discordRpcEnabled = $0 }
                ),
                colors: colors
            )
            .disabled(!isConnected)
            .opacity(isConnected ? 1.0 : 0.45)

            ReChordRowDivider(colors: colors)

            ReChordSettingsToggleRow(
                icon: "tag",
                title: ReChordL10n.string("lead_with_song", fallback: "Lead with the song"),
                subtitle: ReChordL10n.string(
                    "lead_with_song_subtitle",
                    fallback: "Highlight the song title instead of the artist in member lists"
                ),
                isOn: Binding(
                    get: { settings.discordUseDetails },
                    set: { settings.discordUseDetails = $0 }
                ),
                colors: colors
            )
            .disabled(!presenceControlsEnabled)
            .opacity(presenceControlsEnabled ? 1.0 : 0.45)

            ReChordRowDivider(colors: colors)

            ReChordSettingsToggleRow(
                icon: "waveform",
                title: ReChordL10n.string("discord_show_audio_quality", fallback: "Show audio quality"),
                subtitle: ReChordL10n.string(
                    "discord_show_audio_quality_subtitle",
                    fallback: "Hi-Res, lossless and Dolby specs on the presence card"
                ),
                isOn: Binding(
                    get: { settings.discordShowAudioQuality },
                    set: { settings.discordShowAudioQuality = $0 }
                ),
                colors: colors
            )
            .disabled(!presenceControlsEnabled)
            .opacity(presenceControlsEnabled ? 1.0 : 0.45)

            ReChordRowDivider(colors: colors)

            ReChordSettingsToggleRow(
                icon: "hifispeaker",
                title: ReChordL10n.string("discord_show_output_device", fallback: "Show output device"),
                subtitle: ReChordL10n.string(
                    "discord_show_output_device_subtitle",
                    fallback: "Connected USB DAC or Bluetooth device on the card"
                ),
                isOn: Binding(
                    get: { settings.discordShowOutputDevice },
                    set: { settings.discordShowOutputDevice = $0 }
                ),
                colors: colors
            )
            .disabled(!presenceControlsEnabled)
            .opacity(presenceControlsEnabled ? 1.0 : 0.45)

            ReChordRowDivider(colors: colors)

            Button {
                activeSheet = .artworkSource
            } label: {
                ReChordSettingsRow(
                    icon: "photo",
                    title: ReChordL10n.string("discord_artwork_source", fallback: "Album artwork source"),
                    subtitle: ReChordL10n.string(
                        "discord_artwork_source_subtitle",
                        fallback: "Online catalog used for local track covers"
                    ),
                    value: ReChordL10n.string(
                        resolvedArtworkSource.labelLocalizationKey,
                        fallback: resolvedArtworkSource.fallbackLabel
                    ),
                    showChevron: true,
                    colors: colors
                )
            }
            .buttonStyle(.plain)
            .disabled(!presenceControlsEnabled)
            .opacity(presenceControlsEnabled ? 1.0 : 0.45)

            ReChordRowDivider(colors: colors)

            ReChordSettingsToggleRow(
                icon: "slider.horizontal.3",
                title: ReChordL10n.string("customize_card", fallback: "Customize card"),
                subtitle: ReChordL10n.string(
                    "customize_card_subtitle",
                    fallback: "Status, activity verb, app name and buttons"
                ),
                isOn: Binding(
                    get: { settings.discordAdvancedMode },
                    set: { settings.discordAdvancedMode = $0 }
                ),
                colors: colors
            )
            .disabled(!presenceControlsEnabled)
            .opacity(presenceControlsEnabled ? 1.0 : 0.45)
        }
    }

    // MARK: - Advanced Mode Groups (Presence + Buttons)

    private var advancedPresenceGroups: some View {
        VStack(spacing: 0) {
            ReChordSettingsGroup(
                header: ReChordL10n.string("presence", fallback: "Presence"),
                colors: colors
            ) {
                Button {
                    activeSheet = .status
                } label: {
                    ReChordSettingsRow(
                        icon: "record.circle",
                        title: ReChordL10n.string("status", fallback: "Status"),
                        value: ReChordL10n.string(
                            resolvedStatus.labelLocalizationKey,
                            fallback: resolvedStatus.fallbackLabel
                        ),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)

                ReChordRowDivider(colors: colors)

                Button {
                    activeSheet = .activityType
                } label: {
                    ReChordSettingsRow(
                        icon: "slider.horizontal.3",
                        title: ReChordL10n.string("activity", fallback: "Activity"),
                        value: ReChordL10n.string(
                            resolvedActivityKind.labelLocalizationKey,
                            fallback: resolvedActivityKind.fallbackLabel
                        ),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)

                ReChordRowDivider(colors: colors)

                Button {
                    activeSheet = .activityName
                } label: {
                    ReChordSettingsRow(
                        icon: "tag",
                        title: ReChordL10n.string("name", fallback: "Name"),
                        subtitle: effectiveHeading,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            }

            ReChordSettingsGroup(
                header: ReChordL10n.string("buttons", fallback: "Buttons"),
                footer: ReChordL10n.string(
                    "discord_buttons_footer",
                    fallback: "{song_name}, {artist_name} and {album_name} are replaced with the track. The first button opens the song on YouTube Music and the second opens this project."
                ),
                colors: colors
            ) {
                buttonToggleEditorRow(
                    title: ReChordL10n.string("first_button", fallback: "First button"),
                    subtitle: settings.discordButton1Text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? DiscordRPCFormatter.defaultButton1
                        : settings.discordButton1Text,
                    isOn: Binding(
                        get: { settings.discordButton1Visible },
                        set: { settings.discordButton1Visible = $0 }
                    ),
                    onTap: { activeSheet = .button1 }
                )

                ReChordRowDivider(colors: colors)

                buttonToggleEditorRow(
                    title: ReChordL10n.string("second_button", fallback: "Second button"),
                    subtitle: settings.discordButton2Text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? DiscordRPCFormatter.defaultButton2
                        : settings.discordButton2Text,
                    isOn: Binding(
                        get: { settings.discordButton2Visible },
                        set: { settings.discordButton2Visible = $0 }
                    ),
                    onTap: { activeSheet = .button2 }
                )
            }
        }
    }

    private func buttonToggleEditorRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        onTap: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 14) {
                    Image(systemName: "rectangle.and.hand.point.up.left")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 22, height: 22, alignment: .center)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle(title, isOn: isOn)
                .labelsHidden()
                .tint(colors.isDark ? Color(white: 0.45) : .black)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
    }

    // MARK: - Live Preview Group

    private var previewGroup: some View {
        ReChordSettingsGroup(
            header: ReChordL10n.string("preview", fallback: "Preview"),
            footer: player?.currentSong == nil
                ? ReChordL10n.string("play_to_preview", fallback: "Play a track to preview it live.")
                : nil,
            colors: colors
        ) {
            DiscordRichPresencePreviewCard(
                song: player?.currentSong,
                positionSeconds: player?.clock.currentTime ?? 0,
                durationSeconds: player?.clock.duration ?? 0,
                heading: effectiveHeading,
                verb: ReChordL10n.string(
                    resolvedActivityKind.verbLocalizationKey,
                    fallback: resolvedActivityKind.fallbackVerb
                ),
                useDetails: settings.discordUseDetails,
                audioQuality: previewAudioBottomLine,
                button1Text: settings.discordButton1Text,
                button1Visible: settings.discordButton1Visible,
                button2Text: settings.discordButton2Text,
                button2Visible: settings.discordButton2Visible,
                colors: colors
            )
        }
    }

    // MARK: - Modal Sheets

    @ViewBuilder
    private func sheetContent(for sheet: ActiveSheet) -> some View {
        switch sheet {
        case .token:
            DiscordTextValueEditorSheet(
                title: ReChordL10n.string("discord_token", fallback: "Discord token"),
                message: ReChordL10n.string(
                    "discord_token_description",
                    fallback: "Paste your Discord account token. It stays encrypted on this device and is sent only to Discord."
                ),
                placeholder: ReChordL10n.string("discord_token", fallback: "Discord token"),
                initialValue: "",
                isSecure: true,
                errorMessage: tokenSheetError,
                colors: colors
            ) { raw in
                let trimmed = DiscordRPCFormatter.normalizeLegacyToken(raw)
                guard DiscordRPCFormatter.isLegacyTokenShape(trimmed) else {
                    tokenSheetError = ReChordL10n.string("discord_token_rejected", fallback: "Discord rejected that token.")
                    return
                }
                tokenSheetError = nil
                activeSheet = nil
                connectLegacyToken(trimmed)
            }

        case .status:
            DiscordChoicePickerSheet(
                title: ReChordL10n.string("status", fallback: "Status"),
                message: ReChordL10n.string("status_dialog_message", fallback: "Status shown on your Discord avatar."),
                options: DiscordPresenceStatus.allCases.map { item in
                    DiscordChoiceOption(
                        id: item.rawValue,
                        label: ReChordL10n.string(item.labelLocalizationKey, fallback: item.fallbackLabel),
                        detail: ReChordL10n.string(item.detailLocalizationKey, fallback: item.fallbackDetail)
                    )
                },
                selectedId: resolvedStatus.rawValue,
                colors: colors
            ) { chosen in
                settings.discordStatus = chosen
            }

        case .activityType:
            DiscordChoicePickerSheet(
                title: ReChordL10n.string("activity", fallback: "Activity"),
                message: ReChordL10n.string("activity_dialog_message", fallback: "Choose how the activity reads on your profile."),
                options: DiscordActivityKind.allCases.map { kind in
                    let verb = ReChordL10n.string(kind.verbLocalizationKey, fallback: kind.fallbackVerb)
                    return DiscordChoiceOption(
                        id: kind.rawValue,
                        label: ReChordL10n.string(kind.labelLocalizationKey, fallback: kind.fallbackLabel),
                        detail: "\"\(verb) \(effectiveHeading)\""
                    )
                },
                selectedId: resolvedActivityKind.rawValue,
                colors: colors
            ) { chosen in
                settings.discordActivityKind = chosen
            }

        case .artworkSource:
            DiscordChoicePickerSheet(
                title: ReChordL10n.string("discord_artwork_source", fallback: "Album artwork source"),
                message: ReChordL10n.string(
                    "discord_artwork_source_dialog_message",
                    fallback: "Choose which online catalog looks up album covers when playing local or network files."
                ),
                options: DiscordArtworkSource.allCases.map { source in
                    DiscordChoiceOption(
                        id: source.rawValue,
                        label: ReChordL10n.string(source.labelLocalizationKey, fallback: source.fallbackLabel),
                        detail: ReChordL10n.string(source.detailLocalizationKey, fallback: source.fallbackDetail)
                    )
                },
                selectedId: resolvedArtworkSource.rawValue,
                colors: colors
            ) { chosen in
                settings.discordArtworkSource = chosen
            }

        case .activityName:
            DiscordTextValueEditorSheet(
                title: ReChordL10n.string("name", fallback: "Name"),
                message: ReChordL10n.format(
                    "activity_name_message",
                    fallback: "What follows the verb on the profile. Leave it empty to use %@.",
                    DiscordRPCFormatter.defaultAppName
                ),
                placeholder: DiscordRPCFormatter.defaultAppName,
                initialValue: settings.discordActivityName,
                colors: colors
            ) { newValue in
                settings.discordActivityName = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                activeSheet = nil
            }

        case .button1:
            DiscordTextValueEditorSheet(
                title: ReChordL10n.string("first_button", fallback: "First button"),
                message: ReChordL10n.string(
                    "discord_button_variables",
                    fallback: "{song_name}, {artist_name} and {album_name} are replaced with the current track."
                ),
                placeholder: DiscordRPCFormatter.defaultButton1,
                initialValue: settings.discordButton1Text,
                showTemplateChips: true,
                colors: colors
            ) { newValue in
                settings.discordButton1Text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                activeSheet = nil
            }

        case .button2:
            DiscordTextValueEditorSheet(
                title: ReChordL10n.string("second_button", fallback: "Second button"),
                message: ReChordL10n.string(
                    "discord_button_variables",
                    fallback: "{song_name}, {artist_name} and {album_name} are replaced with the current track."
                ),
                placeholder: DiscordRPCFormatter.defaultButton2,
                initialValue: settings.discordButton2Text,
                showTemplateChips: true,
                colors: colors
            ) { newValue in
                settings.discordButton2Text = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                activeSheet = nil
            }
        }
    }

    // MARK: - Auth Flows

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
        if !hasLegacy {
            settings.discordUsername = ""
            settings.discordDisplayName = ""
            settings.discordAvatarHash = ""
        }
        onStatusChanged?(hasLegacy)
    }

    private func signInWithOAuth() {
        guard let session = DiscordOAuthClient.startAuthorizationSession() else {
            authErrorMessage = ReChordL10n.string(
                "discord_oauth_error_failed",
                fallback: "Discord sign-in could not be completed. Please try again."
            )
            return
        }
        isAuthenticating = true
        authErrorMessage = nil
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
                    settings.discordUsername = profile.username
                    settings.discordDisplayName = profile.displayName
                    if let url = DiscordRPCFormatter.avatarURL(userId: profile.id, avatarHash: profile.avatarHash) {
                        settings.discordAvatarHash = url.absoluteString
                    } else {
                        settings.discordAvatarHash = ""
                    }
                    settings.discordRpcEnabled = true
                    authMode = .oauth
                    onStatusChanged?(true)
                    NotificationCenter.default.post(name: .rechordDiscordCredentialsDidChange, object: nil)
                case .invalidState, .error:
                    authErrorMessage = ReChordL10n.string(
                        "discord_oauth_error_failed",
                        fallback: "Discord sign-in could not be completed. Please try again."
                    )
                }
            } catch ASWebAuthenticationSessionError.canceledLogin {
                authErrorMessage = nil
            } catch {
                if !Task.isCancelled {
                    authErrorMessage = ReChordL10n.string(
                        "discord_oauth_error_failed",
                        fallback: "Discord sign-in could not be completed. Please try again."
                    )
                }
            }
        }
    }

    private func connectLegacyToken(_ trimmedToken: String) {
        authTask?.cancel()
        authTask = Task {
            await DiscordOAuthClient.shared.clearTokens()
            await DiscordAccountStore.shared.setToken(trimmedToken)
            guard !Task.isCancelled else { return }
            // Match Android DiscordScreen.kt: save shape-validated token without probing REST /users/@me;
            // Gateway READY populates displayName, username, and avatar (and close code 4004 flags invalid tokens).
            settings.discordRpcEnabled = true
            authMode = .legacyToken
            onStatusChanged?(true)
            NotificationCenter.default.post(name: .rechordDiscordCredentialsDidChange, object: nil)
        }
    }

    private func disconnectAccount() {
        authTask?.cancel()
        authTask = Task {
            await DiscordOAuthClient.shared.clearTokens()
            await DiscordAccountStore.shared.setToken(nil)
            guard !Task.isCancelled else { return }
            settings.discordRpcEnabled = false
            settings.discordUsername = ""
            settings.discordDisplayName = ""
            settings.discordAvatarHash = ""
            authMode = .disconnected
            authErrorMessage = nil
            onStatusChanged?(false)
            NotificationCenter.default.post(name: .rechordDiscordCredentialsDidChange, object: nil)
        }
    }
}

