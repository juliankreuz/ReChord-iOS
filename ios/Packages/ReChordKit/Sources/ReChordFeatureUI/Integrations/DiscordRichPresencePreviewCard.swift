// ReChordFeatureUI — Discord Account Header, Dismissible Notice, Live Rich Presence Preview & Editor Sheets.
// Aligned 1:1 with Android DiscordScreen.kt (strict monochrome + Apple iOS HIG).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

// MARK: - Discord Account Header Card (Android DiscordAccountCard Parity)

struct DiscordAccountHeaderCard: View {
    let connected: Bool
    let sessionExpired: Bool
    let authorizing: Bool
    let displayName: String
    let username: String
    let avatarURL: URL?
    let status: DiscordPresenceStatus
    let colors: ReChordColors
    let onConnect: () -> Void

    private var needsConnect: Bool {
        (!connected || sessionExpired) && !authorizing
    }

    private var primaryTitle: String {
        if authorizing {
            return ReChordL10n.string("discord_connecting", fallback: "Connecting to Discord…")
        }
        if connected {
            let trimmedDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedDisplay.isEmpty { return trimmedDisplay }
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUser.isEmpty { return trimmedUser }
            return ReChordL10n.string("discord_account", fallback: "Discord account")
        }
        return ReChordL10n.string("discord", fallback: "Discord")
    }

    private var secondarySubtitle: String {
        if authorizing {
            return ReChordL10n.string("discord_sign_in", fallback: "Sign in with Discord")
        }
        if sessionExpired {
            return ReChordL10n.string("discord_session_expired", fallback: "Session expired — tap to sign in again")
        }
        if connected {
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedUser.isEmpty
                ? ReChordL10n.string("connected", fallback: "Connected")
                : "@\(trimmedUser)"
        }
        return ReChordL10n.string("tap_to_connect", fallback: "Tap to connect")
    }

    private var statusDotColor: Color {
        switch status {
        case .online: return Color(red: 0.14, green: 0.65, blue: 0.35)
        case .idle: return Color(red: 0.94, green: 0.69, blue: 0.20)
        case .dnd: return ReChordPalette.accentRed
        }
    }

