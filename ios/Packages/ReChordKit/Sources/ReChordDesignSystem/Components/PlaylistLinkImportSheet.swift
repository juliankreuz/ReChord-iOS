// ReChordDesignSystem — Playlist Link Import sheet (Android SpotifyImportAlert.kt #150 parity).
// Supports Apple Music, Deezer, Qobuz, Spotify (public + signed-in private), and YouTube Music
// playlist links with one-tap Paste, playlist cover preview, destination selector (YouTube Music
// vs On this device), unmatched Copy list + Retry loose match, and live matching progress.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordNetwork
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Multi-service playlist link importer matching Android `SpotifyImportAlert` (#150).
public struct PlaylistLinkImportSheet: View {
    public let online: OnlineMusicStore
    public let onImported: (OnlineMusicStore.PlaylistImportSaveResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var linkText = ""
    @State private var selectedLanguage = "No Preference"
    @State private var customLanguage = ""
    @State private var saveToDevice = false
    @State private var privacy: PlaylistPrivacy = .private
    @State private var isWorking = false
    @State private var isRetryingLoose = false
    @State private var isSaving = false
    @State private var copiedUnmatched = false
    @State private var statusMessage: String?
    @State private var didFail = false
    @State private var preview: PlaylistLinkPreview?
    @State private var activeTask: Task<Void, Never>?
    @State private var previewGeneration = 0

    public init(
        online: OnlineMusicStore,
        initialLinkText: String = "",
        onImported: @escaping (OnlineMusicStore.PlaylistImportSaveResult) -> Void
    ) {
        self.online = online
        self.onImported = onImported
        self._linkText = State(initialValue: initialLinkText)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isBusy: Bool {
        isWorking || isRetryingLoose || isSaving
    }

    private var effectiveLanguage: String? {
        if selectedLanguage == "Manual / Other" {
            let trimmed = customLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return selectedLanguage
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let preview {
                        previewContent(preview)
                    } else {
                        inputContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(
                ReChordL10n.string("playlist_link_title", fallback: "Import playlist from link")
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        activeTask?.cancel()
                        dismiss()
                    }
                    .disabled(isSaving)
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isBusy)
        .onDisappear {
            activeTask?.cancel()
        }
    }

    // MARK: - Step 1: Link Input, Language Preference, Destination & Privacy

    private var inputContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(
                statusMessage ?? ReChordL10n.string(
                    "playlist_link_services",
                    fallback: "Apple Music · Deezer · Qobuz · Spotify · YouTube Music"
                )
            )
            .font(.system(size: 13.5, weight: statusMessage == nil ? .regular : .medium))
            .foregroundStyle(
                statusMessage == nil
                    ? colors.onSurfaceVariant
                    : (didFail ? ReChordPalette.accentRed : colors.primary)
            )
            .frame(maxWidth: .infinity, alignment: .center)
            .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                TextField("https://", text: $linkText)
                    .font(.system(size: 15.5))
                    .foregroundStyle(colors.onBackground)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.done)
                    #endif
                    .disabled(isBusy)
                    .onChange(of: linkText) { _, _ in
                        if didFail {
                            didFail = false
                            statusMessage = nil
                        }
                    }
                    .onSubmit {
                        if !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isBusy {
                            startPreview()
                        }
                    }

                if linkText.isEmpty && !isBusy {
                    Button {
                        pasteFromClipboard()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 12, weight: .semibold))
                            Text(ReChordL10n.string("playlist_link_paste", fallback: "Paste"))
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(colors.onBackground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(colors.background.opacity(0.65), in: Capsule())
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                } else if !linkText.isEmpty && !isBusy {
                    Button {
                        linkText = ""
                        didFail = false
                        statusMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReChordL10n.string("clear_name", fallback: "Clear name"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay {
                if colors.isAmoled {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                }
            }
            .rechordKeepKeyboardOnTap()

            // Language preference pills
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    ReChordL10n.string(
                        "spotify_import_language_preference",
                        fallback: "Language preference"
                    )
                )
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant)

                FlowPillLayout(spacing: 6) {
                    ForEach(PlaylistLinkImporter.importLanguageOptions, id: \.self) { lang in
                        let selected = lang == selectedLanguage
                        Button {
                            selectedLanguage = lang
                        } label: {
                            Text(lang)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule()
                                        .fill(selected ? colors.primary : colors.surfaceVariant)
                                )
                                .overlay {
                                    if !selected && colors.isAmoled {
                                        Capsule().stroke(colors.outline, lineWidth: 0.75)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)
                    }
                }

                if selectedLanguage == "Manual / Other" {
                    TextField(
                        ReChordL10n.string(
                            "spotify_import_language_hint",
                            fallback: "e.g. Punjabi, Marathi, Korean…"
                        ),
                        text: $customLanguage
                    )
                    .font(.system(size: 15))
                    .foregroundStyle(colors.onBackground)
                    .disabled(isBusy)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .overlay {
                        if colors.isAmoled {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(colors.outline, lineWidth: 0.75)
                        }
                    }
                }
            }

            // Destination & Privacy selectors (shown when signed in to YouTube Music)
            if online.isSignedInToYouTube {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        destinationPill(
                            title: ReChordL10n.string("playlist_link_dest_ytm", fallback: "YouTube Music"),
                            symbol: "music.note.list",
                            selected: !saveToDevice
                        ) {
                            saveToDevice = false
                        }
                        destinationPill(
                            title: ReChordL10n.string("playlist_link_dest_device", fallback: "On this device"),
                            symbol: "iphone",
                            selected: saveToDevice
                        ) {
                            saveToDevice = true
                        }
                    }
                }

                if !saveToDevice {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(ReChordL10n.string("who_can_see_it", fallback: "Who can see it"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)

                        HStack(spacing: 8) {
                            ForEach(PlaylistPrivacy.allCases) { option in
                                let selected = option == privacy
                                Button {
                                    privacy = option
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: option.systemImage)
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(
                                            ReChordL10n.string(
                                                option.localizationKey,
                                                fallback: option.fallbackLabel
                                            )
                                        )
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(1)
                                    }
                                    .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(
                                        Capsule()
                                            .fill(selected ? colors.primary : colors.surfaceVariant)
                                    )
                                    .overlay {
                                        if !selected && colors.isAmoled {
                                            Capsule().stroke(colors.outline, lineWidth: 0.75)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(isBusy)
                            }
                        }
                    }
                }
            }

            let canPreview = !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isBusy
            Button {
                startPreview()
            } label: {
                HStack(spacing: 8) {
                    if isWorking {
                        ProgressView()
                            .tint(colors.onPrimary)
                            .controlSize(.small)
                    }
                    Text(ReChordL10n.string("playlist_link_preview", fallback: "Preview"))
                }
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: true))
            .opacity(canPreview || isWorking ? 1.0 : 0.45)
            .disabled(!canPreview)
            .padding(.top, 4)
        }
    }

    private func destinationPill(
        title: String,
        symbol: String,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                Capsule()
                    .fill(selected ? colors.primary : colors.surfaceVariant)
            )
            .overlay {
                if !selected && colors.isAmoled {
                    Capsule().stroke(colors.outline, lineWidth: 0.75)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    // MARK: - Step 2: Matched Tracks Preview, Cover Artwork & Unmatched Rescue

    private func previewContent(_ result: PlaylistLinkPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                playlistCoverPreview(result)

                VStack(alignment: .leading, spacing: 4) {
                    Text(result.title)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(2)

                    Text(
                        ReChordL10n.format(
                            "playlist_link_track_count",
                            fallback: "%lld tracks ready to import",
                            Int64(result.songs.count)
                        )
                    )
                    .font(.system(size: 13.5))
                    .foregroundStyle(colors.onSurfaceVariant)

                    if result.partial {
                        Text(
                            ReChordL10n.string(
                                "playlist_link_partial",
                                fallback: "The source may only expose part of this playlist."
                            )
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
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

            if !result.missed.isEmpty {
                HStack(spacing: 8) {
                    Text(
                        ReChordL10n.format(
                            "spotify_import_unmatched",
                            fallback: "%lld songs weren't found on YouTube Music",
                            Int64(result.missed.count)
                        )
                    )
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(colors.onBackground)

                    Spacer(minLength: 4)

                    Button {
                        copyUnmatchedList(result.missed)
                    } label: {
                        Label(
                            copiedUnmatched
                                ? ReChordL10n.string("playlist_link_copied", fallback: "Copied")
                                : ReChordL10n.string("playlist_link_copy_unmatched", fallback: "Copy list"),
                            systemImage: copiedUnmatched ? "checkmark" : "doc.on.doc"
                        )
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(colors.surfaceVariant, in: Capsule())
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(isRetryingLoose || isSaving)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(result.missed.enumerated()), id: \.offset) { _, track in
                            Text(
                                track.artist.isEmpty
                                    ? track.title
                                    : "\(track.title) · \(track.artist)"
                            )
                            .font(.system(size: 12.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .frame(maxHeight: 180)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(colors.surfaceVariant)
                )
                .overlay {
                    if colors.isAmoled {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    }
                }

                Button {
                    retryUnmatchedLoosely(result)
                } label: {
                    HStack(spacing: 8) {
                        if isRetryingLoose {
                            ProgressView()
                                .tint(colors.onBackground)
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(
                            isRetryingLoose
                                ? (statusMessage ?? ReChordL10n.string("playlist_link_retry_loose", fallback: "Retry loose match"))
                                : ReChordL10n.string("playlist_link_retry_loose", fallback: "Retry loose match")
                        )
                    }
                }
                .buttonStyle(ReChordActionButtonStyle(prominent: false))
                .disabled(isRetryingLoose || isSaving)
            }

            Button {
                commitImport(result)
            } label: {
                HStack(spacing: 8) {
                    if isSaving {
                        ProgressView()
                            .tint(colors.onPrimary)
                            .controlSize(.small)
                    }
                    Text(ReChordL10n.string("spotify_import_button", fallback: "Import"))
                }
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: true))
            .disabled(isSaving || isRetryingLoose || result.songs.isEmpty)
            .padding(.top, 4)

            Button {
                previewGeneration += 1
                activeTask?.cancel()
                isRetryingLoose = false
                preview = nil
                statusMessage = nil
                didFail = false
                copiedUnmatched = false
            } label: {
                Text(ReChordL10n.string("back", fallback: "Back"))
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: false))
            .disabled(isSaving)
        }
    }

    @ViewBuilder
    private func playlistCoverPreview(_ result: PlaylistLinkPreview) -> some View {
        if let rawCover = result.coverUrl, let url = URL(string: rawCover) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    SongArtworkView(song: result.songs.first, size: 68, cornerRadius: 10)
                }
            }
            .frame(width: 68, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            SongArtworkView(song: result.songs.first, size: 68, cornerRadius: 10)
        }
    }

    // MARK: - Actions

    private func pasteFromClipboard() {
        let raw: String?
        #if canImport(UIKit)
        raw = UIPasteboard.general.string
        #elseif canImport(AppKit)
        raw = NSPasteboard.general.string(forType: .string)
        #else
        raw = nil
        #endif
        guard let raw else { return }
        let extracted = PlaylistLinkImporter.extractSupportedUrl(from: raw)
            ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extracted.isEmpty {
            linkText = extracted
            didFail = false
            statusMessage = nil
        }
    }

    private func copyUnmatchedList(_ missed: [PlaylistImportTrack]) {
        let text = missed.map { track in
            track.artist.isEmpty ? track.title : "\(track.title) - \(track.artist)"
        }.joined(separator: "\n")
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        copiedUnmatched = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copiedUnmatched = false
        }
    }

    private func startPreview() {
        let trimmedLink = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLink.isEmpty else { return }

        let lang = effectiveLanguage
        let qobuzStreamable = QobuzStore.shared.isSignedIn && QobuzStore.shared.canStream

        isWorking = true
        didFail = false
        copiedUnmatched = false
        statusMessage = ReChordL10n.string("playlist_link_fetching", fallback: "Reading playlist…")

        previewGeneration += 1
        let generation = previewGeneration
        activeTask?.cancel()
        activeTask = Task {
            defer {
                if previewGeneration == generation {
                    isWorking = false
                }
            }
            do {
                let result = try await PlaylistLinkImporter.load(
                    link: trimmedLink,
                    language: lang,
                    innerTube: online.innerTube,
                    qobuzCanStream: qobuzStreamable
                ) { done, total in
                    Task { @MainActor in
                        guard previewGeneration == generation, isWorking else { return }
                        statusMessage = ReChordL10n.format(
                            "spotify_import_matching",
                            fallback: "Matching songs %lld of %lld",
                            Int64(done),
                            Int64(total)
                        )
                    }
                }
                guard previewGeneration == generation else { return }
                if Task.isCancelled {
                    statusMessage = nil
                    return
                }
                if result.songs.isEmpty && result.missed.isEmpty {
                    didFail = true
                    statusMessage = ReChordL10n.string(
                        "spotify_import_none",
                        fallback: "None of those songs were found on YouTube Music."
                    )
                } else {
                    preview = result
                }
            } catch is CancellationError {
                // User cancelled or dismissed sheet.
                if previewGeneration == generation {
                    statusMessage = nil
                }
            } catch {
                guard previewGeneration == generation else { return }
                if Task.isCancelled {
                    statusMessage = nil
                    return
                }
                didFail = true
                statusMessage = ReChordL10n.format(
                    "spotify_import_failed",
                    fallback: "Couldn't import the playlist: %@",
                    error.localizedDescription
                )
            }
        }
    }

    private func retryUnmatchedLoosely(_ current: PlaylistLinkPreview) {
        guard !isRetryingLoose, !current.missed.isEmpty else { return }
        let lang = effectiveLanguage
        isRetryingLoose = true
        statusMessage = ReChordL10n.string("playlist_link_retry_loose", fallback: "Retry loose match")

        previewGeneration += 1
        let generation = previewGeneration
        activeTask?.cancel()
        activeTask = Task {
            defer {
                if previewGeneration == generation {
                    isRetryingLoose = false
                    statusMessage = nil
                }
            }
            do {
                let (rescued, stillMissed) = try await PlaylistLinkImporter.retryMissed(
                    current.missed,
                    language: lang,
                    innerTube: online.innerTube
                ) { done, total in
                    Task { @MainActor in
                        guard previewGeneration == generation, isRetryingLoose else { return }
                        statusMessage = ReChordL10n.format(
                            "spotify_import_matching",
                            fallback: "Matching songs %lld of %lld",
                            Int64(done),
                            Int64(total)
                        )
                    }
                }
                guard !Task.isCancelled, previewGeneration == generation else { return }
                var mergedSongs = current.songs
                var seenIds = Set(mergedSongs.map(\.videoId))
                for song in rescued where seenIds.insert(song.videoId).inserted {
                    mergedSongs.append(song)
                }
                preview = PlaylistLinkPreview(
                    title: current.title,
                    songs: mergedSongs,
                    missed: stillMissed,
                    partial: current.partial,
                    coverUrl: current.coverUrl
                )
            } catch is CancellationError {
                // Cancelled
            } catch {
                // Keep existing preview unchanged on transient retry failure.
            }
        }
    }

    private func commitImport(_ result: PlaylistLinkPreview) {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let saveResult = await online.createPlaylistWithImportedSongs(
                title: result.title,
                privacy: privacy,
                songs: result.songs,
                saveToDevice: saveToDevice
            )
            isSaving = false
            onImported(saveResult)
            dismiss()
        }
    }
}

/// Wrapping horizontal chip layout for language preference pills (iOS 18+ SwiftUI `Layout`).
private struct FlowPillLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            lineHeight = max(lineHeight, size.height)
            currentX += size.width + spacing
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            lineHeight = max(lineHeight, size.height)
            currentX += size.width + spacing
        }
    }
}
