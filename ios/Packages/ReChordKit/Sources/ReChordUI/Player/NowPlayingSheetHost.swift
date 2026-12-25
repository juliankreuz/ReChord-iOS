// ReChordUI — Interactive Now Playing sheet host, controller, artwork dock flight,
// and gesture-lock bus (Android AppNowPlayingHost.kt + PlayerSheetMotion.kt + PlayerDock.kt parity,
// adapted to Apple HIG continuous top corner detachment and one-handed reach thresholds).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import Observation
import ReChordCore
import ReChordLibrary
import SwiftUI

// MARK: - Child Gesture Arbitration Bus

/// Shared per-presentation arbitration state preventing conflicts between sheet pull-down
/// and child interactive gestures (tonearm/rim/reel/arc scrub, sliders, horizontal track skip).
@MainActor
@Observable
public final class NowPlayingSheetGestureState {
    /// `true` while a vertical pull-down drag is actively moving the Now Playing sheet.
    public var isSheetDragging: Bool = false

    /// Active child gesture tokens (each scrubber/slider/horizontal-swipe registers its own `UUID`).
    public private(set) var activeChildGestureTokens: Set<UUID> = []

    /// Non-rendering per-drag bookkeeping kept `@ObservationIgnored` so 120Hz sheet drags
    /// never invalidate `NowPlayingView.body`.
    @ObservationIgnored internal var activeDragAxis: NowPlayingSheetDragAxis = .undecided
    @ObservationIgnored internal var activeDragStartedOnHandle: Bool = false
    @ObservationIgnored internal var dragOriginOffsetY: CGFloat = 0
    @ObservationIgnored internal var dragStartTranslationY: CGFloat = 0
    @ObservationIgnored internal var lastDragOffsetY: CGFloat = 0

    public init() {}

    public var hasActiveChildGesture: Bool {
        !activeChildGestureTokens.isEmpty
    }

    public func setChildGestureActive(_ active: Bool, token: UUID) {
        if active {
            activeChildGestureTokens.insert(token)
        } else {
            activeChildGestureTokens.remove(token)
        }
    }

    public func resetAll() {
        isSheetDragging = false
        activeChildGestureTokens.removeAll()
        activeDragAxis = .undecided
        activeDragStartedOnHandle = false
        dragOriginOffsetY = 0
        dragStartTranslationY = 0
        lastDragOffsetY = 0
    }
}

private struct NowPlayingSheetGestureStateKey: EnvironmentKey {
    static let defaultValue: NowPlayingSheetGestureState? = nil
}

private struct NowPlayingSheetSafeAreaInsetsKey: EnvironmentKey {
    static let defaultValue: EdgeInsets? = nil
}

private struct NowPlayingSheetControllerKey: EnvironmentKey {
    static let defaultValue: NowPlayingSheetController? = nil
}

public extension EnvironmentValues {
    var nowPlayingSheetGestureState: NowPlayingSheetGestureState? {
        get { self[NowPlayingSheetGestureStateKey.self] }
        set { self[NowPlayingSheetGestureStateKey.self] = newValue }
    }

    /// True window safe-area insets captured by the stationary `NowPlayingSheetHost` container
    /// so full-bleed skins (`Default`, `Poster`, `Vinyl`, `Tape Deck`, `Speaker`) keep exact
    /// top/bottom bleed geometry even while `.offset(y:)` moves the sheet below the status bar.
    var nowPlayingSheetSafeAreaInsets: EdgeInsets? {
        get { self[NowPlayingSheetSafeAreaInsetsKey.self] }
        set { self[NowPlayingSheetSafeAreaInsetsKey.self] = newValue }
    }

    /// Interactive sheet controller exposed to `MiniPlayerAccessory` (pull-up-to-open & artwork dock)
    /// and Now Playing artwork targets.
    var nowPlayingSheetController: NowPlayingSheetController? {
        get { self[NowPlayingSheetControllerKey.self] }
        set { self[NowPlayingSheetControllerKey.self] = newValue }
    }
}

// MARK: - Interactive Sheet Motion Controller

/// Single source of truth for the interactive Now Playing sheet presentation and artwork dock on iOS.
@MainActor
@Observable
public final class NowPlayingSheetController {
    /// Whether `NowPlayingView` is currently mounted in the view hierarchy.
    public private(set) var isMounted: Bool = false

    /// Logical open state (false as soon as dismissal begins, used for idle timer & status bar).
    public private(set) var isExpanded: Bool = false

    /// `true` while the opening/restore spring is settling to `offsetY == 0`.
    public private(set) var isOpening: Bool = false

    /// `true` while the dismissal spring is carrying the player off-screen (touches pass through).
    public private(set) var isClosing: Bool = false

    /// `true` while the user's finger is actively pulling the sheet (1:1 tracking, no spring lag).
    public private(set) var isDragging: Bool = false

    /// Live downward translation in points (`0` = fully open, `travelHeight` = minimized).
    public private(set) var offsetY: CGFloat = 0

    /// Full viewport height (including top + bottom safe areas) in points.
    public private(set) var travelHeight: CGFloat = 0

    /// Boundary-only flag (flips only at transition start/end, never at 120Hz) indicating that
    /// the flying artwork overlay is active between the MiniPlayer thumbnail and Now Playing cover.
    public private(set) var isDockFlightVisible: Bool = false

    /// Boundary-only flag matching Android `PlayerDock.coversMiniArt`: hides the MiniPlayer's
    /// stationary thumbnail while the flying cover owns it, preventing Liquid Glass bar invalidations.
    public private(set) var hidesMiniArtwork: Bool = false

    // MARK: Non-rendering Dock Geometry & Animation Bookkeeping

