// Replay / Year-in-Review listening statistics view.
import CoreImage
import CoreImage.CIFilterBuiltins
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Replay / Year-in-Review Stats

public struct ReplayStatsView: View {
    public let stats: ListeningStatsStore
    public let holderName: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(stats: ListeningStatsStore, holderName: String? = nil) {
        self.stats = stats
        self.holderName = holderName
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        let summary = stats.summary
        let heroCards = summary.heroCards(
            minutesLabel: ReChordL10n.string("minutes_listened", fallback: "Minutes listened"),
            topSongLabel: ReChordL10n.string("top_song", fallback: "Top song"),
            topArtistLabel: ReChordL10n.string("top_artist", fallback: "Top artist"),
            topAlbumLabel: ReChordL10n.string("top_album", fallback: "Top album"),
            periodLabel: ReChordL10n.string("replay_period_lifetime", fallback: "Lifetime")
        )
        List {
            if !heroCards.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(heroCards) { card in
                                ReplayCreditCardView(
                                    label: card.label,
                                    value: card.value,
                                    detail: card.detail,
                                    artworkURL: card.artworkURL,
                                    holder: holderName ?? "",
                                    memberSince: summary.memberSince
                                )
                                .frame(width: 300)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                    }
                    .scrollTargetBehavior(.viewAligned)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section("All-Time Replay") {
                HStack(spacing: 12) {
                    metricCard(title: "Minutes", value: "\(summary.totalMinutes)")
                    metricCard(title: "Plays", value: "\(summary.totalPlays)")
                    metricCard(title: "Months", value: "\(summary.monthCount)")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if !summary.topTracks.isEmpty {
                Section("Top Tracks") {
                    ForEach(Array(summary.topTracks.enumerated()), id: \.element.id) { idx, track in
                        HStack(spacing: 12) {
                            Text("#\(idx + 1)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                                .frame(width: 28, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text("\(track.playCount) plays")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !summary.topArtists.isEmpty {
                Section("Top Artists") {
                    ForEach(Array(summary.topArtists.enumerated()), id: \.element.id) { idx, artist in
                        HStack {
                            Text("#\(idx + 1)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                                .frame(width: 28, alignment: .leading)
                            Text(artist.artist)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Text("\(artist.playCount) plays")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !summary.topAlbums.isEmpty {
                Section("Top Albums") {
                    ForEach(Array(summary.topAlbums.enumerated()), id: \.element.id) { idx, album in
                        HStack(spacing: 12) {
                            Text("#\(idx + 1)")
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(idx == 0 ? ReChordPalette.accentRed : colors.onSurfaceVariant)
                                .frame(width: 28, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.albumName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                if let artist = album.artist, !artist.isEmpty {
                                    Text(artist)
                                        .font(.caption)
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Text("\(album.playCount) plays")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if summary.totalPlays == 0 {
                ContentUnavailableView(
                    "Start Listening",
                    systemImage: "chart.bar.xaxis",
                    description: Text("Your local Replay statistics are computed privately on-device and included in Backup & Restore.")
                )
                .listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("Replay")
    }

    private func metricCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(colors.onBackground)
            Text(title)
                .font(.caption)
                .foregroundStyle(colors.onSurfaceVariant)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
    }
}