    var body: some View {
        Button {
            if needsConnect {
                onConnect()
            }
        } label: {
            HStack(spacing: 14) {
                avatarView

                VStack(alignment: .leading, spacing: 2) {
                    Text(primaryTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)

                    Text(secondarySubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(sessionExpired ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if authorizing {
                    ProgressView()
                        .controlSize(.small)
                } else if needsConnect {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!needsConnect)
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    private var avatarView: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .fill(colors.isAmoled ? Color(white: 0.14) : colors.onBackground.opacity(0.08))

                Image(systemName: "gamecontroller.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)

                if connected, let avatarURL {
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

            if connected && !sessionExpired {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .stroke(colors.surfaceVariant, lineWidth: 2.5)
                    )
                    .offset(x: 1, y: 1)
            }
        }
        .frame(width: 52, height: 52)
    }
}

// MARK: - Dismissible Notice Card (Android NoticeCard Parity)

struct DiscordNoticeCard: View {
    let text: String
    let colors: ReChordColors
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(colors.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button(action: onDismiss) {
                    Text(ReChordL10n.string("got_it", fallback: "Got it"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .padding(.horizontal, 16)
        .padding(.top, 20)
    }
}

// MARK: - Live Rich Presence Preview Card (Android RichPresencePreview Parity)

struct DiscordRichPresencePreviewCard: View {
    let song: Song?
    let positionSeconds: Double
    let durationSeconds: Double
    let heading: String
    let verb: String
    let useDetails: Bool
    let audioQuality: String?
    let button1Text: String
    let button1Visible: Bool
    let button2Text: String
    let button2Visible: Bool
    let colors: ReChordColors
    @Environment(\.openURL) private var openURL

    private var displayTitle: String {
        song?.title ?? ReChordL10n.string("widget_preview_title", fallback: "Midnight City")
    }

    private var displayArtist: String {
        song?.artist ?? ReChordL10n.string("widget_preview_artist", fallback: "M83")
    }

    private var effectivePositionSec: Double {
        if song != nil {
            return max(0, positionSeconds)
        }
        return 64
    }

    private var effectiveDurationSec: Double {
        if song != nil {
            if durationSeconds > 0 { return durationSeconds }
            return max(0, song?.durationSeconds ?? 0)
        }
        return 227
    }

    private var trackURL: URL? {
        guard let song, let urlStr = DiscordRPCFormatter.watchURL(for: song) else { return nil }
        return URL(string: urlStr)
    }

    private func resolvedLabel(_ raw: String, fallback: String) -> String {
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : raw
        let expanded = song.map { DiscordRPCFormatter.resolveVariables(base, song: $0) } ?? base
        return DiscordRPCFormatter.sanitizeButtonLabel(expanded, fallback: fallback)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(verb) \(heading)".uppercased())
                .font(.system(size: 11, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)

            Spacer().frame(height: 12)

            HStack(alignment: .top, spacing: 12) {
                artworkSleeve

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayTitle)
                        .font(.system(size: 15, weight: useDetails ? .bold : .regular))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)

                    Text(displayArtist)
                        .font(.system(size: 14, weight: useDetails ? .regular : .bold))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)

                    if let audioQuality, !audioQuality.isEmpty {
                        Text(audioQuality)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    Spacer().frame(height: 8)

                    progressBar
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if button1Visible && (song == nil || trackURL != nil) {
                Spacer().frame(height: 12)
                presenceButton(
                    label: resolvedLabel(button1Text, fallback: DiscordRPCFormatter.defaultButton1),
                    enabled: trackURL != nil
                ) {
                    if let trackURL {
                        openURL(trackURL)
                    }
                }
            }

            if button2Visible {
                Spacer().frame(height: 8)
                presenceButton(
                    label: resolvedLabel(button2Text, fallback: DiscordRPCFormatter.defaultButton2),
                    enabled: true
                ) {
                    if let url = URL(string: DiscordRPCFormatter.projectURL) {
                        openURL(url)
                    }
                }
            }
        }
        .padding(16)
    }

    private var artworkSleeve: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(colors.outline.opacity(0.6))

            if let song {
                SongArtworkView(
                    song: song,
                    size: 84,
                    cornerRadius: 6,
                    showsPlaceholderSymbol: true,
                    placeholderColor: colors.outline.opacity(0.4),
                    showBorder: false
                )
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.65))
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(colors.outline, lineWidth: 0.75)
        )
    }

    private var progressBar: some View {
        let ratio: Double = effectiveDurationSec > 0
            ? min(1, max(0, effectivePositionSec / effectiveDurationSec))
            : 0
        return VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(colors.outline.opacity(0.65))
                    Capsule()
                        .fill(colors.onBackground)
                        .frame(width: max(0, geo.size.width * ratio))
                }
            }
            .frame(height: 3)

            HStack {
                Text(Self.formatClock(effectivePositionSec))
                Spacer()
                Text(Self.formatClock(effectiveDurationSec))
            }
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(colors.onSurfaceVariant)
        }
    }

    private func presenceButton(label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(colors.isDark ? Color(white: 0.22) : colors.onBackground.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.65)
    }

    private static func formatClock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Choice & Text Value Sheets (Android ChoiceAlert / TextValueAlert iOS HIG Parity)

struct DiscordChoiceOption: Identifiable, Equatable {
    let id: String
    let label: String
    let detail: String
}

struct DiscordChoicePickerSheet: View {
    let title: String
    let message: String
    let options: [DiscordChoiceOption]
    let selectedId: String
    let colors: ReChordColors
    let onSelect: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !message.isEmpty {
                        Text(message)
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                    }

                    ReChordSettingsGroup(topSpacing: 12, colors: colors) {
                        ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                            if index > 0 {
                                ReChordRowDivider(startInset: 16, colors: colors)
                            }
                            Button {
                                onSelect(option.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(option.label)
                                            .font(.system(size: 16, weight: .regular))
                                            .foregroundStyle(colors.onBackground)
                                        if !option.detail.isEmpty {
                                            Text(option.detail)
                                                .font(.system(size: 13))
                                                .foregroundStyle(colors.onSurfaceVariant)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if option.id == selectedId {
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
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct DiscordTextValueEditorSheet: View {
    let title: String
    let message: String
    let placeholder: String
    let showTemplateChips: Bool
    let isSecure: Bool
    let errorMessage: String?
    let colors: ReChordColors
    let onSave: (String) -> Void

    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        message: String,
        placeholder: String,
        initialValue: String,
        showTemplateChips: Bool = false,
        isSecure: Bool = false,
        errorMessage: String? = nil,
        colors: ReChordColors,
        onSave: @escaping (String) -> Void
    ) {
        self.title = title
        self.message = message
        self.placeholder = placeholder
        self._text = State(initialValue: initialValue)
        self.showTemplateChips = showTemplateChips
        self.isSecure = isSecure
        self.errorMessage = errorMessage
        self.colors = colors
        self.onSave = onSave
    }

    private let templateTokens = ["{song_name}", "{artist_name}", "{album_name}"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !message.isEmpty {
                        Text(message)
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }

                    Group {
                        if isSecure {
                            SecureField(placeholder, text: $text)
                        } else {
                            TextField(placeholder, text: $text)
                        }
                    }
                    #if os(iOS)
                    .textInputAutocapitalization(isSecure ? .never : .sentences)
                    #endif
                    .autocorrectionDisabled(isSecure)
                    .font(.system(size: 15))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    )

                    if let errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(ReChordPalette.accentRed)
                    }

                    if showTemplateChips {
                        HStack(spacing: 8) {
                            ForEach(templateTokens, id: \.self) { token in
                                Button {
                                    text += text.isEmpty || text.hasSuffix(" ") ? token : " \(token)"
                                } label: {
                                    Text(token)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .foregroundStyle(colors.onBackground)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule()
                                                .fill(colors.surfaceVariant)
                                        )
                                        .overlay(
                                            Capsule()
                                                .stroke(colors.outline, lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("save", fallback: "Save")) {
                        onSave(text)
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
