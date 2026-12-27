// ReChordUI — WebDAV / SMB Remote Libraries Browser & Atomic Local Audio Tag Editor Sheet.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Remote Libraries (WebDAV & SMB)

public struct RemoteLibrariesView: View {
    public let store: RemoteLibraryStore
    public let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showAddServer = false
    @State private var nameInput = ""
    @State private var urlInput = ""
    @State private var usernameInput = ""
    @State private var passwordInput = ""
    @State private var kindInput: RemoteServerProtocol = .webdav

    public init(store: RemoteLibraryStore, player: ReChordPlayerEngine) {
        self.store = store
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        List {
            Section {
                ForEach(store.servers) { server in
                    if server.kind == .webdav, let baseURL = URL(string: server.baseURL) {
                        NavigationLink {
                            WebDAVBrowserView(server: server, directoryURL: baseURL, store: store, player: player)
                        } label: {
                            serverRow(server)
                        }
                    } else {
                        serverRow(server)
                    }
                }
                .onDelete { offsets in
                    let idsToRemove = offsets.compactMap { idx in
                        store.servers.indices.contains(idx) ? store.servers[idx].id : nil
                    }
                    for id in idsToRemove {
                        store.removeServer(id: id)
                    }
                }

                if store.servers.isEmpty {
                    ContentUnavailableView(
                        "No Remote Libraries",
                        systemImage: "server.rack",
                        description: Text("Add a WebDAV server or connect an SMB NAS share via the iOS Files app.")
                    )
                }
            } header: {
                Text("Configured Servers")
            } footer: {
                Text("Tip: For SMBv3 NAS shares, connect in the Apple Files app (Connect to Server) and add the mounted folder in Local Hi-Res Library for native kernel-accelerated streaming.")
            }
            .listRowBackground(colors.surfaceVariant)
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle("WebDAV & SMB")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddServer = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddServer) {
            NavigationStack {
                Form {
                    Picker("Protocol", selection: $kindInput) {
                        ForEach(RemoteServerProtocol.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    TextField("Display Name", text: $nameInput)
                    TextField(kindInput == .webdav ? "https://nas.local/webdav/music" : "smb://nas.local/music", text: $urlInput)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                    TextField("Username (optional)", text: $usernameInput)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("Password (stored in Keychain)", text: $passwordInput)
                }
                .scrollContentBackground(.hidden)
                .background(colors.background.ignoresSafeArea())
                .navigationTitle("Add Remote Server")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showAddServer = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let trimmedURL = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmedURL.isEmpty else { return }
                            let cfg = RemoteServerConfig(
                                name: nameInput.isEmpty ? trimmedURL : nameInput,
                                kind: kindInput,
                                baseURL: trimmedURL,
                                username: usernameInput
                            )
                            store.saveServer(cfg, password: passwordInput)
                            nameInput = ""
                            urlInput = ""
                            usernameInput = ""
                            passwordInput = ""
                            showAddServer = false
                        }
                        .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .tint(colors.primary)
        }
    }

    private func serverRow(_ server: RemoteServerConfig) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: server.kind == .webdav ? "globe" : "externaldrive.connected.to.line.below")
                    .foregroundStyle(colors.onBackground)
                Text(server.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
            }
            Text(server.baseURL)
                .font(.caption)
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(1)
        }
    }
}

