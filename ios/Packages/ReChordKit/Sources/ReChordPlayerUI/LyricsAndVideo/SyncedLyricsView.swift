// ReChordUI — 120Hz ProMotion Synced Lyrics view with syllable sweep, duets, Apple Translation & Share Cards.
// Monochrome ReChord chrome (zero purple accents).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

#if canImport(Translation)
import Translation
#endif

/// Unified pulsing 3-dot cue for lyrics loading and instrumental interludes across all Now Playing skins.
/// Honors `reduceAnimation`, system Reduce Motion, RTL layout direction, and VoiceOver.
public struct AnimatedLyricsDots: View {
    public let dotSize: CGFloat
    public let spacing: CGFloat
    public let tint: Color
    public let reduceAnimation: Bool
    public let accessibilityLabelText: String

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public init(
        dotSize: CGFloat = 8,
        spacing: CGFloat = 7,
        tint: Color = .white,
        reduceAnimation: Bool = false,
        accessibilityLabelText: String = "Loading lyrics"
    ) {
        self.dotSize = dotSize
        self.spacing = spacing
        self.tint = tint
        self.reduceAnimation = reduceAnimation
        self.accessibilityLabelText = accessibilityLabelText
    }

    private var staticMode: Bool {
        reduceAnimation || systemReduceMotion
    }

