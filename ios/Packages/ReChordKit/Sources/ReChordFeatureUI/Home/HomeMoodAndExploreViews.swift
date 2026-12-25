// HomeView — Top Pick hero card, Mood tiles/grid/detail, Explore & Radio destination pages.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Top Pick Hero Card

struct TopPickCardView: View {
    let pick: TopPick
    let colors: ReChordColors

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            SongArtworkView(
                remoteURL: pick.thumbnailURL,
                size: 288,
                cornerRadius: 0,
                placeholderSymbol: pick.isArtistCollection ? "person.fill" : "music.note"
            )
            .frame(width: 244, height: 288)
            .clipped()

            LinearGradient(
                colors: [
                    Color.black.opacity(0.0),
                    Color.black.opacity(0.32),
                    Color.black.opacity(0.84),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(pick.eyebrow.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(1)
                Text(pick.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                if !pick.subtitle.isEmpty {
                    Text(pick.subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(1)
                }
            }
            .padding(14)
        }
        .frame(width: 244, height: 288)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(colors.outline.opacity(0.65), lineWidth: 0.75)
        )
    }
}

// MARK: - Mood Tile & Moods Grid (Android FindYourMoodShelf / MoodGridPage Parity)

struct HomeMoodDestination: Hashable, Identifiable {
    var id: String { "\(browseId):\(params ?? title)" }
    let title: String
    let browseId: String
    let params: String?
}

struct MoodSquareTile: View {
    let mood: TopPickMood
    let width: CGFloat?
    let colors: ReChordColors

    private var gradientPair: (Color, Color) {
        switch mood {
        case .energy, .motivation, .sports:
            return (Color(red: 0.62, green: 0.24, blue: 0.12), Color(red: 0.90, green: 0.44, blue: 0.16))
        case .relax, .chill, .aloneTime, .wellbeing:
            return (Color(red: 0.11, green: 0.34, blue: 0.42), Color(red: 0.20, green: 0.56, blue: 0.62))
        case .feelingBlue, .heartbreak, .sleep:
            return (Color(red: 0.13, green: 0.20, blue: 0.34), Color(red: 0.22, green: 0.36, blue: 0.56))
        case .feelGood, .morning, .summertime, .holiday:
            return (Color(red: 0.72, green: 0.45, blue: 0.10), Color(red: 0.92, green: 0.68, blue: 0.22))
        case .focus, .work, .commuting:
            return (Color(red: 0.15, green: 0.26, blue: 0.24), Color(red: 0.26, green: 0.46, blue: 0.40))
        case .love, .evening, .eatingCooking:
            return (Color(red: 0.54, green: 0.14, blue: 0.22), Color(red: 0.80, green: 0.28, blue: 0.34))
        case .party, .social, .weekend, .gaming:
            return (Color(red: 0.18, green: 0.36, blue: 0.20), Color(red: 0.32, green: 0.62, blue: 0.30))
        case .afterHours, .home, .fitness, .outdoors:
            return (Color(red: 0.22, green: 0.22, blue: 0.25), Color(red: 0.38, green: 0.38, blue: 0.42))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                LinearGradient(
                    colors: [gradientPair.0, gradientPair.1],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 92, height: 92)
                    .offset(x: -24, y: -22)

                Image(systemName: mood.sfSymbol)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))

                VStack {
                    HStack {
                        Spacer()
                        ReChordLogoMark(color: .white, size: 15)
                            .padding(9)
                    }
                    Spacer()
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline.opacity(0.6), lineWidth: 0.75)
            )

            Text(mood.displayTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }
}

struct AllMoodsGridView: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    let colors: ReChordColors

    @State private var selectedMood: HomeMoodDestination?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(TopPickMood.allCases) { mood in
                    Button {
                        selectedMood = HomeMoodDestination(
                            title: mood.displayTitle,
                            browseId: TopPickMood.categoryBrowseId,
                            params: mood.params
                        )
                    } label: {
                        MoodSquareTile(mood: mood, width: nil, colors: colors)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Moods & Activities")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $selectedMood) { destination in
            MoodCategoryDetailView(destination: destination, player: player, online: online)
        }
    }
}

