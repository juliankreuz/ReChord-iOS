// ReChordDesignSystem — Song Info Sheet (Android SongInfoDialog.kt & #152 parity).
// Displays full track metadata (including canonical release date), audio stream details,
// file/track identifier, and optional Edit Tags / Change Artwork actions for editable local tracks.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import SwiftUI

public struct SongInfoSheet: View {
    public let song: Song
    public let activeFormat: PlaybackAudioFormat?
    public let onEditTags: (() -> Void)?
    public let onChangeArtwork: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(
        song: Song,
        activeFormat: PlaybackAudioFormat? = nil,
        onEditTags: (() -> Void)? = nil,
        onChangeArtwork: (() -> Void)? = nil
    ) {
        self.song = song
        self.activeFormat = activeFormat
        self.onEditTags = onEditTags
        self.onChangeArtwork = onChangeArtwork
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        SongArtworkView(song: song, size: 68, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(2)
                            Text(song.artist)
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            if let album = song.albumName, !album.isEmpty {
                                Text(album)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)

                    if onEditTags != nil || onChangeArtwork != nil {
                        HStack(spacing: 10) {
                            if let onEditTags {
                                Button {
                                    dismiss()
                                    onEditTags()
                                } label: {
                                    Label(
                                        ReChordL10n.string("local_edit_tags", fallback: "Edit tags"),
                                        systemImage: "tag"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(colors.surfaceVariant, in: Capsule())
                                    .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)
                            }

                            if let onChangeArtwork {
                                Button {
                                    dismiss()
                                    onChangeArtwork()
                                } label: {
                                    Label(
                                        ReChordL10n.string("change_artwork", fallback: "Change artwork"),
                                        systemImage: "photo"
                                    )
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .frame(maxWidth: .infinity, minHeight: 40)
                                    .background(colors.surfaceVariant, in: Capsule())
                                    .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                    }

                    ReChordSettingsGroup(header: "Track Details", colors: colors) {
                        infoRow("Source", value: song.sourceKind.rawValue.uppercased())
                        ReChordRowDivider(startInset: 16, colors: colors)
                        infoRow("Duration", value: song.formattedDuration)
                        if let albumArtist = song.albumArtist, !albumArtist.isEmpty {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Album Artist", value: albumArtist)
                        }
                        if let genre = song.genre, !genre.isEmpty {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Genre", value: genre)
                        }
                        if let release = song.effectiveReleaseDate {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow(
                                ReChordL10n.string("sort_release_date", fallback: "Release date"),
                                value: release
                            )
                        }
                        if let track = song.trackNumber {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Track #", value: "\(track)")
                        }
                        if let disc = song.discNumber {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Disc #", value: "\(disc)")
                        }
                    }

                    ReChordSettingsGroup(header: "Audio Stream", colors: colors) {
                        let codec = song.codecName ?? activeFormat?.codecName ?? "AAC"
                        infoRow("Codec", value: codec.uppercased())
                        if let rate = song.sampleRateHz ?? activeFormat?.sourceSampleRateHz {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Sample Rate", value: String(format: "%.1f kHz", Double(rate) / 1000.0))
                        }
                        if let bits = song.bitDepth ?? activeFormat?.sourceBitDepth {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Bit Depth", value: "\(bits)-bit")
                        }
                        if let kbps = song.bitrateKbps {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Bitrate", value: "\(kbps) kbps")
                        }
                        if let rg = song.replayGainTrackDb {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("ReplayGain", value: String(format: "%+.1f dB", rg))
                        }
                    }

                    ReChordSettingsGroup(header: "Identifier", colors: colors) {
                        infoRow(
                            song.localURL != nil ? "File" : "Track ID",
                            value: song.localURL?.lastPathComponent ?? song.videoId
                        )
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Song Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
    }

    private func infoRow(_ title: String, value: String) -> some View {
        ReChordSettingsRow(title: title, value: value, colors: colors)
    }
}
