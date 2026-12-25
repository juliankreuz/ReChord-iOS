// ReChordCoreTests — Unit tests for NowPlayingSheetMotionMath (Android PlayerSheetMotion parity).

import ReChordCore
import ReChordSkinMath
import Testing

@Suite("NowPlayingSheetMotionMath")
struct NowPlayingSheetMotionTests {

    @Test("Clamped interactive offset tracks 1:1 downward and blocks upward over-pull")
    func interactiveOffsetClamping() {
        #expect(NowPlayingSheetMotionMath.clampedInteractiveOffset(rawOffset: -40, travel: 852) == 0)
        #expect(NowPlayingSheetMotionMath.clampedInteractiveOffset(rawOffset: 0, travel: 852) == 0)
        #expect(NowPlayingSheetMotionMath.clampedInteractiveOffset(rawOffset: 123.5, travel: 852) == 123.5)
        #expect(NowPlayingSheetMotionMath.clampedInteractiveOffset(rawOffset: 999, travel: 852) == 852)
        #expect(NowPlayingSheetMotionMath.clampedInteractiveOffset(rawOffset: .nan, travel: 852) == 0)
        #expect(NowPlayingSheetMotionMath.clampedInteractiveOffset(rawOffset: 80, travel: 0) == 80)
    }

    @Test("Open fraction and scrim opacity progress monotonically as player slides down")
    func openFractionAndScrimProgression() {
        let travel = 852.0
        #expect(NowPlayingSheetMotionMath.openFraction(offset: 0, travel: travel) == 1.0)
        #expect(NowPlayingSheetMotionMath.scrimOpacity(offset: 0, travel: travel) == NowPlayingSheetMotionMath.maxScrimAlpha)

        let halfOpen = NowPlayingSheetMotionMath.openFraction(offset: travel * 0.5, travel: travel)
        #expect(abs(halfOpen - 0.5) < 1e-6)
        let halfScrim = NowPlayingSheetMotionMath.scrimOpacity(offset: travel * 0.5, travel: travel)
        #expect(abs(halfScrim - (NowPlayingSheetMotionMath.maxScrimAlpha * 0.5)) < 1e-6)

        #expect(NowPlayingSheetMotionMath.openFraction(offset: travel, travel: travel) == 0.0)
        #expect(NowPlayingSheetMotionMath.scrimOpacity(offset: travel, travel: travel) == 0.0)

        // Zero/NaN safety
        #expect(NowPlayingSheetMotionMath.openFraction(offset: 100, travel: 0) == 0.0)
        #expect(NowPlayingSheetMotionMath.openFraction(offset: .nan, travel: travel) == 0.0)
    }

    @Test("Top corner radius stays flat at rest and rounds smoothly as sheet detaches")
    func detachedCornerRadiusCurve() {
        let travel = 852.0
        #expect(NowPlayingSheetMotionMath.detachedCornerRadius(offset: 0, travel: travel) == 0)
        #expect(NowPlayingSheetMotionMath.detachedCornerRadius(offset: 0.4, travel: travel) == 0)

        let partial = NowPlayingSheetMotionMath.detachedCornerRadius(offset: 22, travel: travel)
        #expect(partial > 0 && partial < NowPlayingSheetMotionMath.maxDetachedCornerRadius)

        let full = NowPlayingSheetMotionMath.detachedCornerRadius(offset: 60, travel: travel)
        #expect(full == NowPlayingSheetMotionMath.maxDetachedCornerRadius)
    }