    @ObservationIgnored public private(set) var miniArtGlobalFrame: CGRect = .zero
    @ObservationIgnored public private(set) var miniArtCornerRadius: CGFloat = 8
    @ObservationIgnored private var miniArtOwnerToken: UUID?

    @ObservationIgnored public private(set) var targetArtRestLocalFrame: CGRect = .zero
    @ObservationIgnored public private(set) var targetArtCornerRadius: CGFloat = 8
    @ObservationIgnored public private(set) var targetArtLandsAt: Double = 1.0
    @ObservationIgnored public private(set) var targetArtUsesCustomShapeMask: Bool = false
    @ObservationIgnored private var targetArtAngleProvider: (@MainActor () -> Double)?
    @ObservationIgnored public private(set) var dockStartAngleDegrees: Double = 0
    @ObservationIgnored private var targetArtOwnerToken: UUID?

    @ObservationIgnored private var dockReduceMotion: Bool = false
    @ObservationIgnored private var openDragOriginOffsetY: CGFloat = 0
    @ObservationIgnored private var transitionToken: UInt64 = 0
    @ObservationIgnored private var pendingOpenToken: UInt64?
    @ObservationIgnored private var fallbackSettleTask: Task<Void, Never>?

    // Analytical critically damped spring state for smooth mid-flight re-catch without teleporting.
    @ObservationIgnored private var activeSpringStartTime: TimeInterval?
    @ObservationIgnored private var activeSpringFromOffsetY: Double = 0
    @ObservationIgnored private var activeSpringToOffsetY: Double = 0
    @ObservationIgnored private var activeSpringEffectiveVelocityY: Double = 0

    public init() {}

    public var effectiveTravel: CGFloat {
        travelHeight > 1 ? travelHeight : 852
    }

    public var hasValidMiniArtwork: Bool {
        miniArtOwnerToken != nil && miniArtGlobalFrame.width > 1 && miniArtGlobalFrame.height > 1
    }

    public var hasValidTargetArtwork: Bool {
        targetArtOwnerToken != nil && targetArtRestLocalFrame.width > 1 && targetArtRestLocalFrame.height > 1
    }

    /// Normalized open fraction in `[0, 1]` (`1` = fully open, `0` = fully minimized).
    public var openFraction: Double {
        guard isMounted else { return 0 }
        return NowPlayingSheetMotionMath.openFraction(
            offset: Double(offsetY),
            travel: Double(effectiveTravel)
        )
    }

    public func setDockReduceMotion(_ reduced: Bool) {
        guard dockReduceMotion != reduced else { return }
        dockReduceMotion = reduced
        syncDockFlightState()
    }

    public func reportMiniArtwork(frame: CGRect, cornerRadius: CGFloat, token: UUID) {
        guard frame.width > 1, frame.height > 1,
              frame.origin.x.isFinite, frame.origin.y.isFinite else { return }
        miniArtOwnerToken = token
        miniArtGlobalFrame = frame
        miniArtCornerRadius = cornerRadius
        syncDockFlightState()
    }

    public func clearMiniArtwork(token: UUID) {
        guard miniArtOwnerToken == token else { return }
        miniArtOwnerToken = nil
        miniArtGlobalFrame = .zero
        syncDockFlightState()
    }

    public func reportTargetArtwork(
        restLocalFrame: CGRect,
        cornerRadius: CGFloat,
        landsAt: Double = 1.0,
        usesCustomShapeMask: Bool = false,
        angleProvider: (@MainActor () -> Double)? = nil,
        token: UUID
    ) {
        guard restLocalFrame.width > 1, restLocalFrame.height > 1,
              restLocalFrame.origin.x.isFinite, restLocalFrame.origin.y.isFinite else { return }
        targetArtOwnerToken = token
        // Measured inside the sheet content's own named coordinate space, so this frame is already
        // the exact at-rest (`offsetY == 0`) frame in `NowPlayingSheetHost` local coordinates and
        // stays 100% invariant across 120Hz drags and springs without `-offsetY` subtraction.
        targetArtRestLocalFrame = restLocalFrame
        targetArtCornerRadius = cornerRadius
        targetArtLandsAt = landsAt
        targetArtUsesCustomShapeMask = usesCustomShapeMask
        targetArtAngleProvider = angleProvider
        syncDockFlightState()
    }

    public func clearTargetArtwork(token: UUID) {
        guard targetArtOwnerToken == token else { return }
        targetArtOwnerToken = nil
        targetArtRestLocalFrame = .zero
        targetArtUsesCustomShapeMask = false
        targetArtAngleProvider = nil
        syncDockFlightState()
    }

    private func syncDockFlightState() {
        let shouldFly = isMounted
            && !dockReduceMotion
            && hasValidMiniArtwork
            && hasValidTargetArtwork
            && (isOpening || isClosing || (isDragging && offsetY > 0.5))
        if isDockFlightVisible != shouldFly {
            if shouldFly {
                let rawAngle = targetArtAngleProvider?() ?? 0
                dockStartAngleDegrees = NowPlayingSheetMotionMath.shortestAngleDegrees(rawAngle)
            } else {
                dockStartAngleDegrees = 0
            }
            isDockFlightVisible = shouldFly
        }
        if hidesMiniArtwork != shouldFly {
            hidesMiniArtwork = shouldFly
        }
    }

    private func clearSpringTracking() {
        activeSpringStartTime = nil
    }

    private func recordSpringTracking(from: Double, to: Double, velocityY: Double) {
        let normalizedV = NowPlayingSheetMotionMath.normalizedSpringVelocity(
            velocityY: velocityY,
            from: from,
            to: to
        )
        activeSpringStartTime = Date.timeIntervalSinceReferenceDate
        activeSpringFromOffsetY = from
        activeSpringToOffsetY = to
        activeSpringEffectiveVelocityY = normalizedV * (to - from)
    }

