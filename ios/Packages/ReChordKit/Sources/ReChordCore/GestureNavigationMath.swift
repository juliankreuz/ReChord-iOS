// ReChordCore — Pure math and gesture arbitration for app-wide Apple HIG gesture navigation.
// Covers leading-edge back swipes (RTL-aware), vertical pull-to-dismiss sheets/overlays/covers,
// floating panel swipe-away dismissal, and Replay Story horizontal/vertical drag arbitration.
// Zero UIKit/SwiftUI dependencies so every threshold and invariant is unit-tested in ReChordCoreTests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Latched drag axis for a leading-edge horizontal back gesture.
public enum EdgeBackSwipeAxis: Equatable, Sendable {
    case undecided
    case back
    case rejected
}

/// Latched drag axis for Replay Story full-screen gestures (horizontal slide step vs. pull-down dismiss).
public enum StoryDragAxis: Equatable, Sendable {
    case undecided
    case horizontalStep
    case verticalDismiss
    case rejected
}

/// Semantic horizontal step direction after normalizing for layout direction (LTR vs. RTL).
public enum StoryStepDirection: Equatable, Sendable {
    case next
    case previous
}

/// Latched drag axis for top-anchored floating overlays (Account Selector, Context Menu).
public enum FloatingCardDismissAxis: Equatable, Sendable {
    case undecided
    case dismissUp
    case dismissTrailing
    case rejected
}

/// Pure, deterministic Apple HIG gesture navigation thresholds and visual curves.
public enum GestureNavigationMath: Sendable {

    // MARK: - Leading-Edge Back Swipe (Inline Sub-Panes & Sub-Panels)

    /// Active edge hit zone width (pt) matching iOS system screen-edge pop ergonomics.
    public static let leadingEdgeWidth: Double = 36.0

    /// Minimum horizontal travel (pt) before committing a back-swipe latch.
    public static let edgeBackTouchSlop: Double = 10.0

    /// Required horizontal-to-vertical dominance ratio so vertical scrolling is never hijacked.
    public static let edgeBackHorizontalDominance: Double = 1.4

    /// Distance threshold (pt) to commit a leading-edge back swipe without high velocity.
    public static let edgeBackCommitDistance: Double = 68.0

    /// Velocity threshold (pt/s) to commit a leading-edge back flick once past `edgeBackMinFlickDistance`.
    public static let edgeBackCommitVelocity: Double = 420.0

    /// Minimum distance (pt) required before flick velocity can commit a back swipe.
    public static let edgeBackMinFlickDistance: Double = 22.0

    /// Returns `true` when `startX` lies within the leading edge strip of a container of width `containerWidth`.
    public static func isWithinLeadingEdge(
        startX: Double,
        containerWidth: Double,
        isRTL: Bool,
        edgeWidth: Double = leadingEdgeWidth
    ) -> Bool {
        guard startX.isFinite, containerWidth.isFinite, containerWidth > 0, edgeWidth > 0 else {
            return false
        }
        let clampedEdge = min(edgeWidth, containerWidth * 0.45)
        if isRTL {
            return startX >= (containerWidth - clampedEdge) && startX <= containerWidth + 8.0
        }
        return startX >= -8.0 && startX <= clampedEdge
    }

    /// Resolves whether a touch sequence beginning within the leading edge should latch as a back swipe.
    public static func resolveEdgeBackAxis(
        dx: Double,
        dy: Double,
        isRTL: Bool
    ) -> EdgeBackSwipeAxis {
        guard dx.isFinite, dy.isFinite else { return .rejected }
        let absX = abs(dx)
        let absY = abs(dy)
        guard max(absX, absY) >= edgeBackTouchSlop else { return .undecided }

        let inwardProgress = isRTL ? -dx : dx
        if inwardProgress > 0 && absX >= absY * edgeBackHorizontalDominance {
            return .back
        }
        return .rejected
    }

    /// Converts a physical screen-space horizontal delta (`+` = right, `-` = left, as reported by
    /// `DragGesture.Value.translation.width`) into a SwiftUI `.offset(x:)` value, compensating for
    /// SwiftUI's automatic horizontal mirroring in `.rightToLeft` layouts so dragged surfaces always
    /// track the user's physical finger motion.
    public static func swiftUIOffsetX(physicalX: Double, isRTL: Bool) -> Double {
        guard physicalX.isFinite else { return 0 }
        return isRTL ? -physicalX : physicalX
    }

    /// Converts raw horizontal drag translation into non-negative inward progress (pt),
    /// damped gently for visual preview feedback on inline sub-panes (physical screen-space dx).
    public static func edgeBackVisualOffset(
        dx: Double,
        isRTL: Bool,
        maxVisualOffset: Double = 96.0
    ) -> Double {
        guard dx.isFinite, maxVisualOffset.isFinite, maxVisualOffset > 0 else { return 0 }
        let inward = max(0.0, isRTL ? -dx : dx)
        let damped = min(maxVisualOffset, inward * 0.55)
        return isRTL ? -damped : damped
    }

