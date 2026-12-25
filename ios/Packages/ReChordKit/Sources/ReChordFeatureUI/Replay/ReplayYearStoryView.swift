// ReChordUI — Full-screen Replay Year story host (Android ReplayYearHost.kt / ReplayYearStories.kt parity).
// Interactive slide stories: Opener, Minutes, Top Artist, Top Artists, Top Song, Top Songs, Months, Summary.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI

/// Full-screen interactive Replay year recap presented when tapping `REPLAY'YY ▶` on Home.
public struct ReplayYearStoryView: View {
    public let yearSummary: ReplayYearSummary
    public let onDismiss: () -> Void

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var currentIndex: Int = 0
    @State private var slideProgress: Double = 0
    @State private var isPaused: Bool = false
    @State private var accentColor: Color = ReplayYearButton.fallbackColor
    @GestureState private var isStoryDragAlive: Bool = false
    @State private var storyDragAxis: StoryDragAxis = .undecided
    @State private var pullDismissOffsetY: CGFloat = 0
    @State private var horizontalSwipeOffsetX: CGFloat = 0
    @State private var isDismissingByDrag: Bool = false

    private enum Slide: Identifiable, Hashable {
        case opener
        case minutes
        case topArtist
        case topArtists
        case topSong
        case topSongs
        case months
        case summary

        var id: Self { self }
    }

    public init(yearSummary: ReplayYearSummary, onDismiss: @escaping () -> Void) {
        self.yearSummary = yearSummary
        self.onDismiss = onDismiss
    }

    private var slides: [Slide] {
        if yearSummary.isEmpty {
            return [.opener]
        }
        var result: [Slide] = [.opener]
        if yearSummary.summary.totalMinutes > 0 || yearSummary.summary.totalPlays > 0 {
            result.append(.minutes)
        }
        if !yearSummary.summary.topArtists.isEmpty {
            result.append(.topArtist)
        }
        if yearSummary.summary.topArtists.count > 1 {
            result.append(.topArtists)
        }
        if !yearSummary.summary.topTracks.isEmpty {
            result.append(.topSong)
        }
        if yearSummary.summary.topTracks.count > 1 {
            result.append(.topSongs)
        }
        if !yearSummary.monthTops.isEmpty {
            result.append(.months)
        }
        result.append(.summary)
        return result
    }

    private var shareText: String {
        var lines: [String] = ["My ReChord Replay '\(String(format: "%02d", yearSummary.year % 100))"]
        if yearSummary.summary.totalMinutes > 0 {
            lines.append("\(yearSummary.summary.totalMinutes) minutes listened · \(yearSummary.summary.totalPlays) plays")
        }
        if let topArtist = yearSummary.summary.topArtists.first {
            lines.append("Top Artist: \(topArtist.artist)")
        }
        if let topSong = yearSummary.summary.topTracks.first {
            lines.append("Top Song: \(topSong.title) — \(topSong.artist)")
        }
        return lines.joined(separator: "\n")
    }