// MARK: - Mood / Genre Category Detail Page

struct MoodCategoryDetailView: View {
    let destination: HomeMoodDestination
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var shelves: [BrowseShelf] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedCollection: BrowseCollection?
    @State private var infoSong: Song?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(colors.primary)
                            .padding(.vertical, 48)
                        Spacer()
                    }
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Unable to Load Category", systemImage: "wifi.slash")
                    } description: {
                        Text(errorMessage)
                    }
                } else if shelves.isEmpty {
                    ContentUnavailableView(
                        "No Playlists Found",
                        systemImage: "music.note.list",
                        description: Text("Try another mood or genre category.")
                    )
                } else {
                    ForEach(shelves) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(shelf.title)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(shelf.items) { item in
                                        Button {
                                            switch item {
                                            case .song(let song):
                                                let songs = shelf.items.compactMap { entry -> Song? in
                                                    if case .song(let s) = entry { return s }
                                                    return nil
                                                }
                                                let idx = songs.firstIndex(where: { $0.videoId == song.videoId }) ?? 0
                                                player.playCollection(songs.isEmpty ? [song] : songs, startIndex: idx)
                                            case .collection(let col):
                                                selectedCollection = col
                                            }
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                switch item {
                                                case .song(let song):
                                                    SongArtworkView(song: song, size: 152, cornerRadius: 10)
                                                case .collection(let col):
                                                    SongArtworkView(
                                                        remoteURL: col.thumbnailURL,
                                                        size: 152,
                                                        cornerRadius: col.kind == .artist ? 76 : 10,
                                                        placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
                                                    )
                                                }
                                                Text(item.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(colors.onBackground)
                                                    .lineLimit(1)
                                                Text(item.subtitle)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 152, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if case .song(let song) = item {
                                                SongActionsMenuItems(
                                                    song: song,
                                                    player: player,
                                                    online: online,
                                                    onOpenSongInfo: { infoSong = song }
                                                )
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 14)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(destination.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $selectedCollection) { col in
            BrowseCollectionDetailView(collection: col, player: player, online: online)
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
        .task {
            isLoading = true
            defer { isLoading = false }
            do {
                shelves = try await online.browseMoodCategory(
                    browseId: destination.browseId,
                    params: destination.params
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Explore Destination Page (Android Explore Parity)

struct HomeExploreDetailView: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedCollection: BrowseCollection?
    @State private var selectedMood: HomeMoodDestination?
    @State private var infoSong: Song?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if online.isLoadingExplore && online.exploreShelves.isEmpty && online.moodGenreSections.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("Loading Explore…")
                            .tint(colors.primary)
                            .padding(.vertical, 48)
                        Spacer()
                    }
                } else {
                    ForEach(online.exploreShelves) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(shelf.title)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(shelf.items) { item in
                                        Button {
                                            switch item {
                                            case .song(let song):
                                                let songs = shelf.items.compactMap { entry -> Song? in
                                                    if case .song(let s) = entry { return s }
                                                    return nil
                                                }
                                                let idx = songs.firstIndex(where: { $0.videoId == song.videoId }) ?? 0
                                                player.playCollection(songs.isEmpty ? [song] : songs, startIndex: idx)
                                            case .collection(let col):
                                                selectedCollection = col
                                            }
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                switch item {
                                                case .song(let song):
                                                    SongArtworkView(song: song, size: 152, cornerRadius: 10)
                                                case .collection(let col):
                                                    SongArtworkView(
                                                        remoteURL: col.thumbnailURL,
                                                        size: 152,
                                                        cornerRadius: col.kind == .artist ? 76 : 10,
                                                        placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
                                                    )
                                                }
                                                Text(item.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(colors.onBackground)
                                                    .lineLimit(1)
                                                Text(item.subtitle)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 152, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if case .song(let song) = item {
                                                SongActionsMenuItems(
                                                    song: song,
                                                    player: player,
                                                    online: online,
                                                    onOpenSongInfo: { infoSong = song }
                                                )
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }

                    ForEach(online.moodGenreSections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)

                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                spacing: 10
                            ) {
                                ForEach(section.items) { item in
                                    Button {
                                        selectedMood = HomeMoodDestination(
                                            title: item.title,
                                            browseId: item.browseId,
                                            params: item.params
                                        )
                                    } label: {
                                        HStack(spacing: 10) {
                                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                                .fill(stripeColor(for: item.stripeColorARGB))
                                                .frame(width: 4, height: 24)
                                            Text(item.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(colors.onBackground)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 46)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(colors.surfaceVariant)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(colors.outline, lineWidth: 0.5)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.vertical, 14)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Explore")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable {
            await online.refreshExplore(force: true)
        }
        .task {
            if online.exploreShelves.isEmpty || online.moodGenreSections.isEmpty {
                await online.refreshExplore()
            }
        }
        .navigationDestination(item: $selectedCollection) { col in
            BrowseCollectionDetailView(collection: col, player: player, online: online)
        }
        .navigationDestination(item: $selectedMood) { dest in
            MoodCategoryDetailView(destination: dest, player: player, online: online)
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }

    private func stripeColor(for argb: UInt32?) -> Color {
        guard let argb else { return colors.primary }
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - Radio Destination Page

struct HomeRadioDetailView: View {
    let player: ReChordPlayerEngine
    let library: LocalLibraryStore
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var loadingRadioId: String?

    private struct Station: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let query: String
        let symbol: String
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var stations: [Station] {
        var list: [Station] = []
        if let seed = player.currentSong ?? player.settings.likedSongs.first {
            list.append(Station(
                id: "personal-mix",
                title: "My Mix Radio",
                subtitle: "Inspired by \(seed.artist)",
                query: "\(seed.artist) \(seed.title)",
                symbol: "waveform"
            ))
        }
        list.append(contentsOf: [
            Station(
                id: "discover",
                title: "Discover Radio",
                subtitle: "Fresh picks & essentials",
                query: "indie electronic chill mix",
                symbol: "dot.radiowaves.left.and.right"
            ),
            Station(
                id: "chill",
                title: "Chill & Ambient",
                subtitle: "Relaxed late-night listening",
                query: "ambient chill instrumental",
                symbol: "moon.stars"
            ),
            Station(
                id: "acoustic",
                title: "Acoustic Sessions",
                subtitle: "Unplugged & live studio cuts",
                query: "acoustic sessions live",
                symbol: "guitars"
            ),
            Station(
                id: "focus",
                title: "Deep Focus",
                subtitle: "Lo-fi & steady instrumental flow",
                query: "lofi study beats instrumental",
                symbol: "headphones"
            ),
            Station(
                id: "energy",
                title: "High Energy",
                subtitle: "Upbeat tracks & driving tempo",
                query: "upbeat workout electronic hits",
                symbol: "bolt.fill"
            ),
        ])
        return list
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                ForEach(stations) { station in
                    Button {
                        startStation(station)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                ZStack {
                                    Circle()
                                        .fill(colors.primary.opacity(0.12))
                                        .frame(width: 36, height: 36)
                                    if loadingRadioId == station.id {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(colors.primary)
                                    } else {
                                        Image(systemName: station.symbol)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(colors.onBackground)
                                    }
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(station.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(station.subtitle)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(2)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(colors.outline, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingRadioId != nil)
                }
            }
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Radio")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func startStation(_ station: Station) {
        loadingRadioId = station.id
        Task {
            defer { loadingRadioId = nil }
            let onlineSongs = await online.search(query: station.query, scope: .youtube)
            if !onlineSongs.isEmpty {
                player.playCollection(onlineSongs, startIndex: 0, shuffle: true)
            } else if !library.snapshot.songs.isEmpty {
                player.playCollection(library.snapshot.songs, startIndex: 0, shuffle: true)
            }
        }
    }
}