    private func currentPresentationOffsetY() -> CGFloat {
        guard let startTime = activeSpringStartTime else { return offsetY }
        let elapsed = max(0, Date.timeIntervalSinceReferenceDate - startTime)
        let evaluated = NowPlayingSheetMotionMath.criticallyDampedSpringValue(
            from: activeSpringFromOffsetY,
            to: activeSpringToOffsetY,
            velocity: activeSpringEffectiveVelocityY,
            elapsed: elapsed
        )
        return CGFloat(
            NowPlayingSheetMotionMath.clampedInteractiveOffset(
                rawOffset: evaluated,
                travel: Double(effectiveTravel)
            )
        )
    }

    private func snapOffsetWithoutAnimation(_ value: CGFloat) {
        var tx = Transaction(animation: nil)
        tx.disablesAnimations = true
        withTransaction(tx) {
            self.offsetY = value
        }
    }

    public func updateContainerHeight(_ fullHeight: CGFloat) {
        guard fullHeight.isFinite, fullHeight > 1 else { return }
        let previous = travelHeight
        travelHeight = fullHeight
        guard abs(previous - fullHeight) > 0.5 else { return }

        if isDragging {
            openDragOriginOffsetY = min(openDragOriginOffsetY, fullHeight)
            offsetY = min(offsetY, fullHeight)
        } else if isClosing && abs(offsetY - fullHeight) > 0.5 {
            let liveFrom = Double(currentPresentationOffsetY())
            transitionToken &+= 1
            let token = transitionToken
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            recordSpringTracking(from: liveFrom, to: Double(fullHeight), velocityY: 0)
            let anim = Self.slideAnimation(from: liveFrom, to: Double(fullHeight), velocityY: 0)
            withAnimation(anim, completionCriteria: .removed) {
                self.offsetY = fullHeight
            } completion: { [weak self] in
                Task { @MainActor in
                    self?.finishCloseIfCurrent(token: token)
                }
            }
            fallbackSettleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                self?.finishCloseIfCurrent(token: token)
            }
        } else if isMounted && !isExpanded && !isClosing {
            offsetY = fullHeight
        }
    }

    // MARK: - Tap / Programmatic Open

    /// Opens the player sheet with a critically damped spring, or smoothly re-catches it
    /// if tapped while still sliding down (matching Android `PlayerSheetMotion.open()`).
    public func open(reduceMotion: Bool) {
        if isMounted {
            // Check early-return guard BEFORE mutating tokens/tasks so double-taps or deep links
            // while already open/opening never strand an in-flight transition.
            guard isClosing || (!isOpening && (offsetY > 0.5 || !isExpanded)) else { return }
            dockReduceMotion = reduceMotion
            let liveOffset = currentPresentationOffsetY()
            transitionToken &+= 1
            let token = transitionToken
            pendingOpenToken = nil
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            isClosing = false
            isDragging = false
            isExpanded = true
            animateToOpen(
                token: token,
                fromOverride: Double(liveOffset),
                velocityY: 0,
                reduceMotion: reduceMotion
            )
            return
        }

        dockReduceMotion = reduceMotion
        transitionToken &+= 1
        let token = transitionToken
        pendingOpenToken = nil
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        clearSpringTracking()

        isClosing = false
        isDragging = false
        isExpanded = true

        if reduceMotion {
            isOpening = false
            offsetY = 0
            isMounted = true
            syncDockFlightState()
            return
        }

        // Mount off-screen at the bottom edge first; `startPendingOpenAnimationIfNeeded()`
        // fires after the mounted sheet's `.onAppear` commits its first frame so CoreAnimation
        // never coalesces mount and `offsetY = 0` into a single non-animated frame, and so the
        // target artwork anchor is already measured before the dock flight begins.
        isOpening = true
        offsetY = effectiveTravel
        pendingOpenToken = token
        isMounted = true
    }

    /// Called by `NowPlayingSheetHost` from `.onAppear` on the mounted sheet content so the
    /// critically damped open spring begins cleanly after frame 0 is laid out.
    public func startPendingOpenAnimationIfNeeded() {
        guard let token = pendingOpenToken, token == transitionToken, isMounted, !isDragging else {
            return
        }
        pendingOpenToken = nil
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.transitionToken == token, self.isMounted, !self.isDragging else {
                    return
                }
                self.animateToOpen(token: token, velocityY: 0, reduceMotion: self.dockReduceMotion)
            }
        }
    }

    // MARK: - Interactive Pull-Up from MiniPlayer (Android MiniPlayerPull parity)

    /// Begins an interactive upward pull from the MiniPlayer bar (either from closed or re-catching a close).
    /// Returns `true` when accepted, or `false` if the sheet is already fully expanded (preserving active tokens).
    @discardableResult
    public func beginInteractiveOpen(reduceMotion: Bool) -> Bool {
        if !isMounted {
            dockReduceMotion = reduceMotion
            transitionToken &+= 1
            pendingOpenToken = nil
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            isClosing = false
            isOpening = false
            isExpanded = false
            isDragging = true
            offsetY = effectiveTravel
            openDragOriginOffsetY = effectiveTravel
            isMounted = true
            syncDockFlightState()
            return true
        }

        // Check guard BEFORE mutating tokens/tasks so pulling while already open never cancels active settle tasks.
        guard isClosing || !isExpanded || offsetY > 0.5 else { return false }
        dockReduceMotion = reduceMotion
        let liveOffset = currentPresentationOffsetY()
        transitionToken &+= 1
        pendingOpenToken = nil
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        clearSpringTracking()
        isClosing = false
        isOpening = false
        isDragging = true
        snapOffsetWithoutAnimation(liveOffset)
        openDragOriginOffsetY = liveOffset
        syncDockFlightState()
        return true
    }

    /// Tracks the user's upward finger translation (`translationY < 0` upward) 1:1 from the MiniPlayer.
    public func updateInteractiveOpen(translationY: CGFloat) {
        guard isMounted, isDragging else { return }
        let clamped = NowPlayingSheetMotionMath.clampedInteractiveOffset(
            rawOffset: Double(openDragOriginOffsetY + translationY),
            travel: Double(effectiveTravel)
        )
        offsetY = CGFloat(clamped)
        syncDockFlightState()
    }

    /// Settles a MiniPlayer upward pull using instant + average velocity (Android `PlayerSheetMotion.release`).
    public func finishInteractiveOpen(
        velocityY: CGFloat,
        averageVelocityY: CGFloat,
        reduceMotion: Bool
    ) {
        dockReduceMotion = reduceMotion
        guard isMounted else {
            isDragging = false
            syncDockFlightState()
            return
        }
        isDragging = false
        let travel = effectiveTravel
        let clamped = CGFloat(
            NowPlayingSheetMotionMath.clampedInteractiveOffset(
                rawOffset: Double(offsetY),
                travel: Double(travel)
            )
        )
        offsetY = clamped

        let shouldOpen = NowPlayingSheetMotionMath.shouldOpenFromMiniPlayer(
            offset: Double(clamped),
            velocityY: Double(velocityY),
            averageVelocityY: Double(averageVelocityY),
            travel: Double(travel)
        )
        let effectiveSpeed = CGFloat(
            NowPlayingSheetMotionMath.miniPlayerReleaseVelocity(
                velocityY: Double(velocityY),
                averageVelocityY: Double(averageVelocityY)
            )
        )

        if shouldOpen {
            transitionToken &+= 1
            let token = transitionToken
            pendingOpenToken = nil
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            isClosing = false
            isExpanded = true
            animateToOpen(token: token, velocityY: effectiveSpeed, reduceMotion: reduceMotion)
        } else {
            close(animated: !reduceMotion, velocityY: max(0, effectiveSpeed), reduceMotion: reduceMotion)
        }
    }

    // MARK: - Interactive Pull-Down on Now Playing Sheet

    /// Begins an interactive downward pull; cancels any in-flight spring cleanly at its live visual offset.
    public func beginDrag() {
        guard isMounted else { return }
        let liveOffset = currentPresentationOffsetY()
        transitionToken &+= 1
        pendingOpenToken = nil
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        clearSpringTracking()
        isClosing = false
        isOpening = false
        isExpanded = true
        isDragging = true
        if abs(liveOffset - offsetY) > 0.5 {
            snapOffsetWithoutAnimation(liveOffset)
        }
        syncDockFlightState()
    }

    /// Moves the sheet 1:1 with the user's finger (no animation lag).
    public func updateDrag(offset: CGFloat) {
        guard isMounted, isDragging else { return }
        let clamped = NowPlayingSheetMotionMath.clampedInteractiveOffset(
            rawOffset: Double(offset),
            travel: Double(effectiveTravel)
        )
        offsetY = CGFloat(clamped)
        syncDockFlightState()
    }

    /// Settles an interactive drag using release position + vertical velocity (pt/s).
    public func endDrag(offset: CGFloat, velocityY: CGFloat, reduceMotion: Bool) {
        dockReduceMotion = reduceMotion
        guard isMounted else {
            isDragging = false
            syncDockFlightState()
            return
        }
        let travel = effectiveTravel
        let clamped = CGFloat(
            NowPlayingSheetMotionMath.clampedInteractiveOffset(
                rawOffset: Double(offset),
                travel: Double(travel)
            )
        )
        offsetY = clamped
        isDragging = false

        let shouldDismiss = NowPlayingSheetMotionMath.shouldDismiss(
            offset: Double(clamped),
            velocityY: Double(velocityY),
            travel: Double(travel)
        )

        if shouldDismiss {
            close(animated: !reduceMotion, velocityY: velocityY, reduceMotion: reduceMotion)
        } else {
            transitionToken &+= 1
            let token = transitionToken
            pendingOpenToken = nil
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            isClosing = false
            isExpanded = true
            animateToOpen(token: token, velocityY: velocityY, reduceMotion: reduceMotion)
        }
    }

    // MARK: - Programmatic Close & Spring Helpers

    /// Programmatically minimizes the sheet (top pill tap, deep link, or drag dismissal).
    public func close(
        animated: Bool = true,
        velocityY: CGFloat = 0,
        reduceMotion: Bool = false
    ) {
        dockReduceMotion = reduceMotion
        guard isMounted else {
            clearSpringTracking()
            isExpanded = false
            isOpening = false
            isClosing = false
            isDragging = false
            offsetY = 0
            syncDockFlightState()
            return
        }

        let travel = effectiveTravel
        // Guard re-entrant animated close calls while already closing to the same travel target so
        // an in-flight spring completion isn't superseded by a zero-delta restart.
        if isClosing && animated && !reduceMotion && abs(offsetY - travel) < 0.5 {
            return
        }

        let liveFrom = Double(currentPresentationOffsetY())
        transitionToken &+= 1
        let token = transitionToken
        pendingOpenToken = nil
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        clearSpringTracking()
        isDragging = false
        isOpening = false

        if !animated || reduceMotion || abs(Double(travel) - liveFrom) < 1.0 {
            isClosing = false
            isExpanded = false
            isMounted = false
            offsetY = 0
            syncDockFlightState()
            PlayerOrientationController.shared.reset()
            return
        }

        isClosing = true
        isExpanded = false
        syncDockFlightState()

        let clampedVelocity = Double(max(0, velocityY))
        recordSpringTracking(from: liveFrom, to: Double(travel), velocityY: clampedVelocity)
        let anim = Self.slideAnimation(
            from: liveFrom,
            to: Double(travel),
            velocityY: clampedVelocity
        )

        withAnimation(anim, completionCriteria: .removed) {
            self.offsetY = travel
        } completion: { [weak self] in
            Task { @MainActor in
                self?.finishCloseIfCurrent(token: token)
            }
        }

        // Safety fallback in case SwiftUI drops the animation completion during an external interruption.
        fallbackSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.finishCloseIfCurrent(token: token)
        }
    }

    private func animateToOpen(
        token: UInt64,
        fromOverride: Double? = nil,
        velocityY: CGFloat,
        reduceMotion: Bool
    ) {
        let from = fromOverride ?? Double(offsetY)
        if reduceMotion || from < 1.0 {
            clearSpringTracking()
            isOpening = false
            offsetY = 0
            syncDockFlightState()
            return
        }

        isOpening = true
        syncDockFlightState()

        let vel = Double(velocityY)
        recordSpringTracking(from: from, to: 0, velocityY: vel)
        let anim = Self.slideAnimation(
            from: from,
            to: 0,
            velocityY: vel
        )
        withAnimation(anim, completionCriteria: .removed) {
            self.offsetY = 0
        } completion: { [weak self] in
            Task { @MainActor in
                self?.finishOpenIfCurrent(token: token)
            }
        }

        fallbackSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.finishOpenIfCurrent(token: token)
        }
    }

    private func finishOpenIfCurrent(token: UInt64) {
        guard transitionToken == token, isOpening else { return }
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        clearSpringTracking()
        isOpening = false
        offsetY = 0
        syncDockFlightState()
    }

    private func finishCloseIfCurrent(token: UInt64) {
        guard transitionToken == token, isClosing else { return }
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        clearSpringTracking()
        isOpening = false
        isClosing = false
        isExpanded = false
        isDragging = false
        isMounted = false
        offsetY = 0
        syncDockFlightState()
        // Reset orientation only after the dismissal slide has finished so landscape skins
        // glide cleanly off-screen instead of rotating back to portrait mid-close.
        PlayerOrientationController.shared.reset()
    }

    private static func slideAnimation(from: Double, to: Double, velocityY: Double) -> Animation {
        let spring = Spring(
            mass: 1.0,
            stiffness: NowPlayingSheetMotionMath.springStiffness,
            damping: NowPlayingSheetMotionMath.springCriticalDamping
        )
        let normalizedVelocity = NowPlayingSheetMotionMath.normalizedSpringVelocity(
            velocityY: velocityY,
            from: from,
            to: to
        )
        return .interpolatingSpring(spring, initialVelocity: normalizedVelocity)
    }
}

