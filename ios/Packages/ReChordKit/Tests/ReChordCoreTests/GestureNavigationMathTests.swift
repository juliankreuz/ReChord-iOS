// ReChordCoreTests — Unit tests for GestureNavigationMath (Apple HIG gesture navigation).

import ReChordCore
import ReChordSkinMath
import Testing

@Suite("GestureNavigationMath")
struct GestureNavigationMathTests {

    @Test("Leading edge hit detection respects LTR and RTL layout directions")
    func leadingEdgeHitDetection() {
        // LTR: leading edge is left [0, 36]
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: 12, containerWidth: 393, isRTL: false))
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: 36, containerWidth: 393, isRTL: false))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 42, containerWidth: 393, isRTL: false))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 380, containerWidth: 393, isRTL: false))

        // RTL: leading edge is right [357, 393]
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: 380, containerWidth: 393, isRTL: true))
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: 357, containerWidth: 393, isRTL: true))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 350, containerWidth: 393, isRTL: true))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 12, containerWidth: 393, isRTL: true))

        // Narrow container clamps edge width to 45% of container width; bezel tolerance allows [-8, width + 8]
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: -8, containerWidth: 393, isRTL: false))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: -9, containerWidth: 393, isRTL: false))
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: 401, containerWidth: 393, isRTL: true))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 402, containerWidth: 393, isRTL: true))
        #expect(GestureNavigationMath.isWithinLeadingEdge(startX: 22, containerWidth: 50, isRTL: false))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 25, containerWidth: 50, isRTL: false))

        // Invalid dimensions fail closed
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 10, containerWidth: 0, isRTL: false))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: 10, containerWidth: 393, isRTL: false, edgeWidth: 0))
        #expect(!GestureNavigationMath.isWithinLeadingEdge(startX: .nan, containerWidth: 393, isRTL: false))
    }

    @Test("Leading-edge back axis arbitration locks horizontal inward drags and rejects vertical scrolls")
    func edgeBackAxisArbitration() {
        #expect(GestureNavigationMath.resolveEdgeBackAxis(dx: 4, dy: 2, isRTL: false) == .undecided)
        #expect(GestureNavigationMath.resolveEdgeBackAxis(dx: 24, dy: 6, isRTL: false) == .back)
        #expect(GestureNavigationMath.resolveEdgeBackAxis(dx: -24, dy: 6, isRTL: false) == .rejected)
        #expect(GestureNavigationMath.resolveEdgeBackAxis(dx: 16, dy: 20, isRTL: false) == .rejected)

        // RTL mirrors inward direction to negative dx
        #expect(GestureNavigationMath.resolveEdgeBackAxis(dx: -24, dy: 6, isRTL: true) == .back)
        #expect(GestureNavigationMath.resolveEdgeBackAxis(dx: 24, dy: 6, isRTL: true) == .rejected)
    }

    @Test("Leading-edge back commit honors distance threshold and flick velocity with micro-tap guard")
    func edgeBackCommitDecisions() {
        #expect(GestureNavigationMath.shouldCommitEdgeBack(dx: 72, velocityX: 0, isRTL: false))
        #expect(GestureNavigationMath.shouldCommitEdgeBack(dx: 28, velocityX: 500, isRTL: false))
        // Micro-tap with noisy velocity must NOT commit
        #expect(!GestureNavigationMath.shouldCommitEdgeBack(dx: 10, velocityX: 800, isRTL: false))
        #expect(!GestureNavigationMath.shouldCommitEdgeBack(dx: 40, velocityX: 120, isRTL: false))

        // RTL
        #expect(GestureNavigationMath.shouldCommitEdgeBack(dx: -72, velocityX: 0, isRTL: true))
        #expect(GestureNavigationMath.shouldCommitEdgeBack(dx: -30, velocityX: -480, isRTL: true))
        #expect(!GestureNavigationMath.shouldCommitEdgeBack(dx: 80, velocityX: 500, isRTL: true))
    }

    @Test("Leading-edge visual offset stays non-negative inward and bounded; swiftUIOffsetX compensates RTL mirroring")
    func edgeBackVisualOffset() {
        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: -30, isRTL: false) == 0)
        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: 40, isRTL: false) == 22.0)
        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: 400, isRTL: false) == 96.0)

        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: 30, isRTL: true) == 0)
        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: -40, isRTL: true) == -22.0)
        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: -400, isRTL: true) == -96.0)
        #expect(GestureNavigationMath.edgeBackVisualOffset(dx: 40, isRTL: false, maxVisualOffset: .nan) == 0)

        // SwiftUI `.offset(x:)` mirrors in RTL, so physical dx must be negated in RTL to track finger motion
        #expect(GestureNavigationMath.swiftUIOffsetX(physicalX: 40, isRTL: false) == 40)
        #expect(GestureNavigationMath.swiftUIOffsetX(physicalX: -40, isRTL: true) == 40)
        #expect(GestureNavigationMath.swiftUIOffsetX(physicalX: 40, isRTL: true) == -40)
        #expect(GestureNavigationMath.swiftUIOffsetX(physicalX: .nan, isRTL: true) == 0)
    }

    @Test("Vertical pull-down dismiss arbitration, commit, scale, corner radius, and scrim curves")
    func verticalPullDownDismiss() {
        #expect(GestureNavigationMath.resolveVerticalDismissAxis(dx: 2, dy: 4) == .undecided)
        #expect(GestureNavigationMath.resolveVerticalDismissAxis(dx: 4, dy: 24) == .dismiss)
        #expect(GestureNavigationMath.resolveVerticalDismissAxis(dx: 24, dy: 8) == .rejected)
        #expect(GestureNavigationMath.resolveVerticalDismissAxis(dx: 0, dy: -24) == .rejected)

        #expect(GestureNavigationMath.shouldCommitVerticalDismiss(offsetY: 110, velocityY: 0))
        #expect(GestureNavigationMath.shouldCommitVerticalDismiss(offsetY: 30, velocityY: 600))
        #expect(!GestureNavigationMath.shouldCommitVerticalDismiss(offsetY: 12, velocityY: 900))
        #expect(!GestureNavigationMath.shouldCommitVerticalDismiss(offsetY: 50, velocityY: 100))

        #expect(GestureNavigationMath.fullScreenPullScale(offsetY: 0) == 1.0)
        let midScale = GestureNavigationMath.fullScreenPullScale(offsetY: 180, travel: 360, minScale: 0.88)
        #expect(abs(midScale - 0.94) < 1e-6)
        #expect(abs(GestureNavigationMath.fullScreenPullScale(offsetY: 500, travel: 360, minScale: 0.88) - 0.88) < 1e-6)
        #expect(GestureNavigationMath.fullScreenPullScale(offsetY: 180, travel: 360, minScale: .nan) == 1.0)
        #expect(GestureNavigationMath.fullScreenPullScale(offsetY: 500, travel: 360, minScale: -2.0) >= 0.01)

        #expect(GestureNavigationMath.fullScreenPullCornerRadius(offsetY: 0) == 0)
        #expect(GestureNavigationMath.fullScreenPullCornerRadius(offsetY: 44) == 34.0)
        #expect(GestureNavigationMath.fullScreenPullCornerRadius(offsetY: 44, maxRadius: .nan) == 0)
        #expect(GestureNavigationMath.fullScreenPullCornerRadius(offsetY: 44, maxRadius: -10) == 0)

        #expect(GestureNavigationMath.dismissProgress(offset: -20, travel: 280) == 0.0)
        #expect(GestureNavigationMath.dismissProgress(offset: 100, travel: 0.5) == 0.0)
        #expect(GestureNavigationMath.scrimOpacity(baseOpacity: 0.45, offset: 0, travel: 280) == 0.45)
        #expect(GestureNavigationMath.scrimOpacity(baseOpacity: 0.45, offset: 280, travel: 280) == 0.0)
        #expect(GestureNavigationMath.scrimOpacity(baseOpacity: -0.2, offset: 0, travel: 280) == 0.0)
    }

    @Test("Replay Story 2D drag arbitration separates horizontal slide swipes from pull-down dismiss")
    func replayStoryDragArbitration() {
        #expect(GestureNavigationMath.resolveStoryDragAxis(dx: 5, dy: 5) == .undecided)
        #expect(GestureNavigationMath.resolveStoryDragAxis(dx: -36, dy: 8) == .horizontalStep)
        #expect(GestureNavigationMath.resolveStoryDragAxis(dx: 36, dy: 8) == .horizontalStep)
        #expect(GestureNavigationMath.resolveStoryDragAxis(dx: 6, dy: 36) == .verticalDismiss)
        #expect(GestureNavigationMath.resolveStoryDragAxis(dx: 4, dy: -36) == .rejected)

        // LTR: swipe left -> next, swipe right -> previous
        #expect(GestureNavigationMath.storyStepDirection(dx: -60, velocityX: 0, isRTL: false) == .next)
        #expect(GestureNavigationMath.storyStepDirection(dx: 60, velocityX: 0, isRTL: false) == .previous)
        #expect(GestureNavigationMath.storyStepDirection(dx: -24, velocityX: -400, isRTL: false) == .next)
        #expect(GestureNavigationMath.storyStepDirection(dx: -10, velocityX: -600, isRTL: false) == nil)

        // RTL: mirrored (including flick velocity)
        #expect(GestureNavigationMath.storyStepDirection(dx: 60, velocityX: 0, isRTL: true) == .next)
        #expect(GestureNavigationMath.storyStepDirection(dx: -60, velocityX: 0, isRTL: true) == .previous)
        #expect(GestureNavigationMath.storyStepDirection(dx: 24, velocityX: 400, isRTL: true) == .next)
        #expect(GestureNavigationMath.storyStepDirection(dx: -24, velocityX: -400, isRTL: true) == .previous)
    }

    @Test("Floating card swipe-away supports upward and trailing dismiss with RTL support")
    func floatingCardDismiss() {
        #expect(GestureNavigationMath.resolveFloatingCardDismissAxis(dx: 4, dy: -4, isRTL: false) == .undecided)
        #expect(GestureNavigationMath.resolveFloatingCardDismissAxis(dx: 30, dy: 4, isRTL: false) == .dismissTrailing)
        #expect(GestureNavigationMath.resolveFloatingCardDismissAxis(dx: -30, dy: 4, isRTL: true) == .dismissTrailing)
        #expect(GestureNavigationMath.resolveFloatingCardDismissAxis(dx: 4, dy: -30, isRTL: false) == .dismissUp)
        #expect(GestureNavigationMath.resolveFloatingCardDismissAxis(dx: 4, dy: -30, isRTL: false, allowUpward: false) == .rejected)
        #expect(GestureNavigationMath.resolveFloatingCardDismissAxis(dx: 4, dy: 30, isRTL: false) == .rejected)

        #expect(GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissTrailing, dx: 70, dy: 0, velocityX: 0, velocityY: 0, isRTL: false
        ))
        #expect(GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissTrailing, dx: 24, dy: 0, velocityX: 460, velocityY: 0, isRTL: false
        ))
        // RTL trailing commits on negative dx/velocity and rejects positive dx
        #expect(GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissTrailing, dx: -70, dy: 0, velocityX: 0, velocityY: 0, isRTL: true
        ))
        #expect(GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissTrailing, dx: -24, dy: 0, velocityX: -460, velocityY: 0, isRTL: true
        ))
        #expect(!GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissTrailing, dx: 70, dy: 0, velocityX: 500, velocityY: 0, isRTL: true
        ))
        #expect(GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissUp, dx: 0, dy: -60, velocityX: 0, velocityY: 0, isRTL: false
        ))
        #expect(GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissUp, dx: 0, dy: -22, velocityX: 0, velocityY: -450, isRTL: false
        ))
        #expect(!GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .dismissUp, dx: 0, dy: -12, velocityX: 0, velocityY: -600, isRTL: false
        ))
        #expect(!GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .undecided, dx: 100, dy: -100, velocityX: 600, velocityY: -600, isRTL: false
        ))
        #expect(!GestureNavigationMath.shouldCommitFloatingCardDismiss(
            axis: .rejected, dx: 100, dy: -100, velocityX: 600, velocityY: -600, isRTL: false
        ))
    }

    @Test("Tab re-tap coalescing blocks duplicate callbacks within window and recovers cleanly")
    func tabReselectCoalescing() {
        #expect(GestureNavigationMath.shouldAcceptTabReselect(now: 10.0, lastHandledAt: nil))
        #expect(!GestureNavigationMath.shouldAcceptTabReselect(now: 10.05, lastHandledAt: 10.0))
        #expect(!GestureNavigationMath.shouldAcceptTabReselect(now: 10.24, lastHandledAt: 10.0))
        #expect(GestureNavigationMath.shouldAcceptTabReselect(now: 10.25, lastHandledAt: 10.0))
        #expect(GestureNavigationMath.shouldAcceptTabReselect(now: 11.0, lastHandledAt: 10.0))
        // Clock rewind never locks out tab re-taps; non-finite/negative window inputs fail closed
        #expect(GestureNavigationMath.shouldAcceptTabReselect(now: 2.0, lastHandledAt: 10.0))
        #expect(GestureNavigationMath.shouldAcceptTabReselect(now: 10.0, lastHandledAt: .nan))
        #expect(!GestureNavigationMath.shouldAcceptTabReselect(now: .nan, lastHandledAt: 10.0))
        #expect(!GestureNavigationMath.shouldAcceptTabReselect(now: 10.0, lastHandledAt: 9.0, coalesceWindow: -0.1))
    }
}
