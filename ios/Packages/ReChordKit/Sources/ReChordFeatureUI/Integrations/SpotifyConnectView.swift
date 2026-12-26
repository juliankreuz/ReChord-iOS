// Spotify Connect integration view (WebView login + manual sp_dc fallback).
// Extracted from DiscordAndSpotifySettingsView.swift to keep files well under 1,000 lines.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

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