// MARK: - Artwork Dock Target & Custom-Mask Lockstep Crossfade Modifiers

/// Animatable modifier that holds resting custom-masked artwork at `opacity(0)` while the flying
/// cover is traveling (`openFraction <= 0.78`) and crossfades `0 -> 1` in lockstep over `[0.78, 1.0]`.
private struct NowPlayingDockCustomMaskFadeAnimatable: ViewModifier, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat
    let active: Bool

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    func body(content: Content) -> some View {
        let opacity: Double = {
            guard active else { return 1.0 }
            let open = NowPlayingSheetMotionMath.openFraction(
                offset: Double(offsetY),
                travel: Double(travel)
            )
            return NowPlayingSheetMotionMath.dockCustomMaskRestingOpacity(openFraction: open)
        }()
        content.opacity(opacity)
    }
}

/// Bridges `NowPlayingSheetController.offsetY` into `NowPlayingDockCustomMaskFadeAnimatable`
/// without altering wrapped content's structural identity or invalidating parent skin bodies.
private struct NowPlayingDockCustomMaskFadeBridge: ViewModifier {
    let controller: NowPlayingSheetController?
    let active: Bool

    func body(content: Content) -> some View {
        content.modifier(
            NowPlayingDockCustomMaskFadeAnimatable(
                offsetY: controller?.offsetY ?? 0,
                travel: controller?.effectiveTravel ?? 852,
                active: active
            )
        )
    }
}

