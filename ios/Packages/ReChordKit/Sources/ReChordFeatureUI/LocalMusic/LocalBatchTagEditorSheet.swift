// ReChordFeatureUI — Bulk Album Tag Editor Sheet (#152 parity).
// Lets users edit shared Album, Artist, Album Artist, Genre, Release Date, Disc Number, and Cover Artwork
// across all tracks in a local album without clobbering mixed or untouched per-track values.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct LocalBatchTagEditorSheet: View {
    public let albumTitle: String
    public let songs: [Song]
    public let library: LocalLibraryStore
    public let player: ReChordPlayerEngine
    public let onCompleted: (BatchAlbumTagResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private let initialSummary: BatchAlbumTagPatch.InitialSummary

    @State private var albumDraft: String
    @State private var artistDraft: String
    @State private var albumArtistDraft: String
    @State private var genreDraft: String
    @State private var releaseDateDraft: String
    @State private var discNumberDraft: String
    @State private var pendingArtworkData: Data?
    @State private var cachedPendingArtworkImage: Image?
    @State private var showChangeArtwork = false
    @State private var isSaving = false
    @State private var didFinishWithFallback = false
    @State private var completedCount = 0
    @State private var totalCount = 0
    @State private var statusBanner: String?

    public init(
        albumTitle: String,
        songs: [Song],
        library: LocalLibraryStore,
        player: ReChordPlayerEngine,
        onCompleted: @escaping (BatchAlbumTagResult) -> Void = { _ in }
    ) {
        self.albumTitle = albumTitle
        self.songs = songs
        self.library = library
        self.player = player
        self.onCompleted = onCompleted
        let summary = BatchAlbumTagPatch.InitialSummary.from(songs: songs)
        self.initialSummary = summary
        _albumDraft = State(initialValue: summary.album.value)
        _artistDraft = State(initialValue: summary.artist.value)
        _albumArtistDraft = State(initialValue: summary.albumArtist.value)
        _genreDraft = State(initialValue: summary.genre.value)
        _releaseDateDraft = State(initialValue: summary.releaseDate.value)
        _discNumberDraft = State(initialValue: summary.discNumber.value)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var currentPatch: BatchAlbumTagPatch {
        BatchAlbumTagPatch(
            album: BatchAlbumTagPatch.resolveEdit(draft: albumDraft, initial: initialSummary.album),
            artist: BatchAlbumTagPatch.resolveEdit(draft: artistDraft, initial: initialSummary.artist),
            albumArtist: BatchAlbumTagPatch.resolveEdit(draft: albumArtistDraft, initial: initialSummary.albumArtist),
            genre: BatchAlbumTagPatch.resolveEdit(draft: genreDraft, initial: initialSummary.genre),
            releaseDate: BatchAlbumTagPatch.resolveEdit(draft: releaseDateDraft, initial: initialSummary.releaseDate),
            discNumber: BatchAlbumTagPatch.resolveEdit(draft: discNumberDraft, initial: initialSummary.discNumber),
            artworkData: pendingArtworkData,
            artworkIsPng: false
        )
    }

    private var writableTrackCount: Int {
        songs.filter { AudioTagEditor.canEditTags(for: $0) }.count
    }

    private var mixedPlaceholder: String {
        ReChordL10n.string("batch_tags_mixed_placeholder", fallback: "Multiple values (unchanged)")
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isLandscape = verticalSizeClass == .compact
                    || (geo.size.width > geo.size.height && geo.size.width >= 560)
                Group {
                    if isLandscape {
                        HStack(alignment: .top, spacing: 20) {
                            ScrollView(.vertical, showsIndicators: false) {
                                summaryColumn(artworkSize: min(176, max(120, geo.size.height * 0.44)))
                                    .padding(.vertical, 12)
                            }
                            .frame(width: min(280, max(210, geo.size.width * 0.36)))

                            ScrollView(.vertical, showsIndicators: true) {
                                fieldsColumn
                                    .padding(.vertical, 12)
                            }
                            .scrollDismissesKeyboard(.interactively)
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, 16)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(spacing: 16) {
                                summaryColumn(artworkSize: 132)
                                fieldsColumn
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("edit_album_tags", fallback: "Edit album tags"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if !didFinishWithFallback {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ReChordL10n.string("cancel", fallback: "Cancel")) { dismiss() }
                            .disabled(isSaving)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if didFinishWithFallback {
                        Button(ReChordL10n.string("done", fallback: "Done")) {
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    } else {
                        Button(ReChordL10n.string("save", fallback: "Save")) {
                            save()
                        }
                        .fontWeight(.semibold)
                        .disabled(isSaving || !currentPatch.hasAnyChanges || songs.isEmpty)
                    }
                }
            }
            .sheet(isPresented: $showChangeArtwork) {
                SquareCropSheet(
                    playlistTitle: albumTitle,
                    navigationTitle: ReChordL10n.string("change_artwork", fallback: "Change artwork")
                ) { jpegData in
                    pendingArtworkData = jpegData
                    cachedPendingArtworkImage = Self.decodeArtworkPreview(jpegData)
                }
                .environment(\.rechordThemePreference, themePreference)
            }
        }
        .tint(colors.primary)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSaving)
    }

    private func summaryColumn(artworkSize: CGFloat) -> some View {
        VStack(spacing: 12) {
            ZStack {
                if let previewImage = cachedPendingArtworkImage {
                    previewImage
                        .resizable()
                        .scaledToFill()
                        .frame(width: artworkSize, height: artworkSize)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    SongArtworkView(song: songs.first, size: artworkSize, cornerRadius: 12)
                }
            }
            .shadow(color: .black.opacity(0.24), radius: 12, y: 5)

            VStack(spacing: 3) {
                Text(albumTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                let trackCountLabel = songs.count == 1 ? "1 song" : "\(songs.count) songs"
                Text(trackCountLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(colors.onSurfaceVariant)
            }

            if writableTrackCount > 0 {
                Button {
                    showChangeArtwork = true
                } label: {
                    Label(
                        pendingArtworkData != nil
                            ? ReChordL10n.string("batch_tags_artwork_queued", fallback: "New artwork selected")
                            : ReChordL10n.string("change_artwork", fallback: "Change artwork"),
                        systemImage: pendingArtworkData != nil ? "checkmark.circle.fill" : "photo"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(colors.surfaceVariant, in: Capsule())
                    .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(isSaving || didFinishWithFallback)

                if pendingArtworkData != nil {
                    Button(ReChordL10n.string("clear", fallback: "Clear")) {
                        pendingArtworkData = nil
                        cachedPendingArtworkImage = nil
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .disabled(isSaving || didFinishWithFallback)
                }
            }

            Text(ReChordL10n.string(
                "batch_tags_footer_note",
                fallback: "Only fields you change are applied. Mixed values left blank stay untouched on every track."
            ))
            .font(.caption)
            .foregroundStyle(colors.onSurfaceVariant)
            .multilineTextAlignment(.center)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(colors.isAmoled ? colors.outline : Color.clear, lineWidth: 0.75)
        )
    }

    private var fieldsColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isSaving {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(completedCount), total: Double(max(1, totalCount)))
                        .tint(colors.primary)
                    Text(String(
                        format: ReChordL10n.string("batch_tags_saving_progress", fallback: "Updating tags (%d/%d)…"),
                        completedCount,
                        totalCount
                    ))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(colors.onBackground)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Text(ReChordL10n.string("metadata", fallback: "Metadata").uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(colors.onSurfaceVariant)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                batchFieldRow(
                    label: ReChordL10n.string("album", fallback: "Album"),
                    placeholder: initialSummary.album.isMixed ? mixedPlaceholder : ReChordL10n.string("album", fallback: "Album"),
                    text: $albumDraft
                )
                Divider().overlay(colors.outline).padding(.leading, 14)
                batchFieldRow(
                    label: ReChordL10n.string("artist", fallback: "Artist"),
                    placeholder: initialSummary.artist.isMixed ? mixedPlaceholder : ReChordL10n.string("artist", fallback: "Artist"),
                    text: $artistDraft
                )
                Divider().overlay(colors.outline).padding(.leading, 14)
                batchFieldRow(
                    label: ReChordL10n.string("album_artist", fallback: "Album Artist"),
                    placeholder: initialSummary.albumArtist.isMixed ? mixedPlaceholder : ReChordL10n.string("album_artist", fallback: "Album Artist"),
                    text: $albumArtistDraft
                )
                Divider().overlay(colors.outline).padding(.leading, 14)
                batchFieldRow(
                    label: ReChordL10n.string("genre", fallback: "Genre"),
                    placeholder: initialSummary.genre.isMixed ? mixedPlaceholder : ReChordL10n.string("genre", fallback: "Genre"),
                    text: $genreDraft
                )
                Divider().overlay(colors.outline).padding(.leading, 14)
                batchFieldRow(
                    label: ReChordL10n.string("release_date", fallback: "Release date"),
                    placeholder: initialSummary.releaseDate.isMixed ? mixedPlaceholder : "YYYY-MM-DD",
                    text: $releaseDateDraft
                )
                Divider().overlay(colors.outline).padding(.leading, 14)
                batchFieldRow(
                    label: ReChordL10n.string("disc_number", fallback: "Disc Number"),
                    placeholder: initialSummary.discNumber.isMixed ? mixedPlaceholder : "1",
                    text: $discNumberDraft
                )
            }
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.isAmoled ? colors.outline : Color.clear, lineWidth: 0.75)
            )
        }
    }

    private func batchFieldRow(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(colors.onSurfaceVariant)
            TextField(placeholder, text: text)
                .font(.body)
                .foregroundStyle(colors.onBackground)
                .disabled(isSaving || didFinishWithFallback)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private static func decodeArtworkPreview(_ data: Data) -> Image? {
        #if canImport(UIKit)
        if let ui = UIImage(data: data) {
            return Image(uiImage: ui)
        }
        #elseif canImport(AppKit)
        if let ns = NSImage(data: data) {
            return Image(nsImage: ns)
        }
        #endif
        return nil
    }

    private func save() {
        let patch = currentPatch
        guard !isSaving, patch.hasAnyChanges, !songs.isEmpty else { return }
        isSaving = true
        completedCount = 0
        totalCount = songs.count
        statusBanner = nil

        let targetSongs = songs
        let lib = library
        let eng = player

        Task { @MainActor in
            let result = await AudioTagEditor.applyBatchAlbumTags(
                patch,
                to: targetSongs,
                folderAccess: { url, work in
                    try await lib.withFolderAccess(for: url) {
                        try await work()
                    }
                },
                onProgress: { done, total in
                    await MainActor.run {
                        completedCount = done
                        totalCount = total
                    }
                }
            )

            lib.applyUpdatedSongs(result.updatedSongs)
            eng.refreshMetadataInQueue(for: result.updatedSongs)
            isSaving = false

            if result.appOnlyCount == 0 {
                statusBanner = String(
                    format: ReChordL10n.string("batch_tags_saved_files", fallback: "Saved tags to %d files"),
                    result.filesWrittenCount
                )
            } else if result.filesWrittenCount == 0 {
                statusBanner = String(
                    format: ReChordL10n.string("batch_tags_saved_app_only", fallback: "Updated %d tracks in library"),
                    result.appOnlyCount
                )
            } else {
                statusBanner = String(
                    format: ReChordL10n.string("batch_tags_saved_mixed", fallback: "Saved %d files (%d library-only)"),
                    result.filesWrittenCount,
                    result.appOnlyCount
                )
            }

            onCompleted(result)
            if result.appOnlyCount == 0 {
                dismiss()
            } else {
                didFinishWithFallback = true
            }
        }
    }
}
