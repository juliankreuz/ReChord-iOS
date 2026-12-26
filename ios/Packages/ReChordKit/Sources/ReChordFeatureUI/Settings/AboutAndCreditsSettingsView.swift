// Settings — About & Credits submenu (Android CreditsSection.kt parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import SwiftUI

// MARK: - Category 12: Credits (Android CreditsSection.kt Parity)

struct ReChordCreditEntry: Identifiable {
    let id = UUID()
    let title: String
    let license: String?
    let description: String
    let url: String?

    var displayTitle: String {
        if let license {
            return "\(title) (\(license))"
        }
        return title
    }
}

struct AboutAndCreditsSettingsSubmenu: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private static let foundationCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "ReChord Upstream",
            license: "GPL-3.0",
            description: "Direct upstream ReChord project maintained by @dabestakoh and contributors under GNU GPL-3.0. ReChord iOS is ported from and tracks upstream ReChord.",
            url: "https://github.com/dabestakoh/ReChord"
        ),
        ReChordCreditEntry(
            title: "Support ReChord Upstream",
            license: nil,
            description: "Support the upstream ReChord project and its ongoing development.",
            url: "https://buymeacoffee.com/dabestakoh"
        ),
        ReChordCreditEntry(
            title: "ReChord Upstream Releases",
            license: nil,
            description: "Official upstream ReChord release notes and downloads on GitHub.",
            url: "https://github.com/dabestakoh/ReChord/releases"
        ),
        ReChordCreditEntry(
            title: "ReChord Upstream Contributors",
            license: nil,
            description: "Contributors helping build and maintain upstream ReChord on GitHub.",
            url: "https://github.com/dabestakoh/ReChord/graphs/contributors"
        ),
        ReChordCreditEntry(
            title: "BitChord",
            license: "GPL-3.0",
            description: "Original upstream foundation by Kushagra Singh (@kushagrasinghx) and contributors, including the Android TV module by Nithyanantha.",
            url: "https://github.com/kushagrasinghx/BitChord"
        ),
        ReChordCreditEntry(
            title: "Upstream Contributors (MAINTAINERS)",
            license: nil,
            description: "Full list of upstream ReChord and BitChord maintainers and contributors.",
            url: "https://github.com/dabestakoh/ReChord/blob/main/MAINTAINERS.md"
        ),
        ReChordCreditEntry(
            title: "Support BitChord",
            license: nil,
            description: "Consider starring or supporting the upstream BitChord project.",
            url: "https://github.com/kushagrasinghx/BitChord#support"
        ),
    ]

    private static let inspirationCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "Mochy Music",
            license: "GPL-3.0",
            description: "By @realidkroo. Original design inspiration for the Vinyl (black) and Poster Now Playing skin concepts.",
            url: "https://github.com/realidkroo/Mochy-Music"
        ),
        ReChordCreditEntry(
            title: "Auris",
            license: "GPL-3.0",
            description: "By @OreoMuncher45. Behavioral inspiration and adapted utilities for the Audio Fidelity UI & score, skeleton loading, and startup optimization.",
            url: "https://github.com/OreoMuncher45/Auris"
        ),
    ]

    private static let adaptedProjectCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "Mornye",
            license: "LGPL-3.0-only",
            description: "© 2026 zarzet. Bit-perfect USB DAC and exclusive audio output architecture.",
            url: "https://github.com/mornyeapp/Mornye"
        ),
        ReChordCreditEntry(
            title: "Echo Music",
            license: "GPL-3.0",
            description: "Floating navigation bar and Liquid Glass integration.",
            url: "https://github.com/EchoMusicApp/Echo-Music"
        ),
        ReChordCreditEntry(
            title: "Kyant0/backdrop",
            license: "Apache-2.0",
            description: "© 2025 Kyant0. Liquid Glass backdrop engine inspiration.",
            url: "https://github.com/Kyant0/backdrop"
        ),
        ReChordCreditEntry(
            title: "compose-floating-tab-bar",
            license: "Apache-2.0 · MIT",
            description: "By elyesmansour. Floating tab bar component (with GlassSelectionPill © 2025 Ahmed Gamil, MIT).",
            url: "https://github.com/elyesmansour/compose-floating-tab-bar"
        ),
        ReChordCreditEntry(
            title: "AutoMix",
            license: "AGPL-3.0 · §13",
            description: "© 2026 David Finnegan. LoopMix and smart transition audio analysis (combined under GPLv3 Section 13).",
            url: "https://github.com/heydavidf/automix"
        ),
        ReChordCreditEntry(
            title: "Orchard",
            license: "AGPL-3.0 · §13",
            description: "© 2026 SFG545. Track analysis and transition planning (combined under GPLv3 Section 13).",
            url: "https://github.com/SFG5453/Orchard"
        ),
        ReChordCreditEntry(
            title: "Convx",
            license: "GPL-3.0",
            description: "By cosmictaserdev-creator. Module loading and JS runtime execution utilities.",
            url: "https://github.com/cosmictaserdev-creator/Convx"
        ),
    ]

    private static let nativeAndAssetCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "Signalsmith Stretch",
            license: "MIT",
            description: "Audio time-stretching and pitch-shifting DSP by Signalsmith Audio.",
            url: "https://github.com/Signalsmith-Audio/signalsmith-stretch"
        ),
        ReChordCreditEntry(
            title: "Signalsmith Linear",
            license: "MIT",
            description: "Linear DSP and FFT utilities by Signalsmith Audio.",
            url: "https://github.com/Signalsmith-Audio/linear"
        ),
        ReChordCreditEntry(
            title: "Oboe",
            license: "Apache-2.0",
            description: "High-performance native Android audio library by Google.",
            url: "https://github.com/google/oboe"
        ),
        ReChordCreditEntry(
            title: "libusb",
            license: "LGPL-2.1+",
            description: "Userspace USB access for Direct USB DAC audio.",
            url: "https://github.com/libusb/libusb"
        ),
        ReChordCreditEntry(
            title: "DSD-Nexus / FFmpeg DST",
            license: "LGPL-2.1+",
            description: "DSD and DST lossless audio decoder.",
            url: "https://github.com/wichers/dsd-nexus"
        ),
        ReChordCreditEntry(
            title: "am-lyrics",
            license: nil,
            description: "By binimum. Synced lyrics animation reference.",
            url: "https://github.com/binimum/am-lyrics"
        ),
        ReChordCreditEntry(
            title: "Vazirmatn Font",
            license: "SIL OFL 1.1",
            description: "Open-source typeface bundled for Persian and Arabic script support.",
            url: nil
        ),
    ]

    private static let licenseAndSourceCredits: [ReChordCreditEntry] = [
        ReChordCreditEntry(
            title: "ReChord iOS Source Code",
            license: "GPL-3.0",
            description: "Complete Corresponding Source for ReChord iOS on GitHub.",
            url: "https://github.com/juliankreuz/ReChord-iOS"
        ),
        ReChordCreditEntry(
            title: "GNU General Public License v3.0",
            license: nil,
            description: "Read the full GPL-3.0 license text.",
            url: "https://github.com/juliankreuz/ReChord-iOS/blob/main/LICENSE"
        ),
        ReChordCreditEntry(
            title: "Full NOTICE File",
            license: nil,
            description: "Detailed third-party copyright and license notices.",
            url: "https://github.com/juliankreuz/ReChord-iOS/blob/main/NOTICE"
        ),
    ]

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "ReChord iOS", topSpacing: 16, colors: colors) {
                    ReChordSettingsRow(
                        icon: "app.badge",
                        title: "Build",
                        value: ReChordVersion.displayLabel,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsRow(
                        icon: "waveform",
                        title: "Audio Engine",
                        value: "CoreAudio + C++17 DSP",
                        colors: colors
                    )
                    if let iosRepo = URL(string: "https://github.com/juliankreuz/ReChord-iOS") {
                        ReChordRowDivider(colors: colors)
                        Link(destination: iosRepo) {
                            ReChordSettingsRow(
                                icon: "chevron.left.forwardslash.chevron.right",
                                title: "GitHub",
                                value: "juliankreuz/ReChord-iOS",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                creditGroup(header: "Code foundation", entries: Self.foundationCredits, colors: colors)
                creditGroup(header: "Design & feature inspirations", entries: Self.inspirationCredits, colors: colors)
                creditGroup(header: "Adapted open-source projects", entries: Self.adaptedProjectCredits, colors: colors)
                creditGroup(header: "Native audio, decoders & fonts", entries: Self.nativeAndAssetCredits, colors: colors)
                creditGroup(
                    header: "License & source code",
                    entries: Self.licenseAndSourceCredits,
                    footer: "ReChord is free software licensed under GNU GPL-3.0, provided \"as is\" without warranty of any kind. Not affiliated with YouTube, Google, Spotify, Apple, or Qobuz.",
                    colors: colors
                )
            }
            .padding(.bottom, 32)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Credits")
    }

    @ViewBuilder
    private func creditGroup(
        header: String,
        entries: [ReChordCreditEntry],
        footer: String? = nil,
        colors: ReChordColors
    ) -> some View {
        ReChordSettingsGroup(header: header, footer: footer, topSpacing: 24, colors: colors) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 {
                    ReChordRowDivider(startInset: 18, colors: colors)
                }
                if let urlString = entry.url, let url = URL(string: urlString) {
                    Link(destination: url) {
                        creditRowContent(entry: entry, hasLink: true, colors: colors)
                    }
                    .buttonStyle(.plain)
                } else {
                    creditRowContent(entry: entry, hasLink: false, colors: colors)
                }
            }
        }
    }

    private func creditRowContent(
        entry: ReChordCreditEntry,
        hasLink: Bool,
        colors: ReChordColors
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.displayTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(entry.description)
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if hasLink {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
