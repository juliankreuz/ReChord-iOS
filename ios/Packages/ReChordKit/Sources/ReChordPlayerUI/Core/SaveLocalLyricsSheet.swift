// ReChordPlayerUI — Native iOS HIG Save Local Lyrics sheet (.lrc, .txt, FLAC/MP3 embed, and .fileExporter fallback).
// Mirrors upstream SaveLocalLyricsDialog.kt parity with SwiftUI FileDocument export for read-only folders.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers

private struct LyricsExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }

    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let str = String(data: data, encoding: .utf8) {
            self.text = str
        } else {
            self.text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

public struct SaveLocalLyricsSheet: View {
    public let song: Song
    public let library: LocalLibraryStore?
    public let lyricsStore: LyricsStore?
    public let isLocalOnlyMode: Bool
    public let onSaved: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var isLoading = true
    @State private var isSaving = false
    @State private var prepared: PreparedLocalLyrics?
    @State private var errorMessage: String?

    @State private var exportDocument: LyricsExportDocument?
    @State private var exportFilename = "lyrics.lrc"
    @State private var exportExtension = "lrc"
    @State private var showExporter = false

    public init(
        song: Song,
        library: LocalLibraryStore? = nil,
        lyricsStore: LyricsStore? = nil,
        isLocalOnlyMode: Bool = false,
        onSaved: ((String) -> Void)? = nil
    ) {
        self.song = song
        self.library = library
        self.lyricsStore = lyricsStore
        self.isLocalOnlyMode = isLocalOnlyMode
        self.onSaved = onSaved
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isCueSlice: Bool {
        LyricsSerializer.isCueVirtualSlice(song)
    }

    private var canEmbed: Bool {
        LocalLyricsSaver.canEmbed(for: song)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    trackHeaderCard

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(ReChordPalette.warningAmber)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(cardBackground)
                    }

                    if isLoading || isSaving {
                        HStack(spacing: 12) {
                            ProgressView()
                                .tint(colors.primary)
                            Text(ReChordL10n.string(
                                isLoading ? "local_lyrics_loading" : "local_lyrics_saving",
                                fallback: isLoading ? "Looking up lyrics…" : "Saving lyrics…"
                            ))
                            .font(.subheadline)
                            .foregroundStyle(colors.onBackground)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 28)
                        .background(cardBackground)
                    } else if let data = prepared {
                        optionsCard(for: data)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "quote.bubble")
                                .font(.title2)
                                .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                            Text(ReChordL10n.string("local_lyrics_unavailable", fallback: "No lyrics found for this track."))
                                .font(.subheadline)
                                .foregroundStyle(colors.onSurfaceVariant)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                        .padding(.horizontal, 16)
                        .background(cardBackground)
                    }
                }
                .padding(16)
            }
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle(ReChordL10n.string("local_save_lyrics", fallback: "Save lyrics"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSaving)
        .task(id: song.id) {
            await loadLyrics()
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .plainText,
            defaultFilename: exportFilename
        ) { result in
            switch result {
            case .success:
                Task { @MainActor in
                    await finishSave(
                        notice: ReChordL10n.format(
                            "local_lyrics_saved_sidecar",
                            fallback: "Saved .%1$@ lyrics file",
                            exportExtension
                        )
                    )
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Subviews

    private var trackHeaderCard: some View {
        HStack(spacing: 12) {
            SongArtworkView(song: song, size: 46, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                Text(song.artist)
                    .font(.caption)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(cardBackground)
    }

    private func optionsCard(for data: PreparedLocalLyrics) -> some View {
        VStack(spacing: 0) {
            actionRow(
                systemImage: "captions.bubble",
                title: ReChordL10n.string("local_lyrics_save_lrc", fallback: "Save synced (.lrc)"),
                subtitle: data.isSynced
                    ? ReChordL10n.string("local_lyrics_save_lrc_subtitle", fallback: "Save timestamped sidecar file next to audio")
                    : ReChordL10n.string("local_lyrics_no_synced_available", fallback: "Only plain text lyrics available for this track"),
                enabled: data.isSynced && !isSaving
            ) {
                save(data, format: .syncedLrc)
            }

            Divider().overlay(colors.outline).padding(.leading, 48)

            actionRow(
                systemImage: "text.alignleft",
                title: ReChordL10n.string("local_lyrics_save_txt", fallback: "Save plain (.txt)"),
                subtitle: ReChordL10n.string("local_lyrics_save_txt_subtitle", fallback: "Save plain lyrics without timestamps"),
                enabled: !isSaving
            ) {
                save(data, format: .plainTxt)
            }

            Divider().overlay(colors.outline).padding(.leading, 48)

            actionRow(
                systemImage: "waveform.badge.plus",
                title: ReChordL10n.string("local_lyrics_embed_file", fallback: "Embed into audio file"),
                subtitle: embedSubtitle,
                enabled: canEmbed && !isSaving
            ) {
                save(data, format: .embedInFile)
            }
        }
        .background(cardBackground)
    }

    private var embedSubtitle: String {
        if isCueSlice {
            return ReChordL10n.string(
                "local_lyrics_embed_cue_disabled",
                fallback: "Not available for split CUE tracks; save a .lrc sidecar instead"
            )
        }
        if !canEmbed {
            return ReChordL10n.string(
                "local_lyrics_embed_unsupported_ios",
                fallback: "Embedding is supported for local FLAC and MP3 files; save a .lrc or .txt sidecar instead"
            )
        }
        return ReChordL10n.string(
            "local_lyrics_embed_file_subtitle_ios",
            fallback: "Write lyrics into file metadata (FLAC, MP3)"
        )
    }

    private func actionRow(
        systemImage: String,
        title: String,
        subtitle: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(colors.onBackground)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if enabled {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                }
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.45)
    }

    @ViewBuilder
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(colors.surfaceVariant)
            .overlay {
                if colors.isAmoled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                }
            }
    }

    // MARK: - Actions

    @MainActor
    private func loadLyrics() async {
        isLoading = true
        errorMessage = nil

        // 1. Prefer already-loaded Now Playing lyrics if they match this song
        let stableKey = LyricsService.stableSongKey(for: song)
        if let store = lyricsStore,
           store.currentSongId == stableKey,
           let current = store.result,
           let fromStore = LocalLyricsSaver.prepare(from: current.lines, sourceLabel: current.provider.displayName) {
            prepared = fromStore
            isLoading = false
            return
        }

        // 2. Try local sidecar or embedded tags (with security-scoped folder access if needed)
        let localPrepared: PreparedLocalLyrics?
        if let url = song.localURL, let library {
            localPrepared = await library.withFolderAccess(for: url) {
                await LocalLyricsSaver.prepareLocal(for: song)
            }
        } else {
            localPrepared = await LocalLyricsSaver.prepareLocal(for: song)
        }
        if let localPrepared, localPrepared.isSynced || isLocalOnlyMode {
            prepared = localPrepared
            isLoading = false
            return
        }

        // 3. Fall back to online lyrics lookup when online mode is active
        if !isLocalOnlyMode,
           let fetched = await LyricsService.shared.lyrics(for: song, provider: .auto, allowNetwork: true),
           let fromNetwork = LocalLyricsSaver.prepare(from: fetched.lines, sourceLabel: fetched.provider.displayName) {
            prepared = fromNetwork
            isLoading = false
            return
        }

        prepared = localPrepared
        isLoading = false
    }

    @MainActor
    private func save(_ data: PreparedLocalLyrics, format: LocalLyricsSaveFormat) {
        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let outcome: LocalLyricsSaveOutcome
                if let url = song.localURL, let library {
                    outcome = try await library.withFolderAccess(for: url) {
                        try await LocalLyricsSaver.save(data, format: format, for: song)
                    }
                } else {
                    outcome = try await LocalLyricsSaver.save(data, format: format, for: song)
                }

                switch outcome {
                case .savedSidecar:
                    let ext = format == .syncedLrc ? "lrc" : "txt"
                    await finishSave(
                        notice: ReChordL10n.format("local_lyrics_saved_sidecar", fallback: "Saved .%1$@ lyrics file", ext)
                    )
                case .embeddedInFile:
                    await finishSave(
                        notice: ReChordL10n.string("local_lyrics_embedded", fallback: "Lyrics embedded into audio file")
                    )
                case .needsDocumentExport(let filename, let content):
                    exportFilename = filename
                    exportExtension = format == .syncedLrc ? "lrc" : "txt"
                    exportDocument = LyricsExportDocument(text: content)
                    showExporter = true
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @MainActor
    private func finishSave(notice: String) async {
        await LyricsService.shared.invalidateCache(for: song)
        let stableKey = LyricsService.stableSongKey(for: song)
        if let store = lyricsStore, store.currentSongId == stableKey {
            store.invalidateAndReload(for: song)
        }
        onSaved?(notice)
        dismiss()
    }
}
