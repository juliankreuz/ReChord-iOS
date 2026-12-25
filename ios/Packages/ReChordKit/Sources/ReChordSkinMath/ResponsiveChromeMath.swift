// ReChordCore — Pure layout math for landscape floating bottom chrome and A–Z quick-jump indexing.
// Zero UI / AVFoundation dependencies; 100% unit-testable.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Pure geometry math matching Android `AppChromeBars.kt` side-by-side landscape floating chrome.
public enum LandscapeChromeLayoutMath {
    /// Maximum combined width for side-by-side FloatingBottomBar + MiniPlayer in landscape (Android `880.dp` parity).
    public static let maxCombinedWidth: Double = 880.0
    /// Minimum horizontal outer margin budget when no larger safe-area inset is present (Android `96.dp` total = 48 pt/side).
    public static let defaultHorizontalMarginBudget: Double = 96.0
    /// Minimum gap between the tab pill and mini-player pill.
    public static let interPillSpacing: Double = 10.0

    /// Returns true when the viewport is compact-height landscape (e.g. iPhone in landscape)
    /// where stacking a bottom tab bar and mini-player vertically wastes too much height.
    public static func shouldUseSideBySideBar(
        viewportWidth: Double,
        viewportHeight: Double,
        isCompactVertical: Bool
    ) -> Bool {
        guard viewportWidth.isFinite, viewportHeight.isFinite else { return false }
        return isCompactVertical && viewportWidth > viewportHeight && viewportWidth >= 500.0
    }

    /// Computes the capped total container width for the side-by-side landscape bottom bar.
    public static func combinedContainerWidth(
        viewportWidth: Double,
        leadingSafeArea: Double,
        trailingSafeArea: Double
    ) -> Double {
        guard viewportWidth.isFinite, viewportWidth > 0 else { return 0 }
        let safeMargins = max(0, leadingSafeArea) + max(0, trailingSafeArea) + 24.0
        let effectiveMargin = max(defaultHorizontalMarginBudget, safeMargins)
        let available = max(320.0, viewportWidth - effectiveMargin)
        return min(maxCombinedWidth, available)
    }

    /// Computes width fractions for the tab bar pill vs. mini-player pill when both are shown side by side.
    public static func pillWidths(
        containerWidth: Double,
        tabCount: Int,
        hasMiniPlayer: Bool
    ) -> (tabBarWidth: Double, miniPlayerWidth: Double) {
        guard containerWidth.isFinite, containerWidth > 0 else { return (0, 0) }
        guard hasMiniPlayer else {
            let singleCap = min(containerWidth, Double(max(tabCount, 3)) * 116.0)
            return (singleCap, 0)
        }
        let usable = max(0, containerWidth - interPillSpacing)
        let tabFraction = tabCount <= 3 ? 0.44 : 0.50
        let minMini = min(180.0, usable * 0.44)
        let maxTab = max(0, usable - minMini)
        let tabWidth = min(max(usable * tabFraction, min(220.0, maxTab)), min(usable * 0.56, maxTab))
        let miniWidth = max(0, usable - tabWidth)
        return (tabWidth, miniWidth)
    }
}

/// Pure A–Z + `#` quick-jump index model for long alphabetical lists.
public struct AlphabetIndexSection: Sendable, Equatable, Hashable, Identifiable {
    public let letter: String
    public let firstItemIndex: Int

    public var id: String { letter }

    public init(letter: String, firstItemIndex: Int) {
        self.letter = letter
        self.firstItemIndex = firstItemIndex
    }
}

public struct AlphabetIndexModel: Sendable, Equatable {
    /// Minimum number of rows before showing the 32 pt quick-jump rail.
    public static let minimumItemCount = 20

    public let sections: [AlphabetIndexSection]
    public let letterToIndex: [String: Int]

    public var isEmpty: Bool { sections.isEmpty }
    public var letters: [String] { sections.map(\.letter) }

    public init(sections: [AlphabetIndexSection]) {
        self.sections = sections
        var map: [String: Int] = [:]
        for section in sections where map[section.letter] == nil {
            map[section.letter] = section.firstItemIndex
        }
        self.letterToIndex = map
    }

    /// Builds an A–Z + `#` index from already-sorted display strings, honoring `LocalIgnoreArticlesMode`
    /// identically to `LibrarySortEngine.sortKey(_:ignoreArticles:)`.
    public static func build(
        from labels: [String],
        ignoreArticles: LocalIgnoreArticlesMode,
        minimumCount: Int = minimumItemCount
    ) -> AlphabetIndexModel {
        guard labels.count >= minimumCount else {
            return AlphabetIndexModel(sections: [])
        }
        var seen: Set<String> = []
        var sections: [AlphabetIndexSection] = []
        sections.reserveCapacity(27)

        for (idx, raw) in labels.enumerated() {
            let letter = bucketLetter(for: raw, ignoreArticles: ignoreArticles)
            if seen.insert(letter).inserted {
                sections.append(AlphabetIndexSection(letter: letter, firstItemIndex: idx))
            }
        }
        // Only show the rail when items actually span multiple letters.
        guard sections.count >= 2 else {
            return AlphabetIndexModel(sections: [])
        }
        return AlphabetIndexModel(sections: sections)
    }

    /// Convenience overload taking a boolean (`true` = `.common`, `false` = `.none`).
    public static func build(
        from labels: [String],
        ignoreArticles: Bool,
        minimumCount: Int = minimumItemCount
    ) -> AlphabetIndexModel {
        build(
            from: labels,
            ignoreArticles: ignoreArticles ? .common : .none,
            minimumCount: minimumCount
        )
    }

    /// Returns the uppercase ASCII A–Z bucket for `raw`, or `#` for numbers/symbols/non-Latin initials.
    public static func bucketLetter(for raw: String, ignoreArticles: LocalIgnoreArticlesMode) -> String {
        let text = LibrarySortEngine.sortKey(raw, ignoreArticles: ignoreArticles)
        // Fold diacritics (e.g. "Édith" -> "E", "Über" -> "U") so accented Latin sorts into A–Z.
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard let firstScalar = folded.unicodeScalars.first(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return "#"
        }
        let upper = String(firstScalar).uppercased()
        if let ascii = upper.unicodeScalars.first?.value, ascii >= 65 && ascii <= 90 {
            return upper
        }
        return "#"
    }

    /// Convenience overload taking a boolean (`true` = `.common`, `false` = `.none`).
    public static func bucketLetter(for raw: String, ignoreArticles: Bool) -> String {
        bucketLetter(for: raw, ignoreArticles: ignoreArticles ? .common : .none)
    }

    /// Returns true if the given `LibrarySortField` represents an alphabetical sort suitable for an A–Z rail.
    public static func supportsQuickJump(for field: LibrarySortField) -> Bool {
        switch field {
        case .title, .artist, .album:
            return true
        case .dateAdded, .duration, .year, .trackCount:
            return false
        }
    }

    /// Extracts the sort key string from a `Song` corresponding to an alphabetical `LibrarySortField`.
    public static func label(for song: Song, field: LibrarySortField) -> String {
        switch field {
        case .artist:
            return song.artist
        case .album:
            return song.albumName ?? song.title
        default:
            return song.title
        }
    }
}