    public var body: some View {
        Group {
            if staticMode {
                dotsRow(phase: 0, animated: false)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: scenePhase != .active)) { context in
                    let phase = context.date.timeIntervalSinceReferenceDate * 3.2
                    dotsRow(phase: phase, animated: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
    }

    private func dotsRow(phase: Double, animated: Bool) -> some View {
        HStack(spacing: spacing) {
            ForEach(0..<3, id: \.self) { index in
                let wave = animated ? 0.5 + 0.5 * sin(phase - Double(index) * 0.95) : 0.65
                let scale = animated ? (0.76 + 0.28 * wave) : 1.0
                let opacity = animated ? (0.32 + 0.63 * wave) : 0.72
                Circle()
                    .fill(tint.opacity(opacity))
                    .frame(width: dotSize, height: dotSize)
                    .scaleEffect(scale)
            }
        }
    }
}

/// Full-stage synced lyrics view with isolated `PlaybackClock` tracking for zero-drop 120Hz scrolling.
public struct SyncedLyricsView: View {
    public let player: ReChordPlayerEngine
    public let store: LyricsStore
    public let accentColor: Color

    @Environment(\.rechordSystemColorScheme) private var systemColorScheme
    @State private var showOffsetControls = false
    @State private var showShareSheet = false
    @State private var userScrollCooldownUntil: Date = .distantPast

    public init(player: ReChordPlayerEngine, store: LyricsStore, accentColor: Color = .white) {
        self.player = player
        self.store = store
        self.accentColor = accentColor
    }

    public var body: some View {
        VStack(spacing: 10) {
            lyricsHeaderBar

            Group {
                if store.isLoading {
                    AnimatedLyricsDots(
                        dotSize: 9,
                        spacing: 8,
                        tint: accentColor,
                        reduceAnimation: player.settings.reduceAnimation || player.settings.highPerformanceMode
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let result = store.result, !result.lines.isEmpty {
                    let resolved = store.resolvedMultiLines(swapped: player.settings.swapTranslatedLyrics)
                    IsolatedSyncedLyricsScroller(
                        player: player,
                        result: result,
                        primaryLines: resolved.primary,
                        subTracks: resolved.subTracks,
                        offsetMs: store.offsetMs,
                        style: player.settings.lyricsStyle,
                        accentColor: accentColor,
                        blurUnfocused: player.settings.blurUnfocusedLyrics,
                        reduceAnimation: player.settings.reduceAnimation || player.settings.highPerformanceMode,
                        userScrollCooldownUntil: $userScrollCooldownUntil
                    )
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "quote.bubble")
                            .font(.largeTitle)
                            .foregroundStyle(accentColor.opacity(0.55))
                        Text("No Lyrics Found")
                            .font(.headline)
                            .foregroundStyle(accentColor)
                        Text("Try switching providers or check your connection.")
                            .font(.caption)
                            .foregroundStyle(accentColor.opacity(0.60))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if showOffsetControls {
                offsetAdjustmentBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: showOffsetControls)
        .sheet(isPresented: $showShareSheet) {
            if let song = player.currentSong, store.result != nil {
                let shareLines = store.resolvedMultiLines(swapped: player.settings.swapTranslatedLyrics).primary
                LyricsShareCardSheet(song: song, lines: shareLines)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .preferredColorScheme(
                        player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme)
                    )
            }
        }
    }

    private var lyricsHeaderBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(LyricsProviderKind.allCases) { provider in
                    Button {
                        store.selectProvider(provider, for: player.currentSong)
                    } label: {
                        Label(
                            provider.displayName,
                            systemImage: store.preferredProvider == provider ? "checkmark" : "waveform"
                        )
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.result?.isWordSynced == true ? "sparkles" : "text.quote")
                        .font(.caption2)
                    Text(store.result?.provider.displayName ?? store.preferredProvider.displayName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.plain)

            Menu {
                ForEach(LyricsStyle.allCases) { style in
                    Button {
                        player.settings.lyricsStyle = style
                    } label: {
                        Label(
                            style.displayName,
                            systemImage: player.settings.lyricsStyle == style ? "checkmark" : "textformat"
                        )
                    }
                }
            } label: {
                Text(player.settings.lyricsStyle.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            LyricsRomanizationButton(store: store, hapticEnabled: player.settings.hapticFeedback)

            #if canImport(Translation)
            LyricsTranslationButton(store: store)
            #endif

            Button {
                showOffsetControls.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                        .font(.caption2)
                    if store.offsetMs != 0 {
                        let compactOffset: String = {
                            if abs(store.offsetMs) >= 1_000 || store.offsetMs % 100 == 0 {
                                return String(format: "%+.1fs", Double(store.offsetMs) / 1_000.0)
                            }
                            return "\(store.offsetMs > 0 ? "+" : "")\(store.offsetMs)ms"
                        }()
                        Text(compactOffset)
                            .font(.caption2.monospacedDigit())
                            .lineLimit(1)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(showOffsetControls ? .black : .white)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(showOffsetControls ? Color.white : Color.white.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.plain)

            Button {
                showShareSheet = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 28)
                    .background(Color.white.opacity(0.13), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.result == nil)
        }
    }

    private var offsetAdjustmentBar: some View {
        HStack(spacing: 8) {
            offsetChip("-250ms") { store.nudgeOffset(by: -250) }
            offsetChip("-50ms") { store.nudgeOffset(by: -50) }
            Button {
                store.resetOffset()
            } label: {
                Text("\(store.offsetMs >= 0 ? "+" : "")\(store.offsetMs) ms")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
            offsetChip("+50ms") { store.nudgeOffset(by: 50) }
            offsetChip("+250ms") { store.nudgeOffset(by: 250) }
        }
    }

    private func offsetChip(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Isolated 120Hz Scroller & Word/Syllable Renderer

private struct IsolatedSyncedLyricsScroller: View {
    let player: ReChordPlayerEngine
    let result: LyricsResult
    let primaryLines: [LyricLine]
    let subTracks: [LyricsSubTrack]
    let offsetMs: Int64
    let style: LyricsStyle
    let accentColor: Color
    let blurUnfocused: Bool
    let reduceAnimation: Bool
    @Binding var userScrollCooldownUntil: Date

    @State private var lastScrolledIndex: Int?

    private func deduplicatedSubLines(for line: LyricLine, at index: Int) -> [(text: String, alpha: Double)] {
        guard !subTracks.isEmpty else { return [] }
        var out: [(text: String, alpha: Double)] = []
        out.reserveCapacity(subTracks.count)
        for track in subTracks {
            guard index < track.lines.count else { continue }
            let candidate = track.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { continue }
            guard LyricsLineResolver.textDiffers(candidate, line.text) else { continue }
            guard !out.contains(where: { !LyricsLineResolver.textDiffers(candidate, $0.text) }) else { continue }
            out.append((candidate, track.alpha))
        }
        return out
    }

    var body: some View {
        let positionMs = ReChordSafeMath.safeRoundedInt64(player.clock.currentTime * 1_000.0, min: 0, max: 86_400_000 * 7)
        let activeIdx = result.activeLineIndex(at: positionMs, offsetMs: offsetMs)

        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: style == .plain ? 12 : 20) {
                    Color.clear.frame(height: 36)

                    ForEach(Array(primaryLines.enumerated()), id: \.element.id) { index, line in
                        let isActive = activeIdx == line.id
                        let isPast = (activeIdx ?? -1) > line.id
                        let subEntries = deduplicatedSubLines(for: line, at: index)

                        LyricLineRow(
                            line: line,
                            isActive: isActive,
                            isPast: isPast,
                            adjustedPositionMs: positionMs + offsetMs,
                            style: style,
                            accentColor: accentColor,
                            blurUnfocused: blurUnfocused,
                            subEntries: subEntries,
                            reduceAnimation: reduceAnimation
                        ) {
                            player.seek(to: Double(max(0, line.timeMs - offsetMs)) / 1_000.0)
                        }
                        .id(line.id)
                    }

                    Color.clear.frame(height: 120)
                }
                .padding(.horizontal, 4)
            }
            .simultaneousGesture(
                DragGesture().onChanged { _ in
                    userScrollCooldownUntil = Date().addingTimeInterval(3.5)
                }
            )
            .onChange(of: activeIdx) { _, newIdx in
                guard let newIdx, newIdx != lastScrolledIndex else { return }
                lastScrolledIndex = newIdx
                guard Date() >= userScrollCooldownUntil else { return }
                if reduceAnimation {
                    proxy.scrollTo(newIdx, anchor: .center)
                } else {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }
            }
        }
    }
}

private struct LyricLineRow: View {
    let line: LyricLine
    let isActive: Bool
    let isPast: Bool
    let adjustedPositionMs: Int64
    let style: LyricsStyle
    let accentColor: Color
    let blurUnfocused: Bool
    let subEntries: [(text: String, alpha: Double)]
    let reduceAnimation: Bool
    let onTap: () -> Void

    var body: some View {
        let isTrailing = line.alignment == .end
        let horizontalAlignment: HorizontalAlignment = isTrailing ? .trailing : .leading
        let frameAlignment: Alignment = isTrailing ? .trailing : .leading
        let blurRadius: CGFloat = (blurUnfocused && !isActive && !reduceAnimation)
            ? (style == .plain ? 0.8 : 1.5)
            : 0

        Button(action: onTap) {
            VStack(alignment: horizontalAlignment, spacing: 4) {
                if line.isGap {
                    if isActive {
                        InstrumentalPulseDots(
                            positionMs: adjustedPositionMs,
                            startMs: line.timeMs,
                            endMs: line.endMs,
                            accentColor: accentColor
                        )
                    } else {
                        EmptyView()
                    }
                } else {
                    mainLineText
                        .multilineTextAlignment(isTrailing ? .trailing : .leading)

                    if let bg = line.background {
                        Text(bg.text)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accentColor.opacity(isActive ? 0.72 : 0.32))
                            .multilineTextAlignment(isTrailing ? .trailing : .leading)
                    }

                    ForEach(Array(subEntries.enumerated()), id: \.offset) { _, sub in
                        Text(sub.text)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accentColor.opacity(isActive ? max(0.68, sub.alpha) : sub.alpha * 0.62))
                            .multilineTextAlignment(isTrailing ? .trailing : .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: frameAlignment)
            .padding(.vertical, 2)
            .scaleEffect(lineScale, anchor: isTrailing ? .trailing : .leading)
            .offset(y: lineLiftOffset)
            .opacity(lineOpacity)
            .blur(radius: blurRadius)
            .animation(reduceAnimation ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: isActive)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var mainLineText: some View {
        if isActive && line.isWordSynced && style != .plain {
            wordSyncedAttributedText
                .font(.title2.weight(.bold))
        } else {
            Text(line.text)
                .font(style == .plain ? .body.weight(isActive ? .bold : .regular) : .title2.weight(.bold))
                .foregroundStyle(accentColor)
        }
    }

    private var wordSyncedAttributedText: Text {
        var composed = AttributedString()
        for (idx, word) in line.words.enumerated() {
            let frac = word.progress(at: adjustedPositionMs)
            let sungCount = Int((frac * Double(word.text.count)).rounded(.down))
            let chars = Array(word.text)

            if sungCount > 0 {
                var lit = AttributedString(String(chars.prefix(sungCount)))
                lit.foregroundColor = accentColor
                composed.append(lit)
            }
            if sungCount < chars.count {
                let isMidWord = frac > 0 && frac < 1
                var rest = AttributedString(String(chars.dropFirst(sungCount)))
                rest.foregroundColor = accentColor.opacity(isMidWord ? 0.65 : 0.38)
                composed.append(rest)
            }
            if idx + 1 < line.words.count {
                var space = AttributedString(" ")
                space.foregroundColor = accentColor.opacity(frac >= 1 ? 1.0 : 0.38)
                composed.append(space)
            }
        }
        return Text(composed)
    }

    private var lineScale: CGFloat {
        guard !reduceAnimation else { return 1.0 }
        switch style {
        case .plain: return 1.0
        case .default: return isActive ? 1.03 : 0.96
        case .motion, .wave: return isActive ? 1.05 : 0.94
        case .lift: return isActive ? 1.06 : 0.93
        }
    }

    private var lineLiftOffset: CGFloat {
        guard !reduceAnimation else { return 0 }
        switch style {
        case .lift, .wave: return isActive ? -3 : 0
        default: return 0
        }
    }

    private var lineOpacity: Double {
        if isActive { return 1.0 }
        if isPast { return style == .plain ? 0.45 : 0.32 }
        return style == .plain ? 0.55 : 0.42
    }
}

private struct InstrumentalPulseDots: View {
    let positionMs: Int64
    let startMs: Int64
    let endMs: Int64
    let accentColor: Color

    var body: some View {
        let total = max(1, Double(endMs - startMs))
        let progress = min(1, max(0, Double(positionMs - startMs) / total))
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { idx in
                let threshold = Double(idx + 1) / 3.0
                let lit = progress >= threshold - 0.25
                Circle()
                    .fill(accentColor.opacity(lit ? 0.95 : 0.28))
                    .frame(width: lit ? 10 : 8, height: lit ? 10 : 8)
            }
        }
        .padding(.vertical, 8)
    }
}

// MARK: - Lyrics Share Card Generator (Monochrome ReChord Palette)

public struct LyricsShareCardSheet: View {
    public let song: Song
    public let lines: [LyricLine]

    @Environment(\.dismiss) private var dismiss
    @State private var selectedIds: Set<Int> = []
    @State private var accentIndex: Int = 0
    @State private var exportedImage: Image?
    @State private var exportedURL: URL?

    private static let themes: [[Color]] = [
        [Color(white: 0.14), Color(white: 0.05)],
        [Color(red: 0.28, green: 0.08, blue: 0.12), Color(red: 0.08, green: 0.04, blue: 0.05)],
        [Color(red: 0.07, green: 0.20, blue: 0.18), Color(red: 0.03, green: 0.07, blue: 0.07)],
        [Color(red: 0.24, green: 0.17, blue: 0.07), Color(red: 0.07, green: 0.05, blue: 0.03)],
    ]

    public init(song: Song, lines: [LyricLine]) {
        self.song = song
        self.lines = lines.filter { !$0.isGap }
    }

    private var selectedLines: [LyricLine] {
        let chosen = lines.filter { selectedIds.contains($0.id) }
        return chosen.isEmpty ? Array(lines.prefix(2)) : chosen
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                cardPreview
                    .padding(.horizontal, 20)

                HStack(spacing: 12) {
                    ForEach(Self.themes.indices, id: \.self) { idx in
                        Button {
                            accentIndex = idx
                            renderExport()
                        } label: {
                            Circle()
                                .fill(LinearGradient(colors: Self.themes[idx], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 28, height: 28)
                                .overlay(
                                    Circle()
                                        .stroke(.white, lineWidth: accentIndex == idx ? 2.5 : 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if let exportedURL {
                        ShareLink(item: exportedURL) {
                            Label("Share Card", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))
                        .frame(maxWidth: 150)
                    }
                }
                .padding(.horizontal, 20)

                List(lines) { line in
                    let isSelected = selectedIds.contains(line.id)
                    Button {
                        if isSelected {
                            selectedIds.remove(line.id)
                        } else if selectedIds.count < 4 {
                            selectedIds.insert(line.id)
                        }
                        renderExport()
                    } label: {
                        HStack {
                            Text(line.text)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Share Lyrics Card")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if selectedIds.isEmpty {
                    selectedIds = Set(lines.prefix(2).map(\.id))
                }
                renderExport()
            }
        }
    }

    private var cardPreview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SongArtworkView(song: song, size: 42, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(selectedLines) { line in
                    Text(line.text)
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Text("RECHORD")
                    .font(.caption2.weight(.black).monospaced())
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if let badge = song.technicalBadgeText {
                    Text(badge)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: Self.themes[accentIndex],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 0.75)
        )
    }

    private func renderExport() {
        #if os(iOS)
        let renderer = ImageRenderer(content: cardPreview.frame(width: 380).padding(16).background(.black))
        renderer.scale = 3.0
        if let uiImage = renderer.uiImage, let png = uiImage.pngData() {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-lyrics-card.png")
            try? png.write(to: url, options: .atomic)
            exportedURL = url
            exportedImage = Image(uiImage: uiImage)
        }
        #endif
    }
}

private struct LyricsRomanizationButton: View {
    let store: LyricsStore
    let hapticEnabled: Bool

    private var isLoading: Bool {
        store.romanizationState == .loading
    }

    private var isActive: Bool {
        store.showingRomanization || isLoading
    }

    private var isUnavailable: Bool {
        store.result == nil || store.romanizationState == .alreadyRomanized
    }

    var body: some View {
        Button {
            ReChordHaptics.tap(enabled: hapticEnabled)
            store.toggleRomanization()
        } label: {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.black)
                } else {
                    Text("Aa")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isActive ? .black : .white.opacity(isUnavailable ? 0.42 : 1.0))
                }
            }
            .frame(width: 32, height: 28)
            .background(isActive ? Color.white : Color.white.opacity(0.13), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.result == nil || isLoading)
        .accessibilityLabel(
            store.showingRomanization
                ? ReChordL10n.string("show_original_lyrics", fallback: "Show original lyrics")
                : ReChordL10n.string("romanize_lyrics", fallback: "Romanize lyrics")
        )
    }
}

#if canImport(Translation)
private struct LyricsTranslationButton: View {
    let store: LyricsStore
    @State private var translationConfig: TranslationSession.Configuration?

    var body: some View {
        Button {
            if store.showTranslation {
                store.showTranslation = false
            } else if !store.translatedLines.isEmpty {
                store.showTranslation = true
            } else if translationConfig == nil {
                translationConfig = TranslationSession.Configuration(
                    source: nil,
                    target: Locale.current.language
                )
            } else {
                translationConfig?.invalidate()
            }
        } label: {
            Image(systemName: "translate")
                .font(.caption.weight(.semibold))
                .foregroundStyle(store.showTranslation ? .black : .white)
                .frame(width: 30, height: 28)
                .background(store.showTranslation ? Color.white : Color.white.opacity(0.13), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.result == nil)
        .translationTask(translationConfig) { session in
            guard let result = store.result else { return }
            let expectedSongId = store.currentSongId
            let expectedLines = result.lines
            let items = expectedLines.filter { !$0.isGap }.map { ($0.id, $0.text) }
            guard !items.isEmpty else { return }
            let box = UncheckedTranslationBox(session: session)
            do {
                let mapped = try await Self.translateBatch(box: box, items: items)
                guard !Task.isCancelled,
                      store.currentSongId == expectedSongId,
                      store.result?.lines == expectedLines
                else { return }
                store.applyTranslatedLines(mapped)
            } catch {
                guard !Task.isCancelled,
                      store.currentSongId == expectedSongId,
                      store.result?.lines == expectedLines
                else { return }
                store.showTranslation = false
            }
        }
    }

    private struct UncheckedTranslationBox: @unchecked Sendable {
        let session: TranslationSession
    }

    private nonisolated static func translateBatch(
        box: UncheckedTranslationBox,
        items: [(Int, String)]
    ) async throws -> [Int: String] {
        let requests = items.map { id, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: String(id))
        }
        let responses = try await box.session.translations(from: requests)
        var mapped: [Int: String] = [:]
        for resp in responses {
            if let idStr = resp.clientIdentifier, let id = Int(idStr) {
                mapped[id] = resp.targetText
            }
        }
        return mapped
    }
}
#endif