    /// Decides whether releasing a leading-edge back swipe should return to the previous screen.
    public static func shouldCommitEdgeBack(
        dx: Double,
        velocityX: Double,
        isRTL: Bool,
        commitDistance: Double = edgeBackCommitDistance,
        commitVelocity: Double = edgeBackCommitVelocity
    ) -> Bool {
        guard dx.isFinite,
              velocityX.isFinite,
              commitDistance.isFinite,
              commitVelocity.isFinite,
              commitDistance > 0,
              commitVelocity >= 0 else {
            return false
        }
        let inwardDistance = isRTL ? -dx : dx
        let inwardVelocity = isRTL ? -velocityX : velocityX
        if inwardDistance >= commitDistance {
            return true
        }
        if inwardDistance >= edgeBackMinFlickDistance && inwardVelocity >= commitVelocity {
            return true
        }
        return false
    }

    // MARK: - Vertical Pull-Down Modal / Cover / Drawer Dismissal

    /// Touch slop (pt) before deciding vertical pull-down vs. rejected horizontal/upward drag.
    public static let verticalDismissTouchSlop: Double = 8.0

    /// Vertical-to-horizontal dominance ratio for pull-down modal dismissal.
    public static let verticalDismissDominance: Double = 1.25

    /// Resolves whether a drag should latch as a vertical pull-down dismissal.
    public static func resolveVerticalDismissAxis(
        dx: Double,
        dy: Double,
        dominance: Double = verticalDismissDominance
    ) -> NowPlayingSheetDragAxis {
        guard dx.isFinite, dy.isFinite, dominance.isFinite, dominance > 0 else { return .rejected }
        let absX = abs(dx)
        let absY = abs(dy)
        guard max(absX, absY) >= verticalDismissTouchSlop else { return .undecided }
        if dy > 0 && absY >= absX * dominance {
            return .dismiss
        }
        return .rejected
    }

    /// Evaluates whether a downward pull release should dismiss a drawer, popup, or full-screen cover.
    public static func shouldCommitVerticalDismiss(
        offsetY: Double,
        velocityY: Double,
        distanceThreshold: Double = 96.0,
        velocityThreshold: Double = 520.0,
        minimumFlickOffset: Double = 24.0
    ) -> Bool {
        guard offsetY.isFinite,
              velocityY.isFinite,
              distanceThreshold.isFinite,
              velocityThreshold.isFinite,
              minimumFlickOffset.isFinite,
              distanceThreshold > 0,
              velocityThreshold >= 0,
              minimumFlickOffset >= 0 else {
            return false
        }
        if offsetY >= distanceThreshold {
            return true
        }
        if offsetY >= minimumFlickOffset && velocityY >= velocityThreshold {
            return true
        }
        return false
    }

    /// Normalized dismiss progress in `[0, 1]` for scrim fading, subtle scaling, and corner rounding.
    public static func dismissProgress(offset: Double, travel: Double) -> Double {
        guard offset.isFinite, travel.isFinite, travel > 1.0 else { return 0.0 }
        return min(1.0, max(0.0, offset / travel))
    }

    /// Apple Photos / Replay style subtle scale-down curve (`1.0` at rest → `minScale` when pulled down).
    public static func fullScreenPullScale(
        offsetY: Double,
        travel: Double = 360.0,
        minScale: Double = 0.88
    ) -> Double {
        guard minScale.isFinite else { return 1.0 }
        let safeMinScale = min(1.0, max(0.01, minScale))
        let p = dismissProgress(offset: offsetY, travel: travel)
        return 1.0 - (1.0 - safeMinScale) * p
    }

    /// Continuous corner radius (`0` at rest → `maxRadius` as a full-screen cover detaches from screen edges).
    public static func fullScreenPullCornerRadius(
        offsetY: Double,
        maxRadius: Double = 34.0
    ) -> Double {
        guard offsetY.isFinite, offsetY > 1.0, maxRadius.isFinite, maxRadius > 0 else { return 0.0 }
        let p = min(1.0, offsetY / 44.0)
        return maxRadius * p
    }

    /// Proportional backdrop scrim opacity as a drawer/popup/cover is dragged away.
    public static func scrimOpacity(
        baseOpacity: Double,
        offset: Double,
        travel: Double = 280.0
    ) -> Double {
        guard baseOpacity.isFinite, baseOpacity > 0 else { return 0.0 }
        let p = dismissProgress(offset: offset, travel: travel)
        return max(0.0, baseOpacity * (1.0 - p))
    }

