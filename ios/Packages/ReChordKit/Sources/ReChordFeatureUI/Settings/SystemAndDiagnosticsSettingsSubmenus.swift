// Settings — Miscellaneous, Secure DNS, Diagnostics, Language & shared choice picker.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Category 9: Miscellaneous (Android SettingsMiscellaneousSection Parity)

struct MiscellaneousSettingsSubmenu: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var isLocalOnly: Bool {
        settings.appMode == .localOnly
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("miscellaneous", fallback: "Miscellaneous"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "hand.draw",
                        title: ReChordL10n.string("play_next_on_swipe", fallback: "Play next on swipe"),
                        subtitle: ReChordL10n.string(
                            "play_next_on_swipe_subtitle",
                            fallback: "Swiping a track queues it next instead of at the end"
                        ),
                        isOn: Binding(
                            get: { settings.playNextOnSwipe },
                            set: { settings.playNextOnSwipe = $0 }
                        ),
                        colors: colors
                    )

                    if !isLocalOnly {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "repeat.1",
                            title: ReChordL10n.string("dont_repeat_songs", fallback: "Don't repeat songs"),
                            subtitle: ReChordL10n.string(
                                "dont_repeat_songs_subtitle",
                                fallback: "Avoid re-adding recently played tracks in auto-generated queues"
                            ),
                            isOn: Binding(
                                get: { settings.dontRepeatSongs },
                                set: { settings.dontRepeatSongs = $0 }
                            ),
                            colors: colors
                        )
                    }

                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "rectangle.topthird.inset.filled",
                        title: ReChordL10n.string("hide_status_bar_in_player", fallback: "Hide status bar in player"),
                        subtitle: ReChordL10n.string(
                            "hide_status_bar_in_player_subtitle",
                            fallback: "Full-bleed immersive Now Playing view"
                        ),
                        isOn: Binding(
                            get: { settings.hideStatusBarInPlayer },
                            set: { settings.hideStatusBarInPlayer = $0 }
                        ),
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "clock.arrow.circlepath",
                        title: ReChordL10n.string("show_queue_history", fallback: "Show queue history"),
                        subtitle: ReChordL10n.string(
                            "show_queue_history_subtitle",
                            fallback: "Keep previously played tracks visible above the current song"
                        ),
                        isOn: Binding(
                            get: { settings.showQueueHistory },
                            set: { settings.showQueueHistory = $0 }
                        ),
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "eye.slash",
                        title: ReChordL10n.string("hide_song_status", fallback: "Hide song status"),
                        subtitle: ReChordL10n.string(
                            "hide_song_status_subtitle",
                            fallback: "Hide the \"Playing from …\" origin label in Now Playing"
                        ),
                        isOn: Binding(
                            get: { settings.hideSongStatus },
                            set: { settings.hideSongStatus = $0 }
                        ),
                        colors: colors
                    )

                    if !isLocalOnly {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "waveform.badge.magnifyingglass",
                            title: ReChordL10n.string("smart_version_alignment", fallback: "Smart version alignment"),
                            subtitle: ReChordL10n.string(
                                "smart_version_alignment_subtitle",
                                fallback: "Align playhead position when switching between audio and music video versions"
                            ),
                            isOn: Binding(
                                get: { settings.smartVersionAlignment },
                                set: { settings.smartVersionAlignment = $0 }
                            ),
                            colors: colors
                        )

                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "sparkles",
                            title: ReChordL10n.string("show_best_part", fallback: "Show best part"),
                            subtitle: ReChordL10n.string(
                                "show_best_part_subtitle",
                                fallback: "Highlight the most replayed section on the scrubber when available"
                            ),
                            isOn: Binding(
                                get: { settings.showBestPart },
                                set: { settings.showBestPart = $0 }
                            ),
                            colors: colors
                        )
                    }

                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "info.square",
                        title: ReChordL10n.string("show_nerd_stats", fallback: "Show nerd stats"),
                        subtitle: ReChordL10n.string(
                            "show_nerd_stats_subtitle",
                            fallback: "Display live codec, sample rate, and output route telemetry"
                        ),
                        isOn: Binding(
                            get: { settings.showNerdStats },
                            set: { settings.showNerdStats = $0 }
                        ),
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "hand.tap",
                        title: ReChordL10n.string("haptic_feedback", fallback: "Haptic feedback"),
                        subtitle: ReChordL10n.string(
                            "haptic_feedback_subtitle",
                            fallback: "Subtle tactile confirmation on transport and scrubber actions"
                        ),
                        isOn: Binding(
                            get: { settings.hapticFeedback },
                            set: { settings.hapticFeedback = $0 }
                        ),
                        colors: colors
                    )
                }

                if !isLocalOnly {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("network", fallback: "Network"),
                        footer: ReChordL10n.string(
                            "secure_dns_footer",
                            fallback: "Encrypts DNS lookups over HTTPS inside ReChord without changing system settings. Local and LAN addresses stay on system DNS."
                        ),
                        colors: colors
                    ) {
                        NavigationLink {
                            SecureDnsSettingsView(settings: settings)
                        } label: {
                            ReChordSettingsRow(
                                icon: "lock.shield",
                                title: ReChordL10n.string("secure_dns", fallback: "Secure DNS"),
                                subtitle: settings.secureDnsMode == .off
                                    ? "DNS-over-HTTPS"
                                    : (settings.secureDnsMode == .custom && !settings.secureDnsCustomUrl.isEmpty
                                        ? settings.secureDnsCustomUrl
                                        : (settings.secureDnsMode.endpointURLString ?? settings.secureDnsMode.displayName)),
                                value: settings.secureDnsMode.displayName,
                                showChevron: true,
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
        .navigationTitle(ReChordL10n.string("miscellaneous", fallback: "Miscellaneous"))
    }
}

// MARK: - Secure DNS (DNS-over-HTTPS) Settings (Upstream v1.31.0 Parity)

struct SecureDnsSettingsView: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customUrlDraft: String = ""
    @State private var validationError: String?

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("secure_dns_provider", fallback: "DNS-over-HTTPS Provider"),
                    footer: "Applies encrypted DNS resolution natively via Apple Network.framework without requiring a VPN profile.",
                    topSpacing: 16,
                    colors: colors
                ) {
                    ForEach(Array(SecureDnsMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            selectMode(mode)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.displayName)
                                        .font(.system(size: 16))
                                        .foregroundStyle(colors.onBackground)
                                    if let endpoint = mode.endpointURLString {
                                        Text(endpoint)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if settings.secureDnsMode == mode {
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

                if settings.secureDnsMode == .custom {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("secure_dns_custom_url_label", fallback: "DNS-over-HTTPS URL"),
                        footer: "Must be a valid HTTPS URL (for example, https://dns.example.com/dns-query).",
                        colors: colors
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            TextField("https://dns.example.com/dns-query", text: $customUrlDraft)
                                .font(.system(size: 15))
                                .foregroundStyle(colors.onBackground)
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                #endif
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.background.opacity(0.6))
                                )

                            Button {
                                applyCustomURL()
                            } label: {
                                Text(ReChordL10n.string("apply", fallback: "Apply"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.onPrimary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(colors.primary)
                                    )
                            }
                            .buttonStyle(.plain)

                            if let validationError {
                                Text(validationError)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(ReChordPalette.accentRed)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("secure_dns", fallback: "Secure DNS"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            customUrlDraft = settings.secureDnsCustomUrl
        }
    }

    private func selectMode(_ mode: SecureDnsMode) {
        validationError = nil
        settings.secureDnsMode = mode
        if mode != .custom {
            SecureDnsManager.shared.apply(mode: mode, customUrl: settings.secureDnsCustomUrl)
        } else if let normalized = SecureDnsConfig.normalizeCustomURL(customUrlDraft) {
            settings.secureDnsCustomUrl = normalized.absoluteString
            SecureDnsManager.shared.apply(mode: .custom, customUrl: normalized.absoluteString)
        }
    }

    private func applyCustomURL() {
        guard let normalized = SecureDnsConfig.normalizeCustomURL(customUrlDraft) else {
            validationError = ReChordL10n.string(
                "secure_dns_custom_url_invalid",
                fallback: "Enter a valid https:// URL without credentials"
            )
            return
        }
        validationError = nil
        customUrlDraft = normalized.absoluteString
        settings.secureDnsCustomUrl = normalized.absoluteString
        settings.secureDnsMode = .custom
        SecureDnsManager.shared.apply(mode: .custom, customUrl: normalized.absoluteString)
    }
}

// MARK: - Category 10: Diagnostics

struct DiagnosticsSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var copied = false

    private var diagnosticText: String {
        let fmt = player.activeFormat
        let score = player.fidelityAssessment
        return """
        \(ReChordVersion.displayLabel) (iOS)
        App Mode: \(player.settings.appMode.displayName)
        Skin: \(player.settings.nowPlayingSkin.displayName) · Theme: \(player.settings.preferredTheme.displayName)
        Active Track: \(player.currentSong?.title ?? "None") — \(player.currentSong?.artist ?? "—")
        Audio Route: \(fmt.outputPortName) (\(fmt.routeKind.displayName))
        Format: \(fmt.codecName ?? "—") · Source \(fmt.sourceSampleRateHz ?? 0) Hz / \(fmt.sourceBitDepth ?? 0)-bit → Output \(fmt.outputSampleRateHz ?? 0) Hz
        Fidelity Score: \(score.score)/100 (\(score.outputLabel))
        Pure Path: \(player.isEffectivePurePathActive ? (player.isAutoUsbPurePathActive ? "Auto (USB DAC)" : "On") : "Off") · Direct Output: \(player.isDirectOutputGraphActive ? "Yes" : "No") · EQ: \(player.activeEqualizerStatusLabel)
        Video Track Available: \(player.hasActiveVideoTrack ? "Yes" : "No")
        Last Error: \(player.lastError ?? "None")
        """
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Live Telemetry", colors: colors) {
                    ReChordSettingsRow(
                        icon: "waveform.path.ecg",
                        title: "Fidelity Score",
                        subtitle: player.fidelityAssessment.outputLabel,
                        value: "\(player.fidelityAssessment.score)/100",
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "hifispeaker",
                        title: "Active Output Route",
                        value: player.activeFormat.outputPortName,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "cpu",
                        title: "On-Device MetricKit",
                        subtitle: "Zero external telemetry · local hitch & crash logs only",
                        badge: "Active",
                        colors: colors
                    )
                    if let err = player.lastError {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsRow(
                            icon: "exclamationmark.triangle",
                            title: "Last Playback Message",
                            subtitle: err,
                            colors: colors
                        )
                    }
                }

                ReChordSettingsGroup(header: "Export Report", colors: colors) {
                    Button {
                        copyPlaybackDiagnosticLog(player: player)
                        copied = true
                    } label: {
                        ReChordSettingsRow(
                            icon: copied ? "checkmark.circle" : "doc.on.clipboard",
                            title: copied ? "Copied Diagnostic Snapshot" : "Copy Diagnostic Log",
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    ShareLink(item: diagnosticText) {
                        ReChordSettingsRow(
                            icon: "square.and.arrow.up",
                            title: "Share Diagnostic Report",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Diagnostics")
    }
}

// MARK: - Category 11: Language

struct LanguageSettingsSubmenu: View {
    let settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var locales: [(code: String, label: String)] {
        [
            ("system", ReChordL10n.string("system_default", fallback: "System Default")),
            ("en", "English"),
            ("de", "Deutsch"),
            ("es", "Español"),
            ("fr", "Français"),
            ("he", "עברית"),
            ("hi", "हिन्दी"),
            ("id", "Bahasa Indonesia"),
            ("it", "Italiano"),
            ("ja", "日本語"),
            ("ko", "한국어"),
            ("pl", "Polski"),
            ("pt", "Português"),
            ("ru", "Русский"),
            ("th", "ไทย"),
            ("tr", "Türkçe"),
            ("vi", "Tiếng Việt"),
            ("zh-Hans", "简体中文"),
            ("zh-Hant", "繁體中文"),
            ("zh-HK", "繁體中文（香港）"),
            ("zh-TW", "繁體中文（台灣）"),
        ]
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                #if os(iOS)
                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("ios_per_app_language", fallback: "iOS App Language"),
                        footer: ReChordL10n.string(
                            "ios_per_app_language_footer",
                            fallback: "iOS applies app interface localization via Settings › ReChord › Language."
                        ),
                        colors: colors
                    ) {
                        Link(destination: settingsURL) {
                            ReChordSettingsRow(
                                icon: "gear",
                                title: ReChordL10n.string("open_ios_language_settings", fallback: "Open iOS Language Settings"),
                                showChevron: true,
                                colors: colors
                            )
                        }
                    }
                }
                #endif

                ReChordSettingsGroup(
                    header: ReChordL10n.string("preferred_content_language", fallback: "Preferred Content & Lyrics Language"),
                    footer: ReChordL10n.string(
                        "preferred_content_language_footer",
                        fallback: "Sets your preferred language for music metadata and lyrics. Change the app interface language in iOS Settings above."
                    ),
                    colors: colors
                ) {
                    ForEach(Array(locales.enumerated()), id: \.element.code) { idx, item in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            settings.appLanguageCode = item.code
                        } label: {
                            HStack {
                                Text(item.label)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if settings.appLanguageCode == item.code {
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
        .navigationTitle(ReChordL10n.string("language", fallback: "Language"))
    }
}

// MARK: - Generic Monochrome Choice Picker

struct StringChoicePickerView: View {
    let title: String
    let options: [String]
    @Binding var selection: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(colors: colors) {
                ForEach(Array(options.enumerated()), id: \.element) { idx, opt in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = opt
                    } label: {
                        HStack {
                            Text(opt)
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            if selection == opt {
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
        .navigationTitle(title)
    }
}
