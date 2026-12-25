// NowPlayingView — Global & per-song lyrics offset adjustment sheet.
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Lyrics Offset Adjustment Sheet (Upstream v1.32.0 Global + Per-Song Parity)

enum LyricsOffsetScope: String, CaseIterable, Identifiable {
    case song
    case global

    var id: String { rawValue }
}

struct LyricsOffsetSheet: View {
    let store: LyricsStore
    let settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var scope: LyricsOffsetScope = .song

    private var activeOffsetMs: Int64 {
        scope == .song ? store.songOffsetMs : store.globalOffsetMs
    }

    private func formatOffset(_ ms: Int64) -> String {
        if ms == 0 { return "0.00 s" }
        return String(format: "%+.2f s", Double(ms) / 1000.0)
    }

    private var combinedNote: String? {
        switch scope {
        case .song:
            guard store.globalOffsetMs != 0 else { return nil }
            let template = ReChordL10n.string(
                "lyrics_offset_global_combined",
                fallback: "All songs %1$@ · Total %2$@"
            )
            return String(format: template, formatOffset(store.globalOffsetMs), formatOffset(store.offsetMs))
        case .global:
            guard store.songOffsetMs != 0 else { return nil }
            let template = ReChordL10n.string(
                "lyrics_offset_song_combined",
                fallback: "This song %1$@ · Total %2$@"
            )
            return String(format: template, formatOffset(store.songOffsetMs), formatOffset(store.offsetMs))
        }
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        NavigationStack {
            VStack(spacing: 16) {
                Picker("Scope", selection: $scope) {
                    Text(ReChordL10n.string("lyrics_offset_scope_song", fallback: "This song"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tag(LyricsOffsetScope.song)
                    Text(ReChordL10n.string("lyrics_offset_scope_global", fallback: "All songs"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tag(LyricsOffsetScope.global)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)

                VStack(spacing: 4) {
                    Text(formatOffset(activeOffsetMs))
                        .font(.system(size: 32, weight: .bold).monospacedDigit())
                        .foregroundStyle(colors.onBackground)

                    if let combinedNote {
                        Text(combinedNote)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 16)
                    }
                }

                HStack(spacing: 8) {
                    offsetButton("-0.5s", delta: -500, colors: colors)
                    offsetButton("-0.1s", delta: -100, colors: colors)
                    offsetButton(ReChordL10n.string("reset", fallback: "Reset"), delta: nil, colors: colors)
                    offsetButton("+0.1s", delta: 100, colors: colors)
                    offsetButton("+0.5s", delta: 500, colors: colors)
                }
                .padding(.horizontal, 12)

                Text(
                    scope == .global
                        ? ReChordL10n.string(
                            "lyrics_offset_global_description",
                            fallback: "Applies to every song. Combines with any per-song adjustment."
                        )
                        : ReChordL10n.string(
                            "lyrics_offset_description",
                            fallback: "Adjust timing if synced lyrics appear ahead or behind the audio."
                        )
                )
                .font(.footnote)
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("lyrics_offset", fallback: "Lyrics offset"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.height(310)])
        .presentationDragIndicator(.visible)
        .onAppear {
            store.syncGlobalOffset(ms: settings.globalLyricsOffsetMs)
        }
    }

    private func offsetButton(_ label: String, delta: Int64?, colors: ReChordColors) -> some View {
        Button {
            if let delta {
                if scope == .song {
                    store.nudgeOffset(by: delta)
                } else {
                    store.nudgeGlobalOffset(by: delta, settings: settings)
                }
            } else {
                if scope == .song {
                    store.resetOffset()
                } else {
                    store.resetGlobalOffset(settings: settings)
                }
            }
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
                .foregroundStyle(colors.onBackground)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 10)
                .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
