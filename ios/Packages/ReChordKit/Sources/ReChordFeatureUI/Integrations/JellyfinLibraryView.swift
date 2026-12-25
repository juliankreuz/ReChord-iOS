// ReChordUI — Jellyfin Connect Sheet & Library Browser (Songs, Albums, Artists, Playlists) (v1.32.0 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Jellyfin Connect & Sign-In Sheet

public struct JellyfinConnectSheet: View {
    public let store: JellyfinStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var urlInput: String
    @State private var usernameInput: String
    @State private var passwordInput: String = ""
    @State private var feedbackText: String?
    @State private var feedbackIsError: Bool = false

    public init(store: JellyfinStore) {
        self.store = store
        _urlInput = State(initialValue: store.serverURL)
        _usernameInput = State(initialValue: store.username)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var canSubmitSignIn: Bool {
        !store.isAuthenticating
            && JellyfinConfig.hasValidServerURL(urlInput)
            && !usernameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canTestConnection: Bool {
        !store.isAuthenticating && JellyfinConfig.hasValidServerURL(urlInput)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if store.isConfigured {
                        ReChordSettingsGroup(
                            header: ReChordL10n.string("jellyfin", fallback: "Jellyfin"),
                            topSpacing: 16,
                            colors: colors
                        ) {
                            ReChordSettingsRow(
                                icon: "checkmark.circle.fill",
                                title: store.displayServerName,
                                subtitle: "\(store.username) · \(store.serverURL)",
                                colors: colors
                            )
                        }
                    }

                    ReChordSettingsGroup(
                        header: ReChordL10n.string("webdav_server_url", fallback: "Server URL"),
                        footer: ReChordL10n.string(
                            "jellyfin_description",
                            fallback: "Connect ReChord to your Jellyfin server to browse and stream your original audio files directly."
                        ),
                        topSpacing: store.isConfigured ? 14 : 16,
                        colors: colors
                    ) {
                        VStack(spacing: 0) {
                            TextField(
                                ReChordL10n.string("jellyfin_server_url_hint", fallback: "https://jellyfin.example.com"),
                                text: $urlInput
                            )
                            #if os(iOS)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)

                            ReChordRowDivider(startInset: 16, colors: colors)

                            TextField(
                                ReChordL10n.string("username", fallback: "Username"),
                                text: $usernameInput
                            )
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)

                            ReChordRowDivider(startInset: 16, colors: colors)

                            SecureField(
                                ReChordL10n.string("password", fallback: "Password"),
                                text: $passwordInput
                            )
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }
                    }

                    if let feedbackText, !feedbackText.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(feedbackIsError ? Color.red : ReChordPalette.verifiedGreen)
                            Text(feedbackText)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .background(colors.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(colors.outline, lineWidth: 0.75)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                    }

                    VStack(spacing: 10) {
                        Button {
                            Task { await performSignIn() }
                        } label: {
                            HStack(spacing: 8) {
                                if store.isAuthenticating {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(colors.onPrimary)
                                }
                                Text(ReChordL10n.string("sign_in", fallback: "Sign in"))
                                    .font(.system(size: 16, weight: .semibold))
                            }
                            .foregroundStyle(canSubmitSignIn ? colors.onPrimary : colors.onBackground.opacity(0.45))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                canSubmitSignIn ? colors.primary : colors.surface,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSubmitSignIn)

                        Button {
                            Task { await performTestConnection() }
                        } label: {
                            Text(ReChordL10n.string("test", fallback: "Test"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(colors.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(colors.outline, lineWidth: 0.75)
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(!canTestConnection)
                        .opacity(canTestConnection ? 1.0 : 0.45)

                        if store.isConfigured {
                            Button(role: .destructive) {
                                Task {
                                    await store.disconnect()
                                    urlInput = ""
                                    usernameInput = ""
                                    passwordInput = ""
                                    feedbackText = nil
                                    dismiss()
                                }
                            } label: {
                                Text(ReChordL10n.string("jellyfin_disconnect", fallback: "Disconnect"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Color.red)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(colors.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(Color.red.opacity(0.35), lineWidth: 0.75)
                                    }
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                }
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("jellyfin", fallback: "Jellyfin"))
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
        .tint(colors.primary)
        .presentationDragIndicator(.visible)
    }

    private func performTestConnection() async {
        feedbackText = nil
        feedbackIsError = false
        let result = await store.testConnection(serverURL: urlInput)
        switch result {
        case .success(let serverName):
            feedbackIsError = false
            let connectedLabel = ReChordL10n.string("connected", fallback: "Connected")
            if let serverName, !serverName.isEmpty {
                feedbackText = "\(connectedLabel) · \(serverName)"
            } else {
                feedbackText = connectedLabel
            }
        case .failure(let error):
            feedbackIsError = true
            feedbackText = String(
                format: ReChordL10n.string("jellyfin_test_failed", fallback: "Couldn’t connect: %@"),
                error.localizedDescription
            )
        }
    }

    private func performSignIn() async {
        feedbackText = nil
        feedbackIsError = false
        let result = await store.signInAndSave(
            serverURL: urlInput,
            username: usernameInput,
            password: passwordInput
        )
        switch result {
        case .success:
            passwordInput = ""
            await store.loadLibrary(force: true)
            dismiss()
        case .failure(let error):
            feedbackIsError = true
            feedbackText = error.localizedDescription
        }
    }
}

// MARK: - Jellyfin Library Browser

private enum JellyfinBrowseTab: String, CaseIterable, Identifiable {
    case songs
    case albums
    case artists
    case playlists

    var id: String { rawValue }

    var label: String {
        switch self {
        case .songs: return ReChordL10n.string("songs", fallback: "Songs")
        case .albums: return ReChordL10n.string("albums", fallback: "Albums")
        case .artists: return ReChordL10n.string("artists", fallback: "Artists")
        case .playlists: return ReChordL10n.string("playlists", fallback: "Playlists")
        }
    }
}

private struct JellyfinNamedGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let songs: [Song]
    let thumbnailURL: URL?
    let isCircular: Bool
}

public struct JellyfinLibraryView: View {
    public let store: JellyfinStore
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedTab: JellyfinBrowseTab = .songs
    @State private var searchText: String = ""
    @State private var showConnectSheet: Bool = false

    public init(
        store: JellyfinStore,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil
    ) {
        self.store = store
        self.player = player
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var filteredSongs: [Song] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.songs }
        return store.songs.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || ($0.albumName?.localizedCaseInsensitiveContains(q) ?? false)
                || ($0.albumArtist?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var albumGroups: [JellyfinNamedGroup] {
        let grouped = Dictionary(grouping: filteredSongs) { song -> String in
            let album = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return album.isEmpty ? "Unknown Album" : album
        }
        return grouped.map { albumTitle, tracks in
            let artistLabel = tracks.first?.albumArtist ?? tracks.first?.artist ?? ""
            let sortedTracks = tracks.sorted { lhs, rhs in
                let ld = lhs.discNumber ?? 1
                let rd = rhs.discNumber ?? 1
                if ld != rd { return ld < rd }
                let lt = lhs.trackNumber ?? Int.max
                let rt = rhs.trackNumber ?? Int.max
                if lt != rt { return lt < rt }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return JellyfinNamedGroup(
                id: "jf-album::\(albumTitle)",
                title: albumTitle,
                subtitle: artistLabel.isEmpty ? "\(sortedTracks.count) tracks" : "\(artistLabel) · \(sortedTracks.count)",
                songs: sortedTracks,
                thumbnailURL: sortedTracks.first?.thumbnailURL,
                isCircular: false
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var artistGroups: [JellyfinNamedGroup] {
        let grouped = Dictionary(grouping: filteredSongs) { song -> String in
            let artist = (song.albumArtist ?? song.artist).trimmingCharacters(in: .whitespacesAndNewlines)
            return artist.isEmpty ? "Unknown Artist" : artist
        }
        return grouped.map { artistName, tracks in
            JellyfinNamedGroup(
                id: "jf-artist::\(artistName)",
                title: artistName,
                subtitle: "\(tracks.count) \(tracks.count == 1 ? "song" : "songs")",
                songs: tracks,
                thumbnailURL: tracks.first?.thumbnailURL,
                isCircular: true
            )
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var filteredPlaylists: [JellyfinPlaylist] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return store.playlists }
        return store.playlists.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    public var body: some View {
        Group {
            if !store.isConfigured {
                notConfiguredView
            } else if store.isLoading && store.songs.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = store.errorMessage, store.songs.isEmpty {
                ContentUnavailableView {
                    Label(store.displayServerName, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(ReChordL10n.string("retry", fallback: "Retry")) {
                        Task { await store.loadLibrary(force: true) }
                    }
                    .buttonStyle(.borderedProminent)

                    Button(ReChordL10n.string("sign_in", fallback: "Sign in")) {
                        showConnectSheet = true
                    }
                    .buttonStyle(.bordered)
                }
            } else if store.songs.isEmpty {
                ContentUnavailableView {
                    Label(store.displayServerName, systemImage: "music.note")
                } description: {
                    Text(
                        ReChordL10n.string(
                            "jellyfin_empty",
                            fallback: "No audio files found on the Jellyfin server. Check the server in Sources."
                        )
                    )
                } actions: {
                    Button(ReChordL10n.string("retry", fallback: "Retry")) {
                        Task { await store.loadLibrary(force: true) }
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                contentList
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(store.isConfigured ? store.displayServerName : ReChordL10n.string("jellyfin", fallback: "Jellyfin"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .searchable(text: $searchText, prompt: Text(ReChordL10n.string("search", fallback: "Search")))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showConnectSheet = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel(ReChordL10n.string("jellyfin", fallback: "Jellyfin"))
            }
        }
        .sheet(isPresented: $showConnectSheet) {
            JellyfinConnectSheet(store: store)
                .environment(\.rechordThemePreference, themePreference)
        }
        .task {
            if store.isConfigured && store.songs.isEmpty {
                await store.loadLibrary(force: false)
            }
        }
    }

    private var notConfiguredView: some View {
        ContentUnavailableView {
            Label(
                ReChordL10n.string("jellyfin", fallback: "Jellyfin"),
                systemImage: "server.rack"
            )
        } description: {
            Text(
                ReChordL10n.string(
                    "jellyfin_description",
                    fallback: "Connect ReChord to your Jellyfin server to browse and stream your original audio files directly."
                )
            )
        } actions: {
            Button(ReChordL10n.string("sign_in", fallback: "Sign in")) {
                showConnectSheet = true
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var contentList: some View {
        List {
            Section {
                Picker("Category", selection: $selectedTab) {
                    ForEach(JellyfinBrowseTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)

                if selectedTab == .songs && !filteredSongs.isEmpty {
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(filteredSongs, startIndex: 0, shuffle: false)
                        } label: {
                            Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(colors.primary, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            player.playCollection(filteredSongs, startIndex: 0, shuffle: true)
                        } label: {
                            Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(colors.surface, in: Capsule())
                                .overlay {
                                    Capsule().stroke(colors.outline, lineWidth: 0.75)
                                }
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 10, trailing: 16))
                    .listRowSeparator(.hidden)
                }
            }

            switch selectedTab {
            case .songs:
                if filteredSongs.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(Array(filteredSongs.enumerated()), id: \.element.videoId) { idx, song in
                        jellyfinSongRow(song: song, allSongs: filteredSongs, index: idx)
                    }
                }

            case .albums:
                ForEach(albumGroups) { group in
                    NavigationLink {
                        JellyfinCollectionDetailView(
                            title: group.title,
                            subtitle: group.subtitle,
                            songs: group.songs,
                            player: player,
                            online: online
                        )
                    } label: {
                        jellyfinGroupRow(group)
                    }
                    .listRowBackground(colors.background)
                }

            case .artists:
                ForEach(artistGroups) { group in
                    NavigationLink {
                        JellyfinCollectionDetailView(
                            title: group.title,
                            subtitle: group.subtitle,
                            songs: group.songs,
                            player: player,
                            online: online
                        )
                    } label: {
                        jellyfinGroupRow(group)
                    }
                    .listRowBackground(colors.background)
                }

            case .playlists:
                if filteredPlaylists.isEmpty {
                    Text(ReChordL10n.string("no_playlists", fallback: "No playlists found"))
                        .font(.subheadline)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(filteredPlaylists) { playlist in
                        NavigationLink {
                            JellyfinPlaylistDetailView(
                                playlist: playlist,
                                store: store,
                                player: player,
                                online: online
                            )
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(
                                    remoteURL: playlist.thumbnailURL,
                                    size: 48,
                                    cornerRadius: 8
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Text("\(playlist.trackCount) \(playlist.trackCount == 1 ? "track" : "tracks")")
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                            }
                        }
                        .listRowBackground(colors.background)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable {
            await store.loadLibrary(force: true)
        }
    }

    private func jellyfinSongRow(song: Song, allSongs: [Song], index: Int) -> some View {
        let isActive = player.currentSong?.videoId == song.videoId
        return HStack(spacing: 12) {
            Button {
                player.playCollection(allSongs, startIndex: index)
            } label: {
                HStack(spacing: 12) {
                    SongArtworkView(song: song, size: 48, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.system(size: 15, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? colors.primary : colors.onBackground)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(song.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            if let badge = song.technicalBadgeText {
                                Text(badge)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(colors.outline.opacity(0.6), in: Capsule())
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    Text(song.formattedDuration)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SongRowOverflowButton(
                song: song,
                player: player,
                online: online,
                colors: colors
            )
        }
        .listRowBackground(colors.background)
    }

    private func jellyfinGroupRow(_ group: JellyfinNamedGroup) -> some View {
        HStack(spacing: 12) {
            SongArtworkView(
                remoteURL: group.thumbnailURL,
                size: 50,
                cornerRadius: group.isCircular ? 25 : 8
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                Text(group.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - Detail Views

private struct JellyfinCollectionDetailView: View {
    let title: String
    let subtitle: String
    let songs: [Song]
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        List {
            if !songs.isEmpty {
                HStack(spacing: 12) {
                    Button {
                        player.playCollection(songs, startIndex: 0, shuffle: false)
                    } label: {
                        Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(colors.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.playCollection(songs, startIndex: 0, shuffle: true)
                    } label: {
                        Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(colors.surface, in: Capsule())
                            .overlay {
                                Capsule().stroke(colors.outline, lineWidth: 0.75)
                            }
                    }
                    .buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(Array(songs.enumerated()), id: \.offset) { idx, song in
                HStack(spacing: 12) {
                    Button {
                        player.playCollection(songs, startIndex: idx)
                    } label: {
                        HStack(spacing: 12) {
                            SongArtworkView(song: song, size: 46, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(song.artist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Text(song.formattedDuration)
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    SongRowOverflowButton(song: song, player: player, online: online, colors: colors)
                }
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct JellyfinPlaylistDetailView: View {
    let playlist: JellyfinPlaylist
    let store: JellyfinStore
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?

    @State private var songs: [Song] = []
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if songs.isEmpty {
                ContentUnavailableView {
                    Label(playlist.name, systemImage: "music.note.list")
                } description: {
                    Text(
                        ReChordL10n.string(
                            "jellyfin_empty",
                            fallback: "No audio files found on the Jellyfin server. Check the server in Sources."
                        )
                    )
                }
            } else {
                JellyfinCollectionDetailView(
                    title: playlist.name,
                    subtitle: "\(songs.count) tracks",
                    songs: songs,
                    player: player,
                    online: online
                )
            }
        }
        .navigationTitle(playlist.name)
        .task {
            isLoading = true
            songs = await store.loadPlaylistSongs(playlistId: playlist.id)
            isLoading = false
        }
    }
}
