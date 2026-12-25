// ReChordUI — Playlist Link Import sheet (Android SpotifyImportAlert.kt parity).
// Supports Spotify, Apple Music, and YouTube Music playlist links with language preference,
// privacy selector (when signed in), live matching progress, unmatched track preview, and
// automatic on-device fallback when signed out or when YouTube Music creation fails.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordNetwork
import SwiftUI

/// Multi-service playlist link importer matching Android `SpotifyImportAlert`.
public struct PlaylistLinkImportSheet: View {
    public let online: OnlineMusicStore
    public let onImported: (OnlineMusicStore.PlaylistImportSaveResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var linkText = ""
    @State private var selectedLanguage = "No Preference"
    @State private var customLanguage = ""
    @State private var privacy: PlaylistPrivacy = .private
    @State private var isWorking = false
    @State private var isSaving = false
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
        isWorking || isSaving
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

    // MARK: - Step 1: Link Input, Language Preference & Privacy

    private var inputContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(statusMessage ?? "Apple Music · Spotify · YouTube Music")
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

                if !linkText.isEmpty && !isBusy {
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

            // Privacy selector (YouTube Music setting; shown only when signed in)
            if online.isSignedInToYouTube {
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

    // MARK: - Step 2: Matched Tracks Preview & Import

    private func previewContent(_ result: PlaylistLinkPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .center, spacing: 6) {
                Text(result.title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)

                Text(
                    ReChordL10n.format(
                        "playlist_link_track_count",
                        fallback: "%lld tracks ready to import",
                        Int64(result.songs.count)
                    )
                )
                .font(.system(size: 14))
                .foregroundStyle(colors.onSurfaceVariant)

                if result.partial {
                    Text(
                        ReChordL10n.string(
                            "playlist_link_partial",
                            fallback: "The source may only expose part of this playlist."
                        )
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)

            if !result.missed.isEmpty {
                Text(
                    ReChordL10n.format(
                        "spotify_import_unmatched",
                        fallback: "%lld songs weren't found on YouTube Music",
                        Int64(result.missed.count)
                    )
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(colors.onBackground)
                .frame(maxWidth: .infinity, alignment: .center)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(result.missed) { track in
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
                .frame(maxHeight: 200)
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
            .disabled(isSaving)
            .padding(.top, 4)

            Button {
                preview = nil
                statusMessage = nil
                didFail = false
            } label: {
                Text(ReChordL10n.string("back", fallback: "Back"))
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: false))
            .disabled(isSaving)
        }
    }

    // MARK: - Actions

    private func startPreview() {
        let trimmedLink = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLink.isEmpty else { return }

        let effectiveLanguage: String?
        if selectedLanguage == "Manual / Other" {
            let trimmed = customLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
            effectiveLanguage = trimmed.isEmpty ? nil : trimmed
        } else {
            effectiveLanguage = selectedLanguage
        }

        isWorking = true
        didFail = false
        statusMessage = ReChordL10n.string("playlist_link_fetching", fallback: "Reading playlist…")

        previewGeneration += 1
        let generation = previewGeneration
        activeTask?.cancel()
        activeTask = Task {
            do {
                let result = try await PlaylistLinkImporter.load(
                    link: trimmedLink,
                    language: effectiveLanguage,
                    innerTube: online.innerTube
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
                guard !Task.isCancelled, previewGeneration == generation else { return }
                if result.songs.isEmpty {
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
            } catch {
                guard previewGeneration == generation else { return }
                didFail = true
                statusMessage = ReChordL10n.format(
                    "spotify_import_failed",
                    fallback: "Couldn't import the playlist: %@",
                    error.localizedDescription
                )
            }
            if previewGeneration == generation {
                isWorking = false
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
                songs: result.songs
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