    @Test("Pull pill width and opacity respond smoothly during drag and honor reduceMotion")
    func pillFeedbackCurves() {
        #expect(NowPlayingSheetMotionMath.pillWidth(offset: 0, isDragging: false, reduceMotion: false) == 36.0)
        #expect(NowPlayingSheetMotionMath.pillOpacity(offset: 0, isDragging: false, reduceMotion: false) == 0.28)

        let activeWidth = NowPlayingSheetMotionMath.pillWidth(offset: 72, isDragging: true, reduceMotion: false)
        let activeOpacity = NowPlayingSheetMotionMath.pillOpacity(offset: 72, isDragging: true, reduceMotion: false)
        #expect(activeWidth == NowPlayingSheetMotionMath.pillActiveWidth)
        #expect(activeOpacity > 0.6)

        // Reduced motion keeps static width while still brightening slightly for active feedback
        #expect(NowPlayingSheetMotionMath.pillWidth(offset: 72, isDragging: true, reduceMotion: true) == 36.0)
        #expect(NowPlayingSheetMotionMath.pillOpacity(offset: 72, isDragging: true, reduceMotion: true) > 0.5)
    }

    @Test("Axis lock cleanly separates vertical dismiss from horizontal track swipe and upward drags")
    func dragAxisArbitration() {
        // Below touch slop remains undecided
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 2, dy: 4, startedOnHandle: false) == .undecided)
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 1, dy: 3, startedOnHandle: true) == .undecided)

        // Clear downward pull on body locks .dismiss
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 4, dy: 14, startedOnHandle: false) == .dismiss)

        // Horizontal swipe on body locks .rejected (so AlternateTrackSwipe wins)
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 18, dy: 4, startedOnHandle: false) == .rejected)
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: -20, dy: 6, startedOnHandle: false) == .rejected)

        // Upward drag locks .rejected
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 0, dy: -16, startedOnHandle: false) == .rejected)
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 0, dy: -12, startedOnHandle: true) == .rejected)

        // Handle drag is forgiving on slight diagonal downward pulls
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 7, dy: 7, startedOnHandle: true) == .dismiss)
        #expect(NowPlayingSheetMotionMath.resolveDragAxis(dx: 12, dy: 2, startedOnHandle: true) == .rejected)
    }

    @Test("Release decision handles positional threshold, downward flick, upward cancel flick, and landscape")
    func dismissDecisionAndVelocityHandling() {
        let portraitTravel = 852.0
        let threshold = NowPlayingSheetMotionMath.dismissDistanceThreshold(travel: portraitTravel)
        #expect(abs(threshold - 213.0) < 1e-6)

        // Slow release below threshold -> restore
        #expect(!NowPlayingSheetMotionMath.shouldDismiss(offset: 120, velocityY: 50, travel: portraitTravel))
        // Slow release at/above threshold -> dismiss
        #expect(NowPlayingSheetMotionMath.shouldDismiss(offset: 220, velocityY: 0, travel: portraitTravel))

        // Fast downward flick past minimumFlickOffset -> dismiss even well below positional threshold
        #expect(NowPlayingSheetMotionMath.shouldDismiss(offset: 48, velocityY: 650, travel: portraitTravel))
        // Micro-jitter with high velocity (< minimumFlickOffset) -> do NOT dismiss accidentally
        #expect(!NowPlayingSheetMotionMath.shouldDismiss(offset: 10, velocityY: 650, travel: portraitTravel))

        // Fast upward flick cancels dismissal even when dragged far below positional threshold
        #expect(!NowPlayingSheetMotionMath.shouldDismiss(offset: 360, velocityY: -500, travel: portraitTravel))

        // Compact landscape scales threshold down cleanly
        let landscapeTravel = 393.0
        let landscapeThreshold = NowPlayingSheetMotionMath.dismissDistanceThreshold(travel: landscapeTravel)
        #expect(landscapeThreshold == 100.0)
        #expect(NowPlayingSheetMotionMath.shouldDismiss(offset: 105, velocityY: 0, travel: landscapeTravel))
        #expect(!NowPlayingSheetMotionMath.shouldDismiss(offset: 80, velocityY: 0, travel: landscapeTravel))
    }

    @Test("Spring critical damping and normalized velocity stay bounded and non-negative")
    func springParametersAndNormalizedVelocity() {
        let expectedCritical = 2.0 * NowPlayingSheetMotionMath.springStiffness.squareRoot()
        #expect(abs(NowPlayingSheetMotionMath.springCriticalDamping - expectedCritical) < 1e-6)

        // Downward flick toward travel (852) from 152 (delta = 700) at 700 pt/s -> normalized 1.0
        let vDismiss = NowPlayingSheetMotionMath.normalizedSpringVelocity(velocityY: 700, from: 152, to: 852)
        #expect(abs(vDismiss - 1.0) < 1e-6)

        // Upward flick toward 0 from 200 (delta = -200) at -600 pt/s -> normalized 3.0
        let vRestore = NowPlayingSheetMotionMath.normalizedSpringVelocity(velocityY: -600, from: 200, to: 0)
        #expect(abs(vRestore - 3.0) < 1e-6)

        // Opposing velocity clamps to 0 (no wrong-way launch)
        #expect(NowPlayingSheetMotionMath.normalizedSpringVelocity(velocityY: -400, from: 150, to: 852) == 0)

        // Extreme velocity caps safely
        #expect(NowPlayingSheetMotionMath.normalizedSpringVelocity(velocityY: 99_999, from: 850, to: 852) == 18.0)
    }

    @Test("MiniPlayer drag axis honors Android 1.5 pull bias, horizontal track swipe, and downward rejection")
    func miniPlayerDragAxisArbitration() {
        // Below touch slop stays undecided
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: 2, dy: -3, canPullUp: true) == .undecided)

        // Steeper than ~34° upward (|dx| < -dy * 1.5) latches .pullUp
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: 10, dy: -10, canPullUp: true) == .pullUp)
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: -12, dy: -10, canPullUp: true) == .pullUp)

        // Nearly flat sideways swipe latches .trackSwipe
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: -20, dy: -4, canPullUp: true) == .trackSwipe)
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: 24, dy: 5, canPullUp: true) == .trackSwipe)

        // Downward drag on the bottom bar is rejected
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: 3, dy: 16, canPullUp: true) == .rejected)

        // When canPullUp is false, upward drag is rejected while horizontal swipe still works
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: 0, dy: -16, canPullUp: false) == .rejected)
        #expect(NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(dx: -24, dy: 0, canPullUp: false) == .trackSwipe)
    }

    @Test("MiniPlayer pull lift follows Android rubber-band curve monotonically")
    func miniPlayerPullLiftCurve() {
        #expect(NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: 0) == 0)
        #expect(NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: -20) == 0)
        #expect(NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: .nan) == 0)

        let lift36 = NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: 36)
        let lift72 = NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: 72)
        let lift216 = NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: 216)
        #expect(lift36 > 0 && lift36 < 18.0)
        #expect(lift72 > lift36)
        #expect(lift216 > lift72 && lift216 < 216 * 0.5)
    }

    @Test("MiniPlayer release decision handles upward flick, downward cancel over large average velocity, average fallback, and distance threshold")
    func miniPlayerReleaseDecision() {
        let travel = 852.0
        // Fast upward flick opens even after short pull
        #expect(NowPlayingSheetMotionMath.shouldOpenFromMiniPlayer(offset: travel - 40, velocityY: -550, averageVelocityY: -300, travel: travel))
        // Short fast swipe whose final event reports 0 velocity still opens via average velocity fallback
        #expect(NowPlayingSheetMotionMath.shouldOpenFromMiniPlayer(offset: travel - 50, velocityY: 0, averageVelocityY: -480, travel: travel))
        // Explicit downward cancel flick cancels open even when earlier upward average velocity had larger magnitude
        #expect(!NowPlayingSheetMotionMath.shouldOpenFromMiniPlayer(offset: travel - 350, velocityY: 500, averageVelocityY: -900, travel: travel))
        // Slow release below threshold closes; at/above threshold opens
        #expect(!NowPlayingSheetMotionMath.shouldOpenFromMiniPlayer(offset: travel - 120, velocityY: -40, averageVelocityY: -40, travel: travel))
        #expect(NowPlayingSheetMotionMath.shouldOpenFromMiniPlayer(offset: travel - 230, velocityY: 0, averageVelocityY: -50, travel: travel))
    }

    @Test("Critically damped spring position evaluator tracks monotonic close and open curves without overshoot")
    func criticallyDampedSpringEvaluator() {
        let travel = 852.0
        // At t = 0, equals `from`
        #expect(NowPlayingSheetMotionMath.criticallyDampedSpringValue(from: 0, to: travel, velocity: 0, elapsed: 0) == 0)
        // Mid-flight at 0.12s is strictly between 0 and travel
        let mid = NowPlayingSheetMotionMath.criticallyDampedSpringValue(from: 0, to: travel, velocity: 0, elapsed: 0.12)
        #expect(mid > 100 && mid < travel - 100)
        // Faster initial velocity moves further along the curve at the same elapsed time
        let midFast = NowPlayingSheetMotionMath.criticallyDampedSpringValue(from: 0, to: travel, velocity: 1200, elapsed: 0.12)
        #expect(midFast > mid && midFast <= travel)
        // Long elapsed time settles cleanly to `to` without overshoot
        let settled = NowPlayingSheetMotionMath.criticallyDampedSpringValue(from: 0, to: travel, velocity: 800, elapsed: 1.5)
        #expect(abs(settled - travel) < 0.01)
        // Reversed (opening) spring moves cleanly from travel toward 0
        let openMid = NowPlayingSheetMotionMath.criticallyDampedSpringValue(from: travel, to: 0, velocity: -400, elapsed: 0.15)
        #expect(openMid > 0 && openMid < travel)
    }

    @Test("Dock artwork flight cubic ease-out, sheet fade lead, and custom-mask lockstep crossfade behave monotonically")
    func dockFlightAndFadeCurves() {
        #expect(NowPlayingSheetMotionMath.dockArtworkFlightProgress(openFraction: 0) == 0)
        #expect(NowPlayingSheetMotionMath.dockArtworkFlightProgress(openFraction: 1) == 1)
        let mid = NowPlayingSheetMotionMath.dockArtworkFlightProgress(openFraction: 0.5)
        // Cubic ease-out at 0.5 is 1 - 0.5^3 = 0.875
        #expect(abs(mid - 0.875) < 1e-6)
        // Early landing (e.g. Vinyl/Speaker center artwork at landsAt = 0.85) reaches 1.0 before full settle
        #expect(NowPlayingSheetMotionMath.dockArtworkFlightProgress(openFraction: 0.85, landsAt: 0.85) == 1.0)

        // Sheet opacity leads out slightly ahead of dock landing
        #expect(NowPlayingSheetMotionMath.dockSheetOpacity(openFraction: 0) == 0)
        #expect(NowPlayingSheetMotionMath.dockSheetOpacity(openFraction: NowPlayingSheetMotionMath.dockFadeLead) == 0)
        #expect(NowPlayingSheetMotionMath.dockSheetOpacity(openFraction: 1) == 1)
        let midFade = NowPlayingSheetMotionMath.dockSheetOpacity(openFraction: 0.56)
        #expect(abs(midFade - 0.5) < 1e-6)

        // Custom-mask crossfade keeps resting artwork hidden until 0.78 and sums to 1.0 everywhere (zero ghosting)
        #expect(NowPlayingSheetMotionMath.dockCustomMaskCoverOpacity(openFraction: 0.5) == 1.0)
        #expect(NowPlayingSheetMotionMath.dockCustomMaskRestingOpacity(openFraction: 0.5) == 0.0)
        #expect(NowPlayingSheetMotionMath.dockCustomMaskCoverOpacity(openFraction: 0.78) == 1.0)
        #expect(NowPlayingSheetMotionMath.dockCustomMaskRestingOpacity(openFraction: 0.78) == 0.0)
        let coverHalf = NowPlayingSheetMotionMath.dockCustomMaskCoverOpacity(openFraction: 0.89)
        let restingHalf = NowPlayingSheetMotionMath.dockCustomMaskRestingOpacity(openFraction: 0.89)
        #expect(abs(coverHalf - 0.5) < 1e-6)
        #expect(abs(restingHalf - 0.5) < 1e-6)
        #expect(abs((coverHalf + restingHalf) - 1.0) < 1e-6)
        #expect(NowPlayingSheetMotionMath.dockCustomMaskCoverOpacity(openFraction: 1.0) == 0.0)
        #expect(NowPlayingSheetMotionMath.dockCustomMaskRestingOpacity(openFraction: 1.0) == 1.0)

        // Target Y offset clamping locks 1:1 near open and never lets the flying cover dip below the MiniPlayer
        #expect(NowPlayingSheetMotionMath.dockClampedTargetOffsetY(offsetY: 0, targetRestMaxY: 395, miniMaxY: 718) == 0)
        #expect(NowPlayingSheetMotionMath.dockClampedTargetOffsetY(offsetY: 187, targetRestMaxY: 395, miniMaxY: 718) == 187)
        #expect(NowPlayingSheetMotionMath.dockClampedTargetOffsetY(offsetY: 640, targetRestMaxY: 395, miniMaxY: 718) == 323)
        #expect(NowPlayingSheetMotionMath.dockClampedTargetOffsetY(offsetY: 400, targetRestMaxY: 750, miniMaxY: 718) == 0)
    }

    @Test("Dock cover rotation normalizes spinning Vinyl angles to shortest turn and unwinds smoothly to upright")
    func dockCoverRotationUnwind() {
        #expect(NowPlayingSheetMotionMath.shortestAngleDegrees(0) == 0)
        #expect(NowPlayingSheetMotionMath.shortestAngleDegrees(45) == 45)
        #expect(abs(NowPlayingSheetMotionMath.shortestAngleDegrees(230) - (-130)) < 1e-6)
        #expect(abs(NowPlayingSheetMotionMath.shortestAngleDegrees(-200) - 160) < 1e-6)
        #expect(abs(NowPlayingSheetMotionMath.shortestAngleDegrees(360)) < 1e-6)
        #expect(abs(NowPlayingSheetMotionMath.shortestAngleDegrees(-360)) < 1e-6)
        #expect(abs(NowPlayingSheetMotionMath.shortestAngleDegrees(725) - 5) < 1e-6)
        #expect(abs(NowPlayingSheetMotionMath.shortestAngleDegrees(180) - (-180)) < 1e-6)
        #expect(NowPlayingSheetMotionMath.shortestAngleDegrees(.nan) == 0)
        #expect(NowPlayingSheetMotionMath.shortestAngleDegrees(.infinity) == 0)
        #expect(NowPlayingSheetMotionMath.shortestAngleDegrees(-.infinity) == 0)

        // Spinning Vinyl at 230° (-130° shortest turn) matches platter at openFraction == 1.0 and unwinds to 0°
        #expect(abs(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: 230, openFraction: 1.0) - (-130)) < 1e-6)
        #expect(abs(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: 230, openFraction: 0.5) - (-65)) < 1e-6)
        #expect(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: 230, openFraction: 0.0) == 0)
        // Clamps out-of-range openFraction and rejects non-finite inputs cleanly
        #expect(abs(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: 230, openFraction: 1.5) - (-130)) < 1e-6)
        #expect(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: 230, openFraction: -0.2) == 0)
        #expect(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: .nan, openFraction: 0.8) == 0)
        #expect(NowPlayingSheetMotionMath.dockCoverRotationDegrees(startAngleDegrees: 90, openFraction: .nan) == 0)

        // Vinyl uses landsAt = 1.0 (matching Android AlternateNowPlaying.kt) so flight starts moving on Frame 0
        let justStarted = NowPlayingSheetMotionMath.dockArtworkFlightProgress(openFraction: 0.99, landsAt: 1.0)
        let midFlight = NowPlayingSheetMotionMath.dockArtworkFlightProgress(openFraction: 0.5, landsAt: 1.0)
        #expect(justStarted < 1.0 && justStarted > midFlight && midFlight > 0.0)
    }
}