    // MARK: - Replay Story 2D Drag Arbitration (Horizontal Slide Step vs. Pull-Down Dismiss)

    public static let storyTouchSlop: Double = 14.0
    public static let storyHorizontalStepThreshold: Double = 46.0
    public static let storyHorizontalVelocityThreshold: Double = 360.0

    /// Arbitrates a drag on `ReplayYearStoryView` into horizontal slide navigation vs. downward dismiss.
    public static func resolveStoryDragAxis(dx: Double, dy: Double) -> StoryDragAxis {
        guard dx.isFinite, dy.isFinite else { return .rejected }
        let absX = abs(dx)
        let absY = abs(dy)
        guard max(absX, absY) >= storyTouchSlop else { return .undecided }
        if dy > 0 && absY >= absX * 1.2 {
            return .verticalDismiss
        }
        if absX >= absY * 1.2 {
            return .horizontalStep
        }
        return .rejected
    }

    /// Evaluates a completed horizontal story swipe into `.next`, `.previous`, or `nil` (cancelled).
    /// In LTR: swipe left (`dx < 0`) advances to `.next`, swipe right (`dx > 0`) returns to `.previous`.
    /// In RTL: mirrored automatically.
    public static func storyStepDirection(
        dx: Double,
        velocityX: Double,
        isRTL: Bool
    ) -> StoryStepDirection? {
        guard dx.isFinite, velocityX.isFinite else { return nil }
        let forwardDelta = isRTL ? dx : -dx
        let forwardVelocity = isRTL ? velocityX : -velocityX

        if forwardDelta >= storyHorizontalStepThreshold
            || (forwardDelta >= 18.0 && forwardVelocity >= storyHorizontalVelocityThreshold) {
            return .next
        }
        if -forwardDelta >= storyHorizontalStepThreshold
            || (-forwardDelta >= 18.0 && -forwardVelocity >= storyHorizontalVelocityThreshold) {
            return .previous
        }
        return nil
    }

    // MARK: - Top-Trailing Floating Overlay Dismiss (Account Selector & Context Menu)

    /// Arbitrates a drag on a top-trailing floating card into upward dismiss, trailing swipe-away, or rejected.
    public static func resolveFloatingCardDismissAxis(
        dx: Double,
        dy: Double,
        isRTL: Bool,
        allowUpward: Bool = true
    ) -> FloatingCardDismissAxis {
        guard dx.isFinite, dy.isFinite else { return .rejected }
        let absX = abs(dx)
        let absY = abs(dy)
        guard max(absX, absY) >= 12.0 else { return .undecided }

        let trailingDelta = isRTL ? -dx : dx
        if trailingDelta > 0 && absX >= absY * 1.35 {
            return .dismissTrailing
        }
        if allowUpward && dy < 0 && absY >= absX * 1.35 {
            return .dismissUp
        }
        return .rejected
    }

    /// Evaluates whether a floating card swipe-away release should dismiss the card.
    public static func shouldCommitFloatingCardDismiss(
        axis: FloatingCardDismissAxis,
        dx: Double,
        dy: Double,
        velocityX: Double,
        velocityY: Double,
        isRTL: Bool
    ) -> Bool {
        guard dx.isFinite, dy.isFinite, velocityX.isFinite, velocityY.isFinite else { return false }
        switch axis {
        case .dismissTrailing:
            let dist = isRTL ? -dx : dx
            let vel = isRTL ? -velocityX : velocityX
            return dist >= 64.0 || (dist >= 20.0 && vel >= 420.0)
        case .dismissUp:
            let dist = -dy
            let vel = -velocityY
            return dist >= 56.0 || (dist >= 18.0 && vel >= 420.0)
        case .undecided, .rejected:
            return false
        }
    }

    // MARK: - Tab Re-Tap Pop-to-Root / Scroll-to-Top Coalescing

    /// Minimum interval (seconds) between two tab re-tap pop/scroll actions so that
    /// duplicate SwiftUI selection + UIKit tab-bar recognizer callbacks on the same tap
    /// never fire both pop-to-root and scroll-to-top back-to-back.
    public static let tabReselectCoalesceWindow: Double = 0.25

    /// Returns `true` when a tab re-tap action at `now` should execute rather than be
    /// coalesced with a recent trigger at `lastHandledAt`.
    public static func shouldAcceptTabReselect(
        now: Double,
        lastHandledAt: Double?,
        coalesceWindow: Double = tabReselectCoalesceWindow
    ) -> Bool {
        guard now.isFinite, coalesceWindow.isFinite, coalesceWindow >= 0 else { return false }
        guard let last = lastHandledAt, last.isFinite else { return true }
        let elapsed = now - last
        if elapsed < 0 {
            return true
        }
        return elapsed >= coalesceWindow
    }
}