private enum NowPlayingSheetCoordinateSpace {
    static let content = "ReChordNowPlayingSheetContent"
}

/// Registers an expanded Now Playing cover art view as the landing/takeoff anchor for
/// the interactive MiniPlayer artwork morph, hiding the resting artwork while the flying cover
/// owns it (binary hide for crisp rectangular/circular targets; lockstep crossfade for custom masks).
private struct NowPlayingDockTargetModifier: ViewModifier {
    let cornerRadius: CGFloat
    let landsAt: Double
    let usesCustomShapeMask: Bool
    let targetScale: CGFloat
    let enabled: Bool
    let angleProvider: (@MainActor () -> Double)?

    @Environment(\.nowPlayingSheetController) private var controller
    @State private var anchorToken = UUID()
    @State private var latestMeasuredFrame: CGRect = .zero

    private static func scaledAboutCenter(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard scale.isFinite, scale > 0.01, abs(scale - 1.0) > 0.001 else { return rect }
        let newW = rect.width * scale
        let newH = rect.height * scale
        return CGRect(
            x: rect.midX - newW * 0.5,
            y: rect.midY - newH * 0.5,
            width: newW,
            height: newH
        )
    }

    private func reportCurrentTarget() {
        guard let controller else { return }
        guard enabled, latestMeasuredFrame.width > 1, latestMeasuredFrame.height > 1 else {
            controller.clearTargetArtwork(token: anchorToken)
            return
        }
        let safeScale = (targetScale.isFinite && targetScale > 0.01) ? targetScale : 1.0
        let visualFrame = Self.scaledAboutCenter(latestMeasuredFrame, scale: safeScale)
        controller.reportTargetArtwork(
            restLocalFrame: visualFrame,
            cornerRadius: cornerRadius * safeScale,
            landsAt: landsAt,
            usesCustomShapeMask: usesCustomShapeMask,
            angleProvider: angleProvider,
            token: anchorToken
        )
    }

