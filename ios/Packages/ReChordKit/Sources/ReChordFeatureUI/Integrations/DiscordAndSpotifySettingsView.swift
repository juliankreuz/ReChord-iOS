// Discord Rich Presence & Spotify Connect integration views.
import AuthenticationServices
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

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
    @State private var showSignInSheet = false
    @State private var showManualTokenEntry = false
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
                    header: ReChordL10n.string("spotify", fallback: "Spotify"),
                    footer: ReChordL10n.string(
                        "spotify_connect_subtitle",
                        fallback: "Sign in to load your playlists. Playback uses YouTube Music."
                    ),
                    topSpacing: 16,
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            showSignInSheet = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "safari")
                                    .font(.system(size: 15, weight: .semibold))
                                Text(ReChordL10n.string("spotify_sign_in", fallback: "Sign in with Spotify"))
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

                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                showManualTokenEntry.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(ReChordL10n.string("spotify_use_spdc_token", fallback: "Use sp_dc token"))
                                    .font(.system(size: 14, weight: .medium))
                                Image(systemName: showManualTokenEntry ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(colors.outline, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)

                        if showManualTokenEntry {
                            SecureField(
                                ReChordL10n.string("spdc_token", fallback: "sp_dc token"),
                                text: $cookieInput
                            )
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
                                guard let normalized = SpotifyWebAuthPolicy.normalizeManualSpDcInput(cookieInput) else {
                                    statusMessage = "Enter a valid sp_dc cookie value."
                                    return
                                }
                                Task {
                                    await SpotifyAccountStore.shared.setCookie(normalized)
                                    cookieInput = ""
                                    showManualTokenEntry = false
                                    isConnected = true
                                    statusMessage = "Spotify session saved securely to iOS Keychain."
                                    onStatusChanged?(true)
                                }
                            } label: {
                                Text(ReChordL10n.string("save", fallback: "Save"))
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
        .navigationTitle(ReChordL10n.string("spotify", fallback: "Spotify"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showSignInSheet) {
            SpotifySignInSheet {
                Task {
                    let connected = await SpotifyAccountStore.shared.isConnected()
                    cookieInput = ""
                    showManualTokenEntry = false
                    isConnected = connected
                    if isConnected {
                        statusMessage = "Spotify session saved securely to iOS Keychain."
                    }
                    onStatusChanged?(isConnected)
                }
            }
        }
        .task {
            let connected = await SpotifyAccountStore.shared.isConnected()
            isConnected = connected
            onStatusChanged?(isConnected)
        }
        .onDisappear {
            cookieInput = ""
        }
        .confirmationDialog(
            ReChordL10n.string("spotify_disconnect", fallback: "Disconnect"),
            isPresented: $showDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button(ReChordL10n.string("spotify_disconnect", fallback: "Disconnect"), role: .destructive) {
                Task {
                    await SpotifyAccountStore.shared.setCookie(nil)
                    await SpotifyWebSessionCleaner.clear()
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
