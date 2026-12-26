// Settings — Apple Watch companion status & Now Playing WatchConnectivity sync.
// SideStore-safe iOS companion view (no secondary watchOS target required).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

struct AppleWatchSettingsView: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.openURL) private var openURL

    private var bridge: AppleWatchBridge { AppleWatchBridge.shared }

    private var statusTitle: String {
        switch bridge.status {
        case .reachable:
            return ReChordL10n.string("apple_watch_status_reachable", fallback: "Apple Watch reachable")
        case .connected:
            return ReChordL10n.string("apple_watch_status_connected", fallback: "Apple Watch connected")
        case .watchAppNotInstalled:
            return ReChordL10n.string("apple_watch_status_paired", fallback: "Apple Watch paired")
        case .notPaired:
            return ReChordL10n.string("apple_watch_status_none", fallback: "No Apple Watch paired")
        case .activating:
            return ReChordL10n.string("apple_watch_status_checking", fallback: "Checking Apple Watch…")
        case .unsupported:
            return ReChordL10n.string("apple_watch_status_unavailable", fallback: "Apple Watch unavailable")
        }
    }

    private var statusSubtitle: String {
        if let err = bridge.lastError, !err.isEmpty {
            return err
        }
        switch bridge.status {
        case .reachable, .connected:
            if let synced = bridge.lastSyncedAt {
                let formatter = RelativeDateTimeFormatter()
                formatter.unitsStyle = .abbreviated
                let rel = formatter.localizedString(for: synced, relativeTo: Date())
                return "\(ReChordL10n.string("apple_watch_last_synced", fallback: "Last synced")) \(rel)"
            }
            return ReChordL10n.string(
                "apple_watch_connected_desc",
                fallback: "Ready to sync Now Playing and playback controls"
            )
        case .watchAppNotInstalled:
            return ReChordL10n.string(
                "apple_watch_media_controls_desc",
                fallback: "System Now Playing controls are active on your watch"
            )
        case .notPaired:
            return ReChordL10n.string(
                "apple_watch_pair_desc",
                fallback: "Pair an Apple Watch in the Watch app to control playback from your wrist"
            )
        case .activating:
            return ReChordL10n.string("apple_watch_checking_desc", fallback: "Contacting WatchConnectivity session")
        case .unsupported:
            return ReChordL10n.string(
                "apple_watch_unsupported_desc",
                fallback: "WatchConnectivity is only available on iPhone"
            )
        }
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("apple_watch_connection", fallback: "Connection"),
                    footer: ReChordL10n.string(
                        "apple_watch_connection_footer",
                        fallback: "Playback controls, track info, and artwork automatically appear in Apple Watch Now Playing whenever music plays on your iPhone."
                    ),
                    colors: colors
                ) {
                    HStack(spacing: 14) {
                        Image(systemName: bridge.isPaired ? "applewatch.radiowaves.left.and.right" : "applewatch")
                            .font(.system(size: 18))
                            .foregroundStyle(colors.onBackground)
                            .frame(width: 24, height: 24)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(statusTitle)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                            Text(statusSubtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 8)

                        Button {
                            bridge.refresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .frame(width: 36, height: 36)
                                .background(colors.surfaceVariant, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ReChordL10n.string("refresh", fallback: "Refresh"))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    #if os(iOS)
                    if let watchAppURL = URL(string: "itms-watchs://") {
                        ReChordRowDivider(colors: colors)
                        Button {
                            openURL(watchAppURL)
                        } label: {
                            ReChordSettingsRow(
                                icon: "arrow.up.forward.app",
                                title: ReChordL10n.string("open_watch_app", fallback: "Open Apple Watch app"),
                                subtitle: ReChordL10n.string(
                                    "open_watch_app_subtitle",
                                    fallback: "Manage pairing and Now Playing auto-launch"
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    #endif
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("apple_watch_sync_header", fallback: "Now Playing & Controls"),
                    footer: ReChordL10n.string(
                        "apple_watch_sync_footer",
                        fallback: "Uses Apple WatchConnectivity when a companion session is active without requiring an extra Watch App ID."
                    ),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "waveform",
                        title: ReChordL10n.string("apple_watch_sync_now_playing", fallback: "Sync Now Playing"),
                        subtitle: ReChordL10n.string(
                            "apple_watch_sync_now_playing_subtitle",
                            fallback: "Keep track metadata and remote playback commands synced with Apple Watch"
                        ),
                        isOn: Binding(
                            get: { settings.appleWatchSyncEnabled },
                            set: { settings.appleWatchSyncEnabled = $0 }
                        ),
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "text.quote",
                        title: ReChordL10n.string("apple_watch_show_lyrics", fallback: "Share active lyrics line"),
                        subtitle: ReChordL10n.string(
                            "apple_watch_show_lyrics_subtitle",
                            fallback: "Include the current synced lyric line in Watch updates"
                        ),
                        isOn: Binding(
                            get: { settings.appleWatchShowLyrics && settings.appleWatchSyncEnabled },
                            set: { settings.appleWatchShowLyrics = $0 }
                        ),
                        disabled: !settings.appleWatchSyncEnabled,
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("apple_watch", fallback: "ReChord for Apple Watch"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            bridge.refresh()
        }
    }
}