    func body(content: Content) -> some View {
        let dockVisible = enabled && (controller?.isDockFlightVisible ?? false)
        let binaryHide = dockVisible && !usesCustomShapeMask
        let customMaskFade = dockVisible && usesCustomShapeMask

        content
            .opacity(binaryHide ? 0 : 1)
            .animation(nil, value: binaryHide)
            .modifier(NowPlayingDockCustomMaskFadeBridge(controller: controller, active: customMaskFade))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(NowPlayingSheetCoordinateSpace.content))
            } action: { frame in
                guard frame.width > 1, frame.height > 1,
                      frame.origin.x.isFinite, frame.origin.y.isFinite else { return }
                latestMeasuredFrame = frame
                reportCurrentTarget()
            }
            .onAppear {
                reportCurrentTarget()
            }
            .onChange(of: enabled) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: targetScale) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: cornerRadius) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: landsAt) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: usesCustomShapeMask) { _, _ in
                reportCurrentTarget()
            }
            .onDisappear {
                controller?.clearTargetArtwork(token: anchorToken)
            }
    }
}

/// Applies the custom-mask lockstep dock crossfade to a separate artwork view.
private struct NowPlayingDockCustomMaskArtworkModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.nowPlayingSheetController) private var controller

    func body(content: Content) -> some View {
        let active = enabled && (controller?.isDockFlightVisible ?? false)
        content.modifier(NowPlayingDockCustomMaskFadeBridge(controller: controller, active: active))
    }
}

/// Instant binary hide for a separate artwork view (such as the rotating Vinyl label or Picture Disc
/// whose stationary dock anchor sits outside `TimelineView`) so handoff to the angle-matched flying
/// cover is crisp on Frame 0 with zero `TimelineView` animation cancellation or opacity bleed.
private struct NowPlayingDockHideWhileFlyingModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.nowPlayingSheetController) private var controller

    func body(content: Content) -> some View {
        let hidden = enabled && (controller?.isDockFlightVisible ?? false)
        content
            .opacity(hidden ? 0 : 1)
            .animation(nil, value: hidden)
    }
}

public extension View {
    func nowPlayingDockTarget(
        cornerRadius: CGFloat,
        landsAt: Double = 1.0,
        usesCustomShapeMask: Bool = false,
        targetScale: CGFloat = 1.0,
        enabled: Bool = true,
        angleProvider: (@MainActor () -> Double)? = nil
    ) -> some View {
        modifier(
            NowPlayingDockTargetModifier(
                cornerRadius: cornerRadius,
                landsAt: landsAt,
                usesCustomShapeMask: usesCustomShapeMask,
                targetScale: targetScale,
                enabled: enabled,
                angleProvider: angleProvider
            )
        )
    }

    func nowPlayingDockCustomMaskArtwork(enabled: Bool = true) -> some View {
        modifier(NowPlayingDockCustomMaskArtworkModifier(enabled: enabled))
    }

    func nowPlayingDockHideWhileFlying(enabled: Bool = true) -> some View {
        modifier(NowPlayingDockHideWhileFlyingModifier(enabled: enabled))
    }
}

// MARK: - Full-Screen Edge-Aware Sheet Clip Shape & 120Hz Animatable Layers

/// Clips the sliding Now Playing sheet at the true screen edges (including safe-area bleed)
/// while letting the hosted `NowPlayingView` receive genuine, unmodified window `safeAreaInsets`.
private struct NowPlayingSheetClipShape: Shape {
    var cornerRadius: CGFloat
    var safeAreaInsets: EdgeInsets
    var isRTL: Bool = false

    var animatableData: CGFloat {
        get { cornerRadius }
        set { cornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let leftInset = isRTL ? safeAreaInsets.trailing : safeAreaInsets.leading
        let rightInset = isRTL ? safeAreaInsets.leading : safeAreaInsets.trailing
        let expanded = CGRect(
            x: rect.minX - leftInset,
            y: rect.minY - safeAreaInsets.top,
            width: rect.width + leftInset + rightInset,
            height: rect.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
        let r = max(0, min(cornerRadius, min(expanded.width, expanded.height) * 0.5))
        if r <= 0.1 {
            return Path(expanded)
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: r,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: r,
            style: .continuous
        )
        .path(in: expanded)
    }
}

/// Drives offset, top corner detachment, backing shadow, and dock fade together at 60/120Hz
/// via `Animatable` so `NowPlayingView.body` is never invalidated during drags or springs.
private struct NowPlayingSheetPresentationModifier: ViewModifier, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat
    let safeAreaInsets: EdgeInsets
    let size: CGSize
    let dockActive: Bool

    @Environment(\.layoutDirection) private var layoutDirection

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    func body(content: Content) -> some View {
        let cornerRadius = CGFloat(
            NowPlayingSheetMotionMath.detachedCornerRadius(
                offset: Double(offsetY),
                travel: Double(travel)
            )
        )
        let detachFraction = min(
            1.0,
            max(0.0, Double(cornerRadius) / NowPlayingSheetMotionMath.maxDetachedCornerRadius)
        )
        let sheetShape = NowPlayingSheetClipShape(
            cornerRadius: cornerRadius,
            safeAreaInsets: safeAreaInsets,
            isRTL: layoutDirection == .rightToLeft
        )
        let sheetOpacity: Double = {
            guard dockActive else { return 1.0 }
            let open = NowPlayingSheetMotionMath.openFraction(
                offset: Double(offsetY),
                travel: Double(travel)
            )
            return NowPlayingSheetMotionMath.dockSheetOpacity(openFraction: open)
        }()

        ZStack {
            // Lightweight backing shadow shape avoids offscreen alpha-shadow passes on live Canvas/video content.
            if detachFraction > 0.01 {
                sheetShape
                    .fill(Color.black)
                    .shadow(
                        color: .black.opacity(0.32 * detachFraction),
                        radius: 18,
                        y: -4
                    )
                    .allowsHitTesting(false)
            }

            content
                .clipShape(sheetShape)
        }
        .frame(width: size.width, height: size.height)
        .opacity(sheetOpacity)
    }
}

/// Drives the dim scrim behind the sliding player at 60/120Hz across both drags and springs.
private struct NowPlayingSheetScrimView: View, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    var body: some View {
        let alpha = NowPlayingSheetMotionMath.scrimOpacity(
            offset: Double(offsetY),
            travel: Double(travel)
        )
        Color.black.opacity(alpha)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Isolated child view reading `controller.offsetY` for the dim scrim without invalidating `NowPlayingSheetHost.body`.
private struct NowPlayingSheetScrimHost: View {
    let controller: NowPlayingSheetController
    let travel: CGFloat