    public var body: some View {
        let activeSlides = slides
        let safeIndex = min(max(0, currentIndex), max(0, activeSlides.count - 1))
        let currentSlide = activeSlides[safeIndex]
        let isRTL = layoutDirection == .rightToLeft
        let pullScale = systemReduceMotion
            ? 1.0
            : GestureNavigationMath.fullScreenPullScale(offsetY: Double(pullDismissOffsetY))
        let pullCornerRadius = systemReduceMotion
            ? 0.0
            : GestureNavigationMath.fullScreenPullCornerRadius(offsetY: Double(pullDismissOffsetY))
        let pullBackdropOpacity = GestureNavigationMath.scrimOpacity(
            baseOpacity: 1.0,
            offset: Double(pullDismissOffsetY),
            travel: 320.0
        )

        let slideSwipeOffsetX = CGFloat(
            GestureNavigationMath.swiftUIOffsetX(
                physicalX: Double(horizontalSwipeOffsetX),
                isRTL: isRTL
            )
        )

        ZStack {
            Color.black.opacity(pullBackdropOpacity)
                .ignoresSafeArea()

            ZStack {
                storyBackdrop

                GeometryReader { geo in
                    HStack(spacing: 0) {
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: geo.size.width * 0.30)
                            .onTapGesture {
                                guard !isStoryDragAlive, pullDismissOffsetY == 0 else { return }
                                stepBackward()
                            }
                        Color.clear
                            .contentShape(Rectangle())
                            .frame(width: geo.size.width * 0.70)
                            .onTapGesture {
                                guard !isStoryDragAlive, pullDismissOffsetY == 0 else { return }
                                stepForward(total: activeSlides.count)
                            }
                    }
                    .onLongPressGesture(minimumDuration: 0.25, pressing: { pressing in
                        isPaused = pressing
                    }, perform: {})
                }

                VStack(spacing: 0) {
                    topChrome(slideCount: activeSlides.count, activeIndex: safeIndex)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    Spacer(minLength: 16)

                    slideContent(currentSlide)
                        .id(currentSlide)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        .padding(.horizontal, 24)
                        .offset(x: systemReduceMotion ? 0 : slideSwipeOffsetX)
                        .allowsHitTesting(currentSlide == .summary)

                    Spacer(minLength: 24)

                    bottomHints(slideCount: activeSlides.count, activeIndex: safeIndex)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 22)
                }
                .animation(.easeOut(duration: 0.24), value: safeIndex)
            }
            .clipShape(RoundedRectangle(cornerRadius: CGFloat(pullCornerRadius), style: .continuous))
            .scaleEffect(CGFloat(pullScale))
            .offset(y: systemReduceMotion ? 0 : max(0, pullDismissOffsetY))
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: CGFloat(GestureNavigationMath.storyTouchSlop), coordinateSpace: .global)
                .updating($isStoryDragAlive) { _, alive, _ in
                    alive = true
                }
                .onChanged { value in
                    guard !isDismissingByDrag else { return }
                    if storyDragAxis == .undecided {
                        let resolved = GestureNavigationMath.resolveStoryDragAxis(
                            dx: Double(value.translation.width),
                            dy: Double(value.translation.height)
                        )
                        guard resolved != .undecided else { return }
                        storyDragAxis = resolved
                    }

                    switch storyDragAxis {
                    case .verticalDismiss:
                        pullDismissOffsetY = max(0, value.translation.height)
                    case .horizontalStep:
                        let damped = max(-72, min(72, value.translation.width * 0.38))
                        horizontalSwipeOffsetX = damped
                    case .undecided, .rejected:
                        break
                    }
                }
                .onEnded { value in
                    let latched = storyDragAxis
                    storyDragAxis = .undecided
                    guard !isDismissingByDrag else { return }

                    switch latched {
                    case .verticalDismiss:
                        let offsetY = max(0, Double(value.translation.height))
                        let velocityY = Double(value.velocity.height)
                        if GestureNavigationMath.shouldCommitVerticalDismiss(
                            offsetY: offsetY,
                            velocityY: velocityY,
                            distanceThreshold: 110.0,
                            velocityThreshold: 560.0
                        ) {
                            isDismissingByDrag = true
                            onDismiss()
                        } else {
                            resetStoryDragOffsets()
                        }
                    case .horizontalStep:
                        let step = GestureNavigationMath.storyStepDirection(
                            dx: Double(value.translation.width),
                            velocityX: Double(value.velocity.width),
                            isRTL: isRTL
                        )
                        resetStoryDragOffsets()
                        switch step {
                        case .next:
                            stepForward(total: activeSlides.count)
                        case .previous:
                            stepBackward()
                        case nil:
                            break
                        }
                    case .undecided, .rejected:
                        resetStoryDragOffsets()
                    }
                }
        )
        .onChange(of: isStoryDragAlive) { _, alive in
            if !alive && !isDismissingByDrag && (storyDragAxis != .undecided || pullDismissOffsetY != 0 || horizontalSwipeOffsetX != 0) {
                storyDragAxis = .undecided
                resetStoryDragOffsets()
            }
        }
        .preferredColorScheme(.dark)
        .task(id: yearSummary.leadArtworkURL?.absoluteString ?? "") {
            await loadAccentColor()
        }
        .task(id: safeIndex) {
            await advanceSlideTimer(total: activeSlides.count)
        }
    }

    private func resetStoryDragOffsets() {
        guard pullDismissOffsetY != 0 || horizontalSwipeOffsetX != 0 else { return }
        if systemReduceMotion {
            pullDismissOffsetY = 0
            horizontalSwipeOffsetX = 0
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                pullDismissOffsetY = 0
                horizontalSwipeOffsetX = 0
            }
        }
    }

    private var storyBackdrop: some View {
        ZStack {
            Color(red: 0.05, green: 0.05, blue: 0.06)
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    accentColor.opacity(0.46),
                    accentColor.opacity(0.14),
                    Color.clear,
                ],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 520
            )
            .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color.black.opacity(0.15),
                    Color.black.opacity(0.62),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    private func topChrome(slideCount: Int, activeIndex: Int) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(0..<slideCount, id: \.self) { idx in
                    GeometryReader { barGeo in
                        let fillFraction: Double = {
                            if idx < activeIndex { return 1.0 }
                            if idx == activeIndex { return min(1.0, max(0.0, slideProgress)) }
                            return 0.0
                        }()
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.white.opacity(0.24))
                            Capsule()
                                .fill(Color.white)
                                .frame(width: barGeo.size.width * fillFraction)
                        }
                    }
                    .frame(height: 3)
                }
            }

            HStack(spacing: 12) {
                Text(ReplayYearRule.pillLabel(for: yearSummary.year))
                    .font(.system(size: 13, weight: .black))
                    .tracking(0.6)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(accentColor))

                Spacer()

                if !yearSummary.isEmpty {
                    ShareLink(item: shareText) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share")
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
        }
    }

    @ViewBuilder
    private func slideContent(_ slide: Slide) -> some View {
        switch slide {
        case .opener:
            openerSlide
        case .minutes:
            minutesSlide
        case .topArtist:
            topArtistSlide
        case .topArtists:
            topArtistsSlide
        case .topSong:
            topSongSlide
        case .topSongs:
            topSongsSlide
        case .months:
            monthsSlide
        case .summary:
            summarySlide
        }
    }

    private var openerSlide: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let leadURL = yearSummary.leadArtworkURL {
                SongArtworkView(remoteURL: leadURL, size: 176, cornerRadius: 20)
                    .shadow(color: .black.opacity(0.45), radius: 22, y: 10)
            }

            Text(String(yearSummary.year))
                .font(.system(size: 62, weight: .black, design: .rounded))
                .foregroundStyle(.white)

            Text(yearSummary.isEmpty
                ? "Your \(yearSummary.year) Replay is warming up."
                : "Your year in music, all in one place.")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)

            if yearSummary.isEmpty {
                Text("Play songs on ReChord to unlock your top artists, top songs, monthly highlights, and shareable summary.")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Tap to continue · Hold to pause")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var minutesSlide: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("TIME LISTENED")
                .font(.system(size: 13, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.68))

            Text(formattedNumber(max(yearSummary.summary.totalMinutes, 1)))
                .font(.system(size: 66, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(1)

            Text("minutes of music in \(yearSummary.year)")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white.opacity(0.92))

            HStack(spacing: 12) {
                statChip(value: formattedNumber(yearSummary.summary.totalPlays), label: "Plays")
                statChip(value: formattedNumber(yearSummary.uniqueTrackCount), label: "Songs")
                statChip(value: formattedNumber(yearSummary.uniqueArtistCount), label: "Artists")
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topArtistSlide: some View {
        let top = yearSummary.summary.topArtists.first
        return VStack(alignment: .leading, spacing: 18) {
            Text("YOUR #1 ARTIST")
                .font(.system(size: 13, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.68))

            if let artURL = yearSummary.leadArtworkURL {
                SongArtworkView(remoteURL: artURL, size: 156, cornerRadius: 78)
                    .shadow(color: .black.opacity(0.45), radius: 20, y: 8)
            }

            Text(top?.artist ?? "—")
                .font(.system(size: 36, weight: .black))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let top {
                let mins = Int((top.totalSeconds / 60.0).rounded())
                Text("\(top.playCount) plays\(mins > 0 ? " · \(mins) min" : "")")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topArtistsSlide: some View {
        let items = Array(yearSummary.summary.topArtists.prefix(5))
        return VStack(alignment: .leading, spacing: 16) {
            Text("TOP ARTISTS")
                .font(.system(size: 13, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.68))

            VStack(spacing: 12) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, artist in
                    HStack(spacing: 14) {
                        Text("\(idx + 1)")
                            .font(.system(size: 22, weight: .black, design: .rounded))
                            .foregroundStyle(idx == 0 ? accentColor : .white.opacity(0.65))
                            .frame(width: 28, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artist.artist)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("\(artist.playCount) plays")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topSongSlide: some View {
        let top = yearSummary.summary.topTracks.first
        return VStack(alignment: .leading, spacing: 18) {
            Text("YOUR #1 SONG")
                .font(.system(size: 13, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.68))

            SongArtworkView(
                remoteURL: top?.thumbnailURL ?? yearSummary.leadArtworkURL,
                size: 184,
                cornerRadius: 18
            )
            .shadow(color: .black.opacity(0.45), radius: 22, y: 10)

            Text(top?.title ?? "—")
                .font(.system(size: 32, weight: .black))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let top {
                Text("\(top.artist) · \(top.playCount) plays")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topSongsSlide: some View {
        let items = Array(yearSummary.summary.topTracks.prefix(5))
        return VStack(alignment: .leading, spacing: 16) {
            Text("TOP SONGS")
                .font(.system(size: 13, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.68))

            VStack(spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.element.videoId) { idx, track in
                    HStack(spacing: 12) {
                        Text("\(idx + 1)")
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .foregroundStyle(idx == 0 ? accentColor : .white.opacity(0.65))
                            .frame(width: 22, alignment: .leading)

                        SongArtworkView(remoteURL: track.thumbnailURL, size: 42, cornerRadius: 8)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("\(track.playCount)×")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var monthsSlide: some View {
        let items = Array(yearSummary.monthTops.prefix(6))
        return VStack(alignment: .leading, spacing: 16) {
            Text("MONTH BY MONTH")
                .font(.system(size: 13, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(.white.opacity(0.68))

            VStack(spacing: 10) {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        Text(shortMonthName(item.monthNumber))
                            .font(.system(size: 14, weight: .black))
                            .foregroundStyle(.white)
                            .frame(width: 40, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.topTrack.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(item.topTrack.artist)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("\(item.topTrack.playCount)")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summarySlide: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                SongArtworkView(remoteURL: yearSummary.leadArtworkURL, size: 72, cornerRadius: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ReplayYearRule.pillLabel(for: yearSummary.year))
                        .font(.system(size: 20, weight: .black))
                        .foregroundStyle(.white)
                    Text("\(formattedNumber(yearSummary.summary.totalMinutes)) minutes · \(formattedNumber(yearSummary.summary.totalPlays)) plays")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            Divider().overlay(Color.white.opacity(0.16))

            if let topArtist = yearSummary.summary.topArtists.first {
                summaryRow(label: "TOP ARTIST", value: topArtist.artist)
            }
            if let topSong = yearSummary.summary.topTracks.first {
                summaryRow(label: "TOP SONG", value: "\(topSong.title) — \(topSong.artist)")
            }

            HStack(spacing: 12) {
                statChip(value: formattedNumber(yearSummary.uniqueTrackCount), label: "Unique Songs")
                statChip(value: formattedNumber(yearSummary.uniqueArtistCount), label: "Artists")
            }

            ShareLink(item: shareText) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up")
                    Text("Share Replay")
                        .font(.system(size: 16, weight: .bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Capsule().fill(Color.white))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(22)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.10))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
                )
        )
    }

    private func summaryRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(.white.opacity(0.60))
            Text(value)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
    }

    private func statChip(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 20, weight: .black, design: .rounded))
                .foregroundStyle(.white)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.68))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.10))
        )
    }

    private func bottomHints(slideCount: Int, activeIndex: Int) -> some View {
        HStack {
            if activeIndex > 0 {
                Button {
                    stepBackward()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 36, height: 36)
            }

            Spacer()

            Text("\(activeIndex + 1) / \(slideCount)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.60))

            Spacer()

            Button {
                if activeIndex + 1 < slideCount {
                    stepForward(total: slideCount)
                } else {
                    onDismiss()
                }
            } label: {
                Image(systemName: activeIndex + 1 < slideCount ? "chevron.right" : "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
        }
    }

    private func stepBackward() {
        if currentIndex > 0 {
            currentIndex -= 1
            slideProgress = 0
        } else {
            slideProgress = 0
        }
    }

    private func stepForward(total: Int) {
        if currentIndex + 1 < total {
            currentIndex += 1
            slideProgress = 0
        } else {
            onDismiss()
        }
    }

    @MainActor
    private func advanceSlideTimer(total: Int) async {
        slideProgress = 0
        guard total > 1 else {
            slideProgress = 1
            return
        }
        let stepIntervalMs: Double = 50
        let slideDurationMs: Double = 6500
        let increment = stepIntervalMs / slideDurationMs

        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(Int(stepIntervalMs)))
            guard !Task.isCancelled else { break }
            if isPaused || isStoryDragAlive || pullDismissOffsetY > 0 { continue }
            slideProgress += increment
            if slideProgress >= 1.0 {
                if currentIndex + 1 < total {
                    currentIndex += 1
                } else {
                    slideProgress = 1.0
                }
                break
            }
        }
    }

    @MainActor
    private func loadAccentColor() async {
        guard let url = yearSummary.leadArtworkURL,
              let cgImage = await ArtworkCache.shared.thumbnail(
                forAudioURL: nil,
                remoteURL: url,
                maxPixelSize: 64
              ),
              let extracted = ReplayYearButton.extractRichPillColor(from: cgImage) else {
            accentColor = ReplayYearButton.fallbackColor
            return
        }
        accentColor = extracted
    }

    private func shortMonthName(_ month: Int) -> String {
        let symbols = Calendar.current.shortMonthSymbols
        guard (1...symbols.count).contains(month) else { return "\(month)" }
        return symbols[month - 1].uppercased()
    }

    private func formattedNumber(_ value: Int) -> String {
        value.formatted(.number)
    }
}
