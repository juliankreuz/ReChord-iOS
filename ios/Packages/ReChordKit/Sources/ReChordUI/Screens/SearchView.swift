// ReChordUI — Unified multi-source Search screen (YouTube Music, JioSaavn, Open Add-ons, Local Hi-Res).
// Strict ReChord monochrome palette with real album art, top-right Settings button, and universal SongActionsMenu.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

public struct SearchView: View {
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var query = ""
    @State private var scope: OnlineMusicStore.SearchScope = .youtube
    @State private var results: [Song] = []
    @State private var suggestions: [String] = []
    @State private var isSearching = false
    @State private var hasSearchedCurrentQuery = false
    @State private var lastSubmittedQuery = ""
    @State private var suggestionTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var infoSong: Song?

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var availableScopes: [OnlineMusicStore.SearchScope] {
        if player.settings.appMode == .localOnly {
            return [.local]
        }
        return OnlineMusicStore.SearchScope.allCases.filter { candidate in
            candidate != .jiosaavn || player.settings.jioSaavnEnabled
        }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if availableScopes.count > 1 {
                    Picker("Source", selection: $scope) {
                        ForEach(availableScopes) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }

                List {
                    if isSearching && results.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView("Searching \(scope.rawValue)…")
                                .tint(colors.primary)
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView(
                            "Search Music",
                            systemImage: "magnifyingglass",
                            description: Text("Search by track name, artist name, or album.")
                        )
                        .listRowBackground(Color.clear)
                    } else if results.isEmpty && !suggestions.isEmpty && !hasSearchedCurrentQuery {
                        Section("Suggestions") {
                            ForEach(suggestions, id: \.self) { suggestion in
                                Button {
                                    lastSubmittedQuery = suggestion
                                    query = suggestion
                                    runSearch(for: suggestion)
                                } label: {
                                    Label(suggestion, systemImage: "magnifyingglass")
                                        .foregroundStyle(colors.onBackground)
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(colors.background)
                            }
                        }
                    } else if results.isEmpty && hasSearchedCurrentQuery {
                        ContentUnavailableView.search(text: query)
                            .listRowBackground(Color.clear)
                    } else if !results.isEmpty {
                        if !suggestions.isEmpty && !hasSearchedCurrentQuery {
                            Section("Suggestions") {
                                ForEach(suggestions.prefix(4), id: \.self) { suggestion in
                                    Button {
                                        lastSubmittedQuery = suggestion
                                        query = suggestion
                                        runSearch(for: suggestion)
                                    } label: {
                                        Label(suggestion, systemImage: "magnifyingglass")
                                            .foregroundStyle(colors.onBackground)
                                    }
                                    .buttonStyle(.plain)
                                    .listRowBackground(colors.background)
                                }
                            }
                        }

                        Section(isSearching ? "Updating Results…" : "Tracks") {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, song in
                                HStack(spacing: 10) {
                                    Button {
                                        player.playCollection(results, startIndex: index)
                                    } label: {
                                        HStack(spacing: 12) {
                                            SongArtworkView(song: song, size: 48, cornerRadius: 8)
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
                                            if let badge = song.technicalBadgeText {
                                                Text(badge)
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    SongRowOverflowButton(
                                        song: song,
                                        player: player,
                                        online: online,
                                        colors: colors,
                                        onOpenSongInfo: { infoSong = song }
                                    )
                                }
                                .listRowBackground(colors.background)
                                .contextMenu {
                                    SongActionsMenuItems(
                                        song: song,
                                        player: player,
                                        online: online,
                                        onOpenSongInfo: { infoSong = song }
                                    )
                                }
                                .swipeActions(edge: .trailing) {
                                    Button {
                                        if player.settings.playNextOnSwipe {
                                            player.playNext(song)
                                        } else {
                                            player.addToQueue(song)
                                        }
                                    } label: {
                                        Label(
                                            player.settings.playNextOnSwipe ? "Play Next" : "Add to Queue",
                                            systemImage: player.settings.playNextOnSwipe ? "text.insert" : "text.append"
                                        )
                                    }
                                    .tint(Color(white: 0.28))

                                    if song.sourceKind != .local {
                                        Button {
                                            Task { try? await online.downloadTrack(song) }
                                        } label: {
                                            Label("Download", systemImage: "arrow.down.circle")
                                        }
                                        .tint(Color(white: 0.42))
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(colors.background)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Songs, albums, artists")
            .toolbar {
                if let action = onOpenAccountMenu ?? onOpenSettings {
                    ToolbarItem(placement: .primaryAction) {
                        TopBarSettingsButton(
                            isSignedIn: online.isSignedInToYouTube,
                            avatarURL: online.activeAvatarURL,
                            colors: colors,
                            onSwipeProfile: onSwipeProfile,
                            action: action
                        )
                    }
                }
            }
            .onAppear {
                reconcileActiveScope()
            }
            .onChange(of: player.settings.appMode) { _, _ in
                reconcileActiveScope()
            }
            .onChange(of: player.settings.jioSaavnEnabled) { _, _ in
                reconcileActiveScope()
            }
            .onSubmit(of: .search) {
                lastSubmittedQuery = query
                runSearch(for: query)
            }
            .onChange(of: query) { _, newValue in
                if !lastSubmittedQuery.isEmpty && newValue == lastSubmittedQuery {
                    return
                }
                lastSubmittedQuery = ""
                scheduleTypeaheadOrLocal(newValue)
            }
            .onChange(of: scope) { _, _ in
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    runSearch(for: query)
                }
            }
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
        }
        .tint(colors.primary)
    }

    private func reconcileActiveScope() {
        if !availableScopes.contains(scope) {
            scope = availableScopes.first ?? .local
        }
    }

    private func scheduleTypeaheadOrLocal(_ text: String) {
        suggestionTask?.cancel()
        searchTask?.cancel()
        isSearching = false
        hasSearchedCurrentQuery = false

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            suggestions = []
            return
        }

        if scope == .local {
            results = filterLocalSongs(matching: trimmed)
            suggestions = []
            hasSearchedCurrentQuery = true
            return
        }

        results = []
        let activeScope = scope

        if activeScope == .youtube {
            suggestionTask = Task {
                try? await Task.sleep(for: .milliseconds(200))
                if Task.isCancelled { return }
                let fetched = await online.searchSuggestions(for: trimmed)
                if !Task.isCancelled {
                    suggestions = fetched
                }
            }
        } else {
            suggestions = []
        }

        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            if Task.isCancelled { return }
            isSearching = true
            defer { isSearching = false }
            let found = await online.search(query: trimmed, scope: activeScope)
            if !Task.isCancelled {
                results = found
                hasSearchedCurrentQuery = true
            }
        }
    }

    private func runSearch(for text: String) {
        suggestionTask?.cancel()
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            suggestions = []
            isSearching = false
            hasSearchedCurrentQuery = false
            return
        }
        if scope == .local {
            results = filterLocalSongs(matching: trimmed)
            suggestions = []
            isSearching = false
            hasSearchedCurrentQuery = true
            return
        }

        let activeScope = scope
        isSearching = true
        hasSearchedCurrentQuery = false
        searchTask = Task {
            defer { isSearching = false }
            let found = await online.search(query: trimmed, scope: activeScope)
            if !Task.isCancelled {
                results = found
                hasSearchedCurrentQuery = true
            }
        }
    }

    private func filterLocalSongs(matching query: String) -> [Song] {
        let tokens = query
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        return library.snapshot.songs.filter { song in
            tokens.allSatisfy { token in
                song.title.localizedCaseInsensitiveContains(token)
                    || song.artist.localizedCaseInsensitiveContains(token)
                    || (song.albumName?.localizedCaseInsensitiveContains(token) ?? false)
            }
        }
    }
}