    var body: some View {
        NowPlayingSheetScrimView(
            offsetY: controller.offsetY,
            travel: travel
        )
    }
}

/// Isolated child container reading `controller.offsetY` & `controller.isDockFlightVisible`
/// so `NowPlayingSheetHost.body` and `content()` (`NowPlayingView.body`) stay completely
/// un-invalidated during 120Hz drags and springs.
private struct NowPlayingSheetPresentedContainer<Content: View>: View {
    let controller: NowPlayingSheetController
    let travel: CGFloat
    let safeAreaInsets: EdgeInsets
    let size: CGSize
    let content: Content

    var body: some View {
        content
            .modifier(
                NowPlayingSheetPresentationModifier(
                    offsetY: controller.offsetY,
                    travel: travel,
                    safeAreaInsets: safeAreaInsets,
                    size: size,
                    dockActive: controller.isDockFlightVisible
                )
            )
            .offset(y: controller.offsetY)
            .allowsHitTesting(!controller.isClosing)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .onAppear {
                controller.startPendingOpenAnimationIfNeeded()
            }
    }
}

/// Zero-flash flying cover image that synchronously falls back to any already-resident RAM bitmap
/// (`1024 -> 512 -> 256`, e.g. the MiniPlayer's cached thumbnail) on Frame 0 while decoding `1024px`
/// off the main thread, and renders a proportionally scaled `music.note` placeholder for artless tracks.
private struct DockFlyingCoverImage: View {
    let song: Song?

    @Environment(\.rechordSquareVideoThumbnails) private var squareVideoThumbnails
    @Environment(\.rechordArtworkReloadNonce) private var artworkReloadNonce
    @State private var highResImage: CGImage?
    @State private var loadedKey: String = ""

    private var requestKey: String {
        "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.thumbnailURL?.absoluteString ?? "")|\(artworkReloadNonce)"
    }