public struct WebDAVBrowserView: View {
    public let server: RemoteServerConfig
    public let directoryURL: URL
    public let store: RemoteLibraryStore
    public let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var entries: [WebDAVEntry] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(server: RemoteServerConfig, directoryURL: URL, store: RemoteLibraryStore, player: ReChordPlayerEngine) {
        self.server = server
        self.directoryURL = directoryURL
        self.store = store
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        Group {
            if isLoading {
                ProgressView("Loading directory…")
            } else if let errorMessage {
                ContentUnavailableView(
                    "Connection Error",
                    systemImage: "wifi.exclamationmark",
                    description: Text(errorMessage)
                )
            } else {
                List(entries) { entry in
                    Group {
                        if entry.isDirectory {
                            NavigationLink {
                                WebDAVBrowserView(server: server, directoryURL: entry.url, store: store, player: player)
                            } label: {
                                Label(entry.name, systemImage: "folder.fill")
                            }
                        } else if entry.isSupportedAudio {
                            Button {
                                playAudioEntry(entry)
                            } label: {
                                HStack {
                                    Image(systemName: "music.note")
                                        .foregroundStyle(colors.onBackground)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.body)
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        if let len = entry.contentLength {
                                            Text(ByteCountFormatter.string(fromByteCount: len, countStyle: .file))
                                                .font(.caption2)
                                                .foregroundStyle(colors.onSurfaceVariant)
                                        }
                                    }
                                    Spacer()
                                    Text(entry.url.pathExtension.uppercased())
                                        .font(.caption2.bold())
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowBackground(colors.surfaceVariant)
                }
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .navigationTitle(directoryURL.lastPathComponent.isEmpty ? server.name : directoryURL.lastPathComponent)
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            entries = try await WebDAVClient.shared.listDirectory(
                at: directoryURL,
                username: server.username,
                password: store.password(for: server)
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func playAudioEntry(_ entry: WebDAVEntry) {
        guard let serverBaseURL = URL(string: server.baseURL),
              WebDAVClient.sameOrigin(entry.url, serverBaseURL) else {
            errorMessage = "Blocked cross-origin WebDAV track URL."
            return
        }
        let song = WebDAVClient.song(from: entry, server: server)
        player.playCollection([song], startIndex: 0, shuffle: false)
    }
}

// MARK: - Atomic Local Audio Tag Editor Sheet

public struct TagEditorSheet: View {
    public let song: Song
    public let library: LocalLibraryStore?
    public let player: ReChordPlayerEngine?
    public let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var tags = AudioTagPayload()
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var showChangeArtwork = false
    @State private var artworkRefreshNonce = 0
    @State private var errorMessage: String?

    public init(
        song: Song,
        library: LocalLibraryStore? = nil,
        player: ReChordPlayerEngine? = nil,
        onSaved: @escaping () -> Void = {}
    ) {
        self.song = song
        self.library = library
        self.player = player
        self.onSaved = onSaved
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isLandscape = verticalSizeClass == .compact
                    || (geo.size.width > geo.size.height && geo.size.width >= 560)
                Group {
                    if isLoading {
                        VStack(spacing: 12) {
                            ProgressView()
                                .tint(colors.primary)
                            Text("Reading embedded tags…")
                                .font(.subheadline)
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if isLandscape {
                        HStack(alignment: .top, spacing: 20) {
                            ScrollView(.vertical, showsIndicators: false) {
                                artworkSummaryColumn(artworkSize: min(176, max(120, geo.size.height * 0.44)))
                                    .padding(.vertical, 12)
                            }
                            .frame(width: min(280, max(210, geo.size.width * 0.36)))

                            ScrollView(.vertical, showsIndicators: true) {
                                metadataFieldsColumn
                                    .padding(.vertical, 12)
                            }
                            .scrollDismissesKeyboard(.interactively)
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, 16)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(spacing: 16) {
                                artworkSummaryColumn(artworkSize: 132)
                                metadataFieldsColumn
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
            .navigationTitle(ReChordL10n.string("local_edit_tags", fallback: "Edit tags"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("save", fallback: "Save")) {
                        save()
                    }
                    .fontWeight(.semibold)
                    .disabled(isLoading || isSaving || !AudioTagEditor.canEditTags(for: song))
                }
            }
            .sheet(isPresented: $showChangeArtwork) {
                SquareCropSheet(
                    playlistTitle: song.title,
                    navigationTitle: ReChordL10n.string("change_artwork", fallback: "Change artwork")
                ) { jpegData in
                    try await saveEmbeddedArtwork(jpegData)
                }
                .environment(\.rechordThemePreference, themePreference)
            }
            .task {
                guard !song.isCueSplitTrack, let url = song.localURL else {
                    if song.isCueSplitTrack {
                        errorMessage = AudioTagEditorError.cueSplitTrackUnsupported.localizedDescription
                    }
                    isLoading = false
                    return
                }
                let loaded: AudioTagPayload?
                if let library {
                    loaded = await library.withFolderAccess(for: url) {
                        try? await AudioTagEditor.readTags(from: url)
                    }
                } else {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    loaded = try? await AudioTagEditor.readTags(from: url)
                }
                tags = loaded ?? AudioTagPayload()
                if tags.title.isEmpty { tags.title = song.title }
                if tags.artist.isEmpty { tags.artist = song.artist }
                if tags.album.isEmpty, let album = song.albumName { tags.album = album }
                if tags.albumArtist.isEmpty, let aa = song.albumArtist { tags.albumArtist = aa }
                if tags.genre.isEmpty, let genre = song.genre { tags.genre = genre }
                if tags.year.isEmpty, let rd = song.effectiveReleaseDate { tags.year = rd }
                if tags.trackNumber.isEmpty, let tn = song.trackNumber { tags.trackNumber = String(tn) }
                if tags.discNumber.isEmpty, let dn = song.discNumber { tags.discNumber = String(dn) }
                if loaded == nil {
                    errorMessage = "Could not read existing file tags; pre-filled from library metadata."
                }
                isLoading = false
            }
        }
        .tint(colors.primary)
        .presentationDragIndicator(.visible)
    }

    private func artworkSummaryColumn(artworkSize: CGFloat) -> some View {
        VStack(spacing: 12) {
            SongArtworkView(song: song, size: artworkSize, cornerRadius: 12)
                .id(artworkRefreshNonce)
                .shadow(color: .black.opacity(0.24), radius: 12, y: 5)

            if let fileName = song.localURL?.lastPathComponent {
                Text(fileName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }

            if let badge = song.technicalBadgeText {
                QualityBadge(text: badge, isHiRes: song.isHiRes)
            }

            if AudioTagEditor.canEditTags(for: song) {
                Button {
                    showChangeArtwork = true
                } label: {
                    Label(
                        ReChordL10n.string("change_artwork", fallback: "Change artwork"),
                        systemImage: "photo"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(colors.surfaceVariant, in: Capsule())
                    .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }

            Text("Tags are written atomically to a temporary file and swapped cleanly across FLAC, MP3, M4A, M4B, ALAC, OGG, Opus, and WebM without re-encoding audio.")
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

    private var metadataFieldsColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ReChordL10n.string("metadata", fallback: "Metadata").uppercased())
                .font(.caption.weight(.semibold))
                .tracking(0.4)
                .foregroundStyle(colors.onSurfaceVariant)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                tagFieldRow(label: ReChordL10n.string("title", fallback: "Title"), text: $tags.title)
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(label: ReChordL10n.string("artist", fallback: "Artist"), text: $tags.artist)
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(label: ReChordL10n.string("album", fallback: "Album"), text: $tags.album)
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(label: ReChordL10n.string("album_artist", fallback: "Album Artist"), text: $tags.albumArtist)
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(label: ReChordL10n.string("genre", fallback: "Genre"), text: $tags.genre)
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(
                    label: ReChordL10n.string("release_date", fallback: "Release date"),
                    placeholder: "YYYY-MM-DD",
                    text: $tags.year
                )
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(label: ReChordL10n.string("track_number", fallback: "Track Number"), text: $tags.trackNumber)
                Divider().overlay(colors.outline).padding(.leading, 14)
                tagFieldRow(label: ReChordL10n.string("disc_number", fallback: "Disc Number"), text: $tags.discNumber)
            }
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.isAmoled ? colors.outline : Color.clear, lineWidth: 0.75)
            )

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(ReChordPalette.accentRed)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func tagFieldRow(label: String, placeholder: String? = nil, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(colors.onSurfaceVariant)
            TextField(placeholder ?? label, text: text)
                .font(.body)
                .foregroundStyle(colors.onBackground)
                .disabled(!AudioTagEditor.canEditTags(for: song) || isSaving)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func saveEmbeddedArtwork(_ jpegData: Data) async throws {
        guard AudioTagEditor.canEditTags(for: song), let url = song.localURL else {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        let songSnapshot = song
        if let library {
            try await library.withFolderAccess(for: url) {
                try await AudioTagEditor.writeArtwork(jpegData, to: url, for: songSnapshot)
            }
        } else {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try await AudioTagEditor.writeArtwork(jpegData, to: url, for: songSnapshot)
        }
        await ArtworkCache.shared.invalidate(forAudioURL: url)
        artworkRefreshNonce &+= 1
        onSaved()
    }

    private func save() {
        guard !isSaving else { return }
        guard AudioTagEditor.canEditTags(for: song), let url = song.localURL else {
            errorMessage = song.isCueSplitTrack
                ? AudioTagEditorError.cueSplitTrackUnsupported.localizedDescription
                : "Tag editing is not supported for this track."
            return
        }
        isSaving = true
        errorMessage = nil
        let payload = tags
        let songSnapshot = song
        let lib = library
        let eng = player
        Task { @MainActor in
            do {
                if let lib {
                    try await lib.withFolderAccess(for: url) {
                        try await AudioTagEditor.writeTags(payload, to: url, for: songSnapshot)
                    }
                } else {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    try await AudioTagEditor.writeTags(payload, to: url, for: songSnapshot)
                }
                await ArtworkCache.shared.invalidate(forAudioURL: url)

                let trimmedTitle = payload.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedArtist = payload.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedAlbum = payload.album.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedAlbumArtist = payload.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedGenre = payload.genre.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedDate = payload.year.trimmingCharacters(in: .whitespacesAndNewlines)
                let parsedRelease = ReleaseDateParser.parseReleaseDate(trimmedDate)
                let parsedYear = ReleaseDateParser.parseYear(parsedRelease ?? trimmedDate)
                let parsedTrack = Int(payload.trackNumber.split(separator: "/").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                let parsedDisc = Int(payload.discNumber.split(separator: "/").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                let updatedSong = songSnapshot.applyingTagUpdates(
                    title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                    artist: trimmedArtist.isEmpty ? nil : trimmedArtist,
                    albumName: .some(trimmedAlbum.isEmpty ? nil : trimmedAlbum),
                    albumArtist: .some(trimmedAlbumArtist.isEmpty ? nil : trimmedAlbumArtist),
                    genre: .some(trimmedGenre.isEmpty ? nil : trimmedGenre),
                    trackNumber: .some((parsedTrack ?? 0) > 0 ? parsedTrack : nil),
                    discNumber: .some((parsedDisc ?? 0) > 0 ? parsedDisc : nil),
                    year: .some(parsedYear),
                    releaseDate: .some(parsedRelease)
                )
                lib?.applyUpdatedSongs([updatedSong])
                eng?.refreshMetadataInQueue(for: [updatedSong])

                isSaving = false
                onSaved()
                dismiss()
            } catch {
                isSaving = false
                errorMessage = "Could not save tags: \(error.localizedDescription)"
            }
        }
    }
}
