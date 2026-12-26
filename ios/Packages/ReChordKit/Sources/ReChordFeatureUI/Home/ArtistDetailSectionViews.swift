// ReChordFeatureUI — Artist detail sections: Featured Album, ordered Carousels (5-card preview + Show all),
// 16:9 Video / Live performance cards, and About the artist (bio + subscribers & monthly listeners).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

// MARK: - Featured Album Card (Android ArtistFeaturedReleaseCard Parity)

struct ArtistFeaturedAlbumCard: View {
    let release: BrowseCollection
    let colors: ReChordColors
    let onTap: () -> Void

    private var eyebrowText: String {
        let lower = release.subtitle.lowercased()
        if lower.contains("single") {
            return ReChordL10n.string("recent_single", fallback: "Recent Single")
        }
        if lower.contains("ep") {
            return ReChordL10n.string("recent_ep", fallback: "Recent EP")
        }
        return ReChordL10n.string("recent_album", fallback: "Recent Album")
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                SongArtworkView(
                    remoteURL: release.thumbnailURL,
                    size: 76,
                    cornerRadius: 10,
                    placeholderSymbol: "opticaldisc",
                    showBorder: true
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(eyebrowText.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)

                    Text(release.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if !release.subtitle.isEmpty {
                        Text(release.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.65))
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Ordered Artist Carousel Shelf (5-Card Preview + Show All + Video 16:9 Isolation)

struct ArtistCarouselShelfSection: View {
    let shelf: BrowseShelf
    let colors: ReChordColors
    let onTapCollection: (BrowseCollection) -> Void
    let onTapVideo: (Song, [Song]) -> Void
    let onShowAll: (BrowseShelf) -> Void

    private static let previewLimit = 5

    private var previewItems: [BrowseItem] {
        Array(shelf.items.prefix(Self.previewLimit))
    }

    private var canShowAll: Bool {
        shelf.items.count > Self.previewLimit || shelf.moreBrowseId != nil
    }

    private var shelfVideoSongs: [Song] {
        shelf.items.compactMap { item in
            if case .song(let song) = item { return song }
            return nil
        }
    }

    var body: some View {
        if !previewItems.isEmpty {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(previewItems) { item in
                            cardView(for: item)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                .listRowBackground(colors.background)
                .listRowSeparator(.hidden)
            } header: {
                if !shelf.title.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(shelf.title)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Spacer()
                        if canShowAll {
                            Button {
                                onShowAll(shelf)
                            } label: {
                                Text(ReChordL10n.string("show_all", fallback: "Show all"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .textCase(nil)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private func cardView(for item: BrowseItem) -> some View {
        switch item {
        case .song(let song):
            let isVideoCard = shelf.isVideoShelf || song.isVideo
            if isVideoCard {
                Button {
                    let list = shelfVideoSongs.isEmpty ? [song] : shelfVideoSongs
                    onTapVideo(song, list)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        ZStack(alignment: .bottomTrailing) {
                            SongArtworkView(
                                song: song,
                                size: nil,
                                cornerRadius: 10,
                                placeholderSymbol: "play.rectangle.fill",
                                showBorder: true,
                                preferredPixelSize: 480
                            )
                            .frame(width: 220, height: 124)

                            if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
                                Text(song.formattedDuration)
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .padding(6)
                            }
                        }

                        Text(song.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !song.artist.isEmpty {
                            Text(song.artist)
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 220, alignment: .leading)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    onTapVideo(song, [song])
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        SongArtworkView(song: song, size: 140, cornerRadius: 10, showBorder: true)
                        Text(song.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        if !song.artist.isEmpty {
                            Text(song.artist)
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: 140, alignment: .leading)
                }
                .buttonStyle(.plain)
            }

        case .collection(let nested):
            let isArtist = shelf.isArtistCardShelf || nested.kind == .artist
            Button {
                onTapCollection(nested)
            } label: {
                VStack(alignment: isArtist ? .center : .leading, spacing: 6) {
                    SongArtworkView(
                        remoteURL: nested.thumbnailURL,
                        size: 140,
                        cornerRadius: isArtist ? 70 : 10,
                        placeholderSymbol: isArtist ? "person.fill" : "square.stack.fill",
                        showBorder: true
                    )
                    Text(nested.title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                        .multilineTextAlignment(isArtist ? .center : .leading)
                    if !nested.subtitle.isEmpty {
                        Text(nested.subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                            .multilineTextAlignment(isArtist ? .center : .leading)
                    }
                }
                .frame(width: 140, alignment: isArtist ? .center : .leading)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Artist Shelf "Show all" Destination

struct ArtistShelfAllItemsView: View {
    let shelf: BrowseShelf
    let artistTitle: String
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var items: [BrowseItem]
    @State private var isLoading = false
    @State private var searchText = ""
    @State private var selectedCollection: BrowseCollection?

    init(
        shelf: BrowseShelf,
        artistTitle: String,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore
    ) {
        self.shelf = shelf
        self.artistTitle = artistTitle
        self.player = player
        self.online = online
        self._items = State(initialValue: shelf.items)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var filteredItems: [BrowseItem] {
        let matcher = LocalSearchMatcher(query: searchText)
        guard !matcher.isEmpty else { return items }
        return items.filter { item in
            matcher.matches(fields: [item.title, item.subtitle])
        }
    }

    private var videoSongs: [Song] {
        filteredItems.compactMap { item in
            if case .song(let s) = item { return s }
            return nil
        }
    }

    var body: some View {
        let current = filteredItems
        ScrollView {
            if isLoading && current.isEmpty {
                ProgressView()
                    .tint(colors.primary)
                    .padding(.top, 48)
                    .frame(maxWidth: .infinity)
            } else if current.isEmpty {
                ContentUnavailableView(
                    ReChordL10n.string("no_results", fallback: "No results"),
                    systemImage: shelf.isVideoShelf ? "play.rectangle" : "square.stack"
                )
                .padding(.top, 48)
            } else if shelf.isVideoShelf {
                LazyVStack(spacing: 14) {
                    ForEach(Array(videoSongs.enumerated()), id: \.offset) { index, song in
                        Button {
                            player.playCollection(videoSongs, startIndex: index)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(
                                    song: song,
                                    size: nil,
                                    cornerRadius: 8,
                                    placeholderSymbol: "play.rectangle.fill",
                                    showBorder: true,
                                    preferredPixelSize: 360
                                )
                                .frame(width: 128, height: 72)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.title)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    if !song.artist.isEmpty {
                                        Text(song.artist)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                    if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
                                        Text(song.formattedDuration)
                                            .font(.system(size: 11.5).monospacedDigit())
                                            .foregroundStyle(colors.onSurfaceVariant)
                                    }
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                let columns = [
                    GridItem(.flexible(), spacing: 14),
                    GridItem(.flexible(), spacing: 14),
                ]
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(current) { item in
                        switch item {
                        case .collection(let col):
                            let isArtist = shelf.isArtistCardShelf || col.kind == .artist
                            Button {
                                selectedCollection = col
                            } label: {
                                VStack(alignment: isArtist ? .center : .leading, spacing: 6) {
                                    GeometryReader { geo in
                                        let side = geo.size.width
                                        SongArtworkView(
                                            remoteURL: col.thumbnailURL,
                                            size: side,
                                            cornerRadius: isArtist ? side / 2 : 10,
                                            placeholderSymbol: isArtist ? "person.fill" : "square.stack.fill",
                                            showBorder: true
                                        )
                                    }
                                    .aspectRatio(1, contentMode: .fit)

                                    Text(col.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                        .multilineTextAlignment(isArtist ? .center : .leading)

                                    if !col.subtitle.isEmpty {
                                        Text(col.subtitle)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                            .multilineTextAlignment(isArtist ? .center : .leading)
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                        case .song(let song):
                            Button {
                                player.playCollection([song], startIndex: 0)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    GeometryReader { geo in
                                        SongArtworkView(
                                            song: song,
                                            size: geo.size.width,
                                            cornerRadius: 10,
                                            showBorder: true
                                        )
                                    }
                                    .aspectRatio(1, contentMode: .fit)

                                    Text(song.title)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    if !song.artist.isEmpty {
                                        Text(song.artist)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(shelf.title.isEmpty ? artistTitle : "\(artistTitle) · \(shelf.title)")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(
            text: $searchText,
            prompt: Text(ReChordL10n.string("search", fallback: "Search"))
        )
        .navigationDestination(item: $selectedCollection) { col in
            BrowseCollectionDetailView(collection: col, player: player, online: online)
        }
        .task {
            guard let moreBrowseId = shelf.moreBrowseId, !moreBrowseId.isEmpty else { return }
            isLoading = true
            defer { isLoading = false }
            if let page = try? await online.browseCollection(browseId: moreBrowseId, params: shelf.moreParams) {
                guard !Task.isCancelled else { return }
                let rawItems: [BrowseItem]
                if shelf.isVideoShelf {
                    rawItems = page.shelves.flatMap(\.items).map { item in
                        guard case .song(let song) = item else { return item }
                        return .song(song.markedAsVideo())
                    }
                } else {
                    rawItems = page.shelves.compactMap { s -> BrowseShelf? in
                        guard let isolated = s.isolatingVideos(), !isolated.isVideoShelf else { return nil }
                        return isolated
                    }.flatMap(\.items)
                }
                if !rawItems.isEmpty {
                    var seen = Set<String>()
                    items = rawItems.filter { seen.insert($0.id).inserted }
                }
            }
        }
    }
}

// MARK: - About the Artist Section (Expandable Bio + Subscribers & Monthly Listeners)

struct ArtistAboutSectionView: View {
    let description: String?
    let subscriberCountText: String?
    let monthlyListenerCount: String?
    let colors: ReChordColors

    @State private var isExpanded = false

    private var cleanDescription: String? {
        let trimmed = description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private var cleanSubscribers: String? {
        Self.extractCompactMetric(from: subscriberCountText)
    }

    private var cleanMonthlyListeners: String? {
        Self.extractCompactMetric(from: monthlyListenerCount)
    }

    var body: some View {
        if cleanDescription != nil || cleanSubscribers != nil || cleanMonthlyListeners != nil {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    if cleanSubscribers != nil || cleanMonthlyListeners != nil {
                        HStack(spacing: 12) {
                            if let subs = cleanSubscribers {
                                metricTile(
                                    value: subs,
                                    label: ReChordL10n.string("artist_subscribers_label", fallback: "Subscribers")
                                )
                            }
                            if let monthly = cleanMonthlyListeners {
                                metricTile(
                                    value: monthly,
                                    label: ReChordL10n.string("artist_monthly_listeners_label", fallback: "Monthly listeners")
                                )
                            }
                        }
                    }

                    if let bio = cleanDescription {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(bio)
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineSpacing(3)
                                .lineLimit(isExpanded ? nil : 4)
                                .multilineTextAlignment(.leading)

                            if bio.count > 180 || bio.contains("\n") {
                                Button {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        isExpanded.toggle()
                                    }
                                } label: {
                                    Text(
                                        isExpanded
                                            ? ReChordL10n.string("less", fallback: "Less")
                                            : ReChordL10n.string("more", fallback: "More")
                                    )
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0))
                .listRowBackground(colors.background)
                .listRowSeparator(.hidden)
            } header: {
                Text(ReChordL10n.string("about_artist", fallback: "About the artist"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .textCase(nil)
                    .padding(.vertical, 4)
            }
        }
    }

    private func metricTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.system(size: 17, weight: .bold).monospacedDigit())
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(colors.outline, lineWidth: 0.75)
        )
    }

    /// Strips redundant unit labels (e.g. `"1.2M subscribers"` -> `"1.2M"`,
    /// `"42.1M monthly audience"` -> `"42.1M"`, `"1,2 Mio. Abonnenten"` -> `"1,2 Mio."`)
    /// so metric tiles show crisp numbers above the localized caption.
    static func extractCompactMetric(from raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let suffixes = [
            " monthly listeners", " monthly audience", " subscribers", " subscriber", " listeners",
            " abonnenten", " monatliche hörer", " monatliches publikum",
            " suscriptores", " oyentes mensuales", " audiencia mensual",
            " d’abonnés", " d'abonnés", " abonnés", " auditeurs mensuels",
            " inscritos", " ouvintes mensais",
            " iscritti", " ascoltatori mensili",
            " subskrybentów", " miesięcznych słuchaczy",
            " abone", " aylık dinleyici",
            " подписчиков", " слушателей в месяц",
            " pendengar bulanan",
            " người đăng ký", " người nghe hằng tháng",
            " คนติดตาม", " ผู้ติดตาม", " ผู้ฟังรายเดือน",
            " מנויים", " מאזינים חודשיים",
            " सदस्य", " मासिक श्रोता",
            "人のチャンネル登録者", " チャンネル登録者", "人の月間視聴者", " 月間視聴者", "月間視聴者",
            " 位订阅者", "位订阅者", " 位訂閱者", "位訂閱者", " 名订阅者", "名订阅者", " 名訂閱者", "名訂閱者",
            " 位月度听众", "位月度听众", " 位每月聽眾", "位每月聽眾", " 名月度听众", "名月度听众", " 名每月聽眾", "名每月聽眾",
            "月度听众", "每月聽眾",
            " 구독자", " 명의 월간 시청자", "명의 월간 시청자",
        ]
        for suffix in suffixes {
            if let range = trimmed.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive]) {
                let candidate = String(trimmed[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty {
                    return candidate
                }
            }
        }
        return trimmed
    }
}