    var body: some View {
        let key = requestKey
        let syncExact = ArtworkCache.shared.cachedThumbnailSync(
            forAudioURL: song?.localURL,
            remoteURL: song?.thumbnailURL,
            maxPixelSize: 1024,
            allowSmallerFallback: false
        )
        let displayedImage: CGImage? = {
            if let syncExact { return syncExact }
            if loadedKey == key, let highResImage { return highResImage }
            return ArtworkCache.shared.cachedThumbnailSync(
                forAudioURL: song?.localURL,
                remoteURL: song?.thumbnailURL,
                maxPixelSize: 1024,
                allowSmallerFallback: true
            )
        }()
        let useWidescreenVideoFit = (!squareVideoThumbnails && song?.isVideo == true)
        let hasArtSource = song?.localURL != nil || song?.thumbnailURL != nil

        ZStack {
            Rectangle()
                .fill(useWidescreenVideoFit ? Color.black.opacity(0.88) : Color(white: 0.14))

            if let displayedImage {
                if useWidescreenVideoFit {
                    Color.clear
                        .overlay {
                            Image(decorative: displayedImage, scale: 1.0)
                                .resizable()
                                .scaledToFit()
                        }
                        .clipped()
                } else {
                    Color.clear
                        .overlay {
                            Image(decorative: displayedImage, scale: 1.0)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                }
            } else {
                GeometryReader { g in
                    Image(systemName: "music.note")
                        .font(.system(size: max(13, min(g.size.width, g.size.height) * 0.34), weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: key) {
            if let syncExact {
                highResImage = syncExact
                loadedKey = key
                return
            }
            guard hasArtSource else {
                highResImage = nil
                loadedKey = key
                return
            }
            let loaded = await ArtworkCache.shared.thumbnail(
                forAudioURL: song?.localURL,
                remoteURL: song?.thumbnailURL,
                maxPixelSize: 1024
            )
            guard !Task.isCancelled else { return }
            highResImage = loaded
            loadedKey = key
        }
    }
}

/// Morphs the album cover smoothly between the MiniPlayer thumbnail and the Now Playing cover art
/// across every frame of interactive drags and critically damped springs (Android `PlayerDock` +
/// Apple Music parity).
private struct NowPlayingDockFlightOverlay: View, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat
    let isVisible: Bool
    let hostGlobalOrigin: CGPoint
    let miniGlobalFrame: CGRect
    let miniCornerRadius: CGFloat
    let targetRestLocalFrame: CGRect
    let targetCornerRadius: CGFloat
    let landsAt: Double
    let usesCustomShapeMask: Bool
    let startAngleDegrees: Double
    let song: Song?

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    var body: some View {
        let openFraction = NowPlayingSheetMotionMath.openFraction(
            offset: Double(offsetY),
            travel: Double(travel)
        )
        let t = NowPlayingSheetMotionMath.dockArtworkFlightProgress(
            openFraction: openFraction,
            landsAt: landsAt
        )
        let hasValidRects = isVisible
            && song != nil
            && miniGlobalFrame.width > 1 && miniGlobalFrame.height > 1
            && targetRestLocalFrame.width > 1 && targetRestLocalFrame.height > 1
        let miniLocal = miniGlobalFrame.offsetBy(dx: -hostGlobalOrigin.x, dy: -hostGlobalOrigin.y)
        let clampedTargetOffsetY = CGFloat(
            NowPlayingSheetMotionMath.dockClampedTargetOffsetY(
                offsetY: Double(offsetY),
                targetRestMaxY: Double(targetRestLocalFrame.maxY),
                miniMaxY: Double(miniLocal.maxY)
            )
        )
        let liveTarget = targetRestLocalFrame.offsetBy(dx: 0, dy: clampedTargetOffsetY)
        let x = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.minX),
            to: Double(liveTarget.minX),
            progress: t
        )
        let y = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.minY),
            to: Double(liveTarget.minY),
            progress: t
        )
        let w = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.width),
            to: Double(liveTarget.width),
            progress: t
        )
        let h = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.height),
            to: Double(liveTarget.height),
            progress: t
        )
        let corner = CGFloat(
            NowPlayingSheetMotionMath.dockInterpolate(
                from: Double(miniCornerRadius),
                to: Double(targetCornerRadius),
                progress: t
            )
        )
        let rotationDeg = NowPlayingSheetMotionMath.dockCoverRotationDegrees(
            startAngleDegrees: startAngleDegrees,
            openFraction: openFraction
        )
        let safeW = max(1, CGFloat(w))
        let safeH = max(1, CGFloat(h))
        let localCenterX = CGFloat(x) + safeW * 0.5
        let localCenterY = CGFloat(y) + safeH * 0.5
        let shadowAlpha = 0.28 * sin(Double.pi * min(1.0, max(0.0, openFraction)))
        let coverOpacity = usesCustomShapeMask
            ? NowPlayingSheetMotionMath.dockCustomMaskCoverOpacity(openFraction: openFraction)
            : 1.0

        ZStack {
            if hasValidRects && coverOpacity > 0.005 {
                DockFlyingCoverImage(song: song)
                    .frame(width: safeW, height: safeH)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                    .rotationEffect(.degrees(rotationDeg))
                    .shadow(color: .black.opacity(shadowAlpha * coverOpacity), radius: 14, y: 6)
                    .opacity(coverOpacity)
                    .position(x: localCenterX, y: localCenterY)
                    .transition(.identity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// Isolated child view reading `controller.offsetY` for the flying artwork overlay.
private struct NowPlayingDockFlightHost: View {
    let controller: NowPlayingSheetController
    let travel: CGFloat
    let hostGlobalOrigin: CGPoint
    let song: Song?

    var body: some View {
        NowPlayingDockFlightOverlay(
            offsetY: controller.offsetY,
            travel: travel,
            isVisible: controller.isDockFlightVisible,
            hostGlobalOrigin: hostGlobalOrigin,
            miniGlobalFrame: controller.miniArtGlobalFrame,
            miniCornerRadius: controller.miniArtCornerRadius,
            targetRestLocalFrame: controller.targetArtRestLocalFrame,
            targetCornerRadius: controller.targetArtCornerRadius,
            landsAt: controller.targetArtLandsAt,
            usesCustomShapeMask: controller.targetArtUsesCustomShapeMask,
            startAngleDegrees: controller.dockStartAngleDegrees,
            song: song
        )
    }
}

// MARK: - Interactive Sheet Host Overlay

/// Interactive full-screen overlay host layered directly above `rootTabShell` on iOS.
/// Reads ONLY boundary flags (`isMounted`, `isClosing`) in `body` so `content()` is never
/// re-invoked at 120Hz during interactive drags or spring transitions.
public struct NowPlayingSheetHost<Content: View>: View {
    public let controller: NowPlayingSheetController
    public let song: Song?
    public let reduceMotion: Bool
    public let content: () -> Content

    public init(
        controller: NowPlayingSheetController,
        song: Song? = nil,
        reduceMotion: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.controller = controller
        self.song = song
        self.reduceMotion = reduceMotion
        self.content = content
    }

    public var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let fullHeight = geo.size.height + safe.top + safe.bottom
            let travel = fullHeight > 1 ? fullHeight : controller.effectiveTravel

            ZStack {
                if controller.isMounted {
                    NowPlayingSheetScrimHost(
                        controller: controller,
                        travel: travel
                    )

                    NowPlayingSheetPresentedContainer(
                        controller: controller,
                        travel: travel,
                        safeAreaInsets: safe,
                        size: geo.size,
                        content: content()
                            .environment(\.nowPlayingSheetSafeAreaInsets, safe)
                            .environment(\.nowPlayingSheetController, controller)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .coordinateSpace(name: NowPlayingSheetCoordinateSpace.content)
                    )

                    NowPlayingDockFlightHost(
                        controller: controller,
                        travel: travel,
                        hostGlobalOrigin: geo.frame(in: .global).origin,
                        song: song
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                controller.setDockReduceMotion(reduceMotion)
                controller.updateContainerHeight(fullHeight)
            }
            .onChange(of: fullHeight) { _, newHeight in
                controller.updateContainerHeight(newHeight)
            }
            .onChange(of: reduceMotion) { _, newReduced in
                controller.setDockReduceMotion(newReduced)
            }
        }
        .allowsHitTesting(controller.isMounted && !controller.isClosing)
    }
}
