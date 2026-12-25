// ReChordCoreTests — Priority 2 unit tests for LandscapeChromeLayoutMath and AlphabetIndexModel.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("Priority 2 Responsive Landscape Chrome & A–Z Quick-Jump Math")
struct Priority2ResponsiveChromeTests {

    // MARK: - LandscapeChromeLayoutMath

    @Test("Side-by-side landscape bar activates only in compact-height landscape >= 500 pt")
    func sideBySideActivationRules() {
        // iPhone 16 Pro landscape (874 x 402, compact vertical) -> enabled
        #expect(LandscapeChromeLayoutMath.shouldUseSideBySideBar(
            viewportWidth: 874, viewportHeight: 402, isCompactVertical: true
        ))
        // Portrait iPhone -> disabled
        #expect(!LandscapeChromeLayoutMath.shouldUseSideBySideBar(
            viewportWidth: 402, viewportHeight: 874, isCompactVertical: false
        ))
        // iPad regular height landscape -> disabled (uses sidebarAdaptable)
        #expect(!LandscapeChromeLayoutMath.shouldUseSideBySideBar(
            viewportWidth: 1180, viewportHeight: 820, isCompactVertical: false
        ))
        // Too narrow even if compact -> disabled
        #expect(!LandscapeChromeLayoutMath.shouldUseSideBySideBar(
            viewportWidth: 480, viewportHeight: 320, isCompactVertical: true
        ))
        // Non-finite inputs -> fail closed
        #expect(!LandscapeChromeLayoutMath.shouldUseSideBySideBar(
            viewportWidth: .nan, viewportHeight: 400, isCompactVertical: true
        ))
    }

    @Test("Combined landscape bottom bar width caps at 880 pt and respects safe areas")
    func combinedContainerWidthBounds() {
        // Ultra-wide viewport caps strictly at 880 pt (Android 880.dp parity)
        let wide = LandscapeChromeLayoutMath.combinedContainerWidth(
            viewportWidth: 1400, leadingSafeArea: 0, trailingSafeArea: 0
        )
        #expect(wide == 880.0)

        // iPhone 16 Pro landscape (874 pt with 59 pt left/right safe areas)
        // safeMargins = 59 + 59 + 24 = 142 > 96 -> available = 874 - 142 = 732
        let iphone = LandscapeChromeLayoutMath.combinedContainerWidth(
            viewportWidth: 874, leadingSafeArea: 59, trailingSafeArea: 59
        )
        #expect(iphone == 732.0)

        // Smaller safe areas use Android 96 pt default margin budget
        let medium = LandscapeChromeLayoutMath.combinedContainerWidth(
            viewportWidth: 800, leadingSafeArea: 16, trailingSafeArea: 16
        )
        #expect(medium == 704.0)
    }

    @Test("Side-by-side pill widths sum cleanly inside containerWidth without overflow")
    func pillWidthsGeometry() {
        let container = 732.0
        let fourTabs = LandscapeChromeLayoutMath.pillWidths(
            containerWidth: container, tabCount: 4, hasMiniPlayer: true
        )
        #expect(fourTabs.tabBarWidth >= 220.0)
        #expect(fourTabs.miniPlayerWidth >= 180.0)
        #expect(abs((fourTabs.tabBarWidth + fourTabs.miniPlayerWidth + LandscapeChromeLayoutMath.interPillSpacing) - container) < 0.01)

        // Local Only (3 tabs) gives proportionally more room to MiniPlayer than 4 tabs
        let threeTabs = LandscapeChromeLayoutMath.pillWidths(
            containerWidth: container, tabCount: 3, hasMiniPlayer: true
        )
        #expect(threeTabs.tabBarWidth < fourTabs.tabBarWidth)
        #expect(threeTabs.miniPlayerWidth > fourTabs.miniPlayerWidth)

        // Without MiniPlayer
        let tabsOnly = LandscapeChromeLayoutMath.pillWidths(
            containerWidth: container, tabCount: 4, hasMiniPlayer: false
        )
        #expect(tabsOnly.miniPlayerWidth == 0)
        #expect(tabsOnly.tabBarWidth <= container)
    }

    // MARK: - AlphabetIndexModel

    @Test("AlphabetIndexModel hides rail below 20 items and on single-letter lists")
    func alphabetIndexMinimumThresholds() {
        let nineteen = (0..<19).map { "Track \(Character(UnicodeScalar(65 + ($0 % 10))!))" }
        #expect(AlphabetIndexModel.build(from: nineteen, ignoreArticles: true).isEmpty)

        let twentySameLetter = (0..<25).map { "Alpha \($0)" }
        #expect(AlphabetIndexModel.build(from: twentySameLetter, ignoreArticles: true).isEmpty)
    }

    @Test("AlphabetIndexModel folds articles, diacritics, and non-Latin initials accurately")
    func alphabetIndexBucketingAndOrder() {
        #expect(AlphabetIndexModel.bucketLetter(for: "The Beatles", ignoreArticles: true) == "B")
        #expect(AlphabetIndexModel.bucketLetter(for: "The Beatles", ignoreArticles: false) == "T")
        #expect(AlphabetIndexModel.bucketLetter(for: "A Tribe Called Quest", ignoreArticles: true) == "T")
        #expect(AlphabetIndexModel.bucketLetter(for: "An Awesome Wave", ignoreArticles: true) == "A")
        #expect(AlphabetIndexModel.bucketLetter(for: "Édith Piaf", ignoreArticles: true) == "E")
        #expect(AlphabetIndexModel.bucketLetter(for: "24K Magic", ignoreArticles: true) == "#")
        #expect(AlphabetIndexModel.bucketLetter(for: "宇多田ヒカル", ignoreArticles: true) == "#")

        var labels = [
            "1979",
            "A Beautiful Mind",
            "The Beatles",
            "Édith Piaf",
            "Miles Davis",
            "Zebra",
        ]
        while labels.count < 22 {
            labels.append("Zebra \(labels.count)")
        }
        let model = AlphabetIndexModel.build(from: labels, ignoreArticles: true)
        #expect(!model.isEmpty)
        #expect(model.letters == ["#", "B", "E", "M", "Z"])
        #expect(model.letterToIndex["#"] == 0)
        #expect(model.letterToIndex["B"] == 1)
        #expect(model.letterToIndex["E"] == 3)
        #expect(model.letterToIndex["M"] == 4)
        #expect(model.letterToIndex["Z"] == 5)
    }

    @Test("AlphabetIndexModel supportsQuickJump matches alphabetical sort fields only")
    func alphabetIndexSortFieldSupport() {
        #expect(AlphabetIndexModel.supportsQuickJump(for: .title))
        #expect(AlphabetIndexModel.supportsQuickJump(for: .artist))
        #expect(AlphabetIndexModel.supportsQuickJump(for: .album))
        #expect(!AlphabetIndexModel.supportsQuickJump(for: .duration))
        #expect(!AlphabetIndexModel.supportsQuickJump(for: .dateAdded))
    }
}
