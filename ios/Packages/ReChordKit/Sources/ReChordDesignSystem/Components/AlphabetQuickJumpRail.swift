// ReChordUI — Untinted 32 pt A–Z quick-jump rail for long alphabetical lists.
// Matches Android ReChord's monochrome index scrubber: untinted letters, tap + vertical scrub drag,
// floating monochrome letter loupe during drag, RTL-aware placement, and VoiceOver adjustable support.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordSkinMath
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Untinted 32 pt A–Z quick-jump rail attached to the trailing edge of long alphabetical lists.
public struct AlphabetQuickJumpRail: View {
    public let model: AlphabetIndexModel
    public let colors: ReChordColors
    public let hapticsEnabled: Bool
    public let onJumpToSection: (AlphabetIndexSection) -> Void

    @State private var activeLetter: String?
    @State private var isScrubbing = false

    public init(
        model: AlphabetIndexModel,
        colors: ReChordColors,
        hapticsEnabled: Bool = true,
        onJumpToSection: @escaping (AlphabetIndexSection) -> Void
    ) {
        self.model = model
        self.colors = colors
        self.hapticsEnabled = hapticsEnabled
        self.onJumpToSection = onJumpToSection
    }

    public var body: some View {
        if !model.isEmpty {
            HStack(spacing: 8) {
                if isScrubbing, let activeLetter {
                    Text(activeLetter)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(colors.onPrimary)
                        .frame(width: 44, height: 44)
                        .background(colors.primary, in: Circle())
                        .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        .allowsHitTesting(false)
                }

                GeometryReader { geo in
                    let sections = model.sections
                    let availableHeight = max(1, geo.size.height)
                    let maxVisibleRows = max(2, Int(floor(availableHeight / 10.5)))
                    let displayedSections = sampledSections(from: sections, maxCount: maxVisibleRows)
                    let displayCount = max(1, displayedSections.count)
                    let rowHeight = min(18.0, availableHeight / CGFloat(displayCount))
                    let stackHeight = min(availableHeight, rowHeight * CGFloat(displayCount))
                    let topOrigin = max(0, (availableHeight - stackHeight) / 2.0)

                    VStack(spacing: 0) {
                        ForEach(displayedSections) { section in
                            let isActive = activeLetter == section.letter && isScrubbing
                            Text(section.letter)
                                .font(.system(size: isActive ? 11.5 : (rowHeight < 12 ? 9 : 10), weight: isActive ? .bold : .semibold))
                                .foregroundStyle(isActive ? colors.onBackground : colors.onSurfaceVariant)
                                .frame(width: 32, height: rowHeight)
                        }
                    }
                    .frame(width: 32, height: stackHeight)
                    .position(x: 16, y: topOrigin + stackHeight / 2.0)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let relativeY = value.location.y - topOrigin
                                let fraction = min(1.0, max(0.0, relativeY / max(1, stackHeight)))
                                let clampedIdx = min(
                                    sections.count - 1,
                                    max(0, Int(floor(fraction * CGFloat(sections.count))))
                                )
                                let section = sections[clampedIdx]
                                isScrubbing = true
                                if activeLetter != section.letter {
                                    activeLetter = section.letter
                                    triggerSelectionHaptic()
                                    onJumpToSection(section)
                                }
                            }
                            .onEnded { _ in
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isScrubbing = false
                                }
                                activeLetter = nil
                            }
                    )
                }
                .frame(width: 32)
            }
            .padding(.vertical, 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Alphabet quick jump")
            .accessibilityValue(activeLetter ?? model.sections.first?.letter ?? "")
            .accessibilityAdjustableAction { direction in
                let sections = model.sections
                guard !sections.isEmpty else { return }
                let currentIdx = activeLetter.flatMap { letter in
                    sections.firstIndex(where: { $0.letter == letter })
                } ?? 0
                let nextIdx: Int
                switch direction {
                case .increment:
                    nextIdx = min(sections.count - 1, currentIdx + 1)
                case .decrement:
                    nextIdx = max(0, currentIdx - 1)
                @unknown default:
                    return
                }
                let section = sections[nextIdx]
                activeLetter = section.letter
                onJumpToSection(section)
            }
        }
    }

    private func sampledSections(
        from sections: [AlphabetIndexSection],
        maxCount: Int
    ) -> [AlphabetIndexSection] {
        guard maxCount > 0, sections.count > maxCount else { return sections }
        if maxCount == 1 { return [sections[0]] }
        var result: [AlphabetIndexSection] = []
        result.reserveCapacity(maxCount)
        let lastIndex = sections.count - 1
        for slot in 0..<maxCount {
            let idx = Int((Double(slot) * Double(lastIndex) / Double(maxCount - 1)).rounded())
            let clamped = min(lastIndex, max(0, idx))
            if result.last?.id != sections[clamped].id {
                result.append(sections[clamped])
            }
        }
        return result
    }

    private func triggerSelectionHaptic() {
        guard hapticsEnabled else { return }
        #if os(iOS)
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
        #endif
    }
}
