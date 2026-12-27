// Interactive Now Playing sheet motion controller (pull-up, pull-down & artwork dock geometry).
import CoreGraphics
import Observation
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import SwiftUI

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
    @ObservationIgnored public private(set) var targetArtSpindleDiameter: CGFloat = 0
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

    /// Whether the presented sheet content should intercept touches.
    /// Never blocks the MiniPlayer underneath when closed, closing, or visually faded out
    /// at the bottom edge waiting for an open animation to begin.
    public var shouldAcceptHitTesting: Bool {
        guard isMounted, !isClosing else { return false }
        if isDragging { return true }
        if isExpanded && !isOpening { return true }
        return openFraction > NowPlayingSheetMotionMath.dockFadeLead
    }

    /// Reconciles any in-flight drag, pending open, or mid-flight spring after backgrounding,
    /// app-switcher interruption, or an audio-session interruption so a stranded invisible sheet
    /// can never block restoring from the MiniPlayer.
    public func reconcileAfterSystemInterruption() {
        let liveOffset = isMounted ? currentPresentationOffsetY() : offsetY
        let resolution = NowPlayingSheetMotionMath.interruptionResolution(
            isMounted: isMounted,
            isExpanded: isExpanded,
            isOpening: isOpening,
            isClosing: isClosing,
            isDragging: isDragging,
            hasPendingOpen: pendingOpenToken != nil,
            offset: Double(liveOffset),
            travel: Double(effectiveTravel)
        )
        switch resolution {
        case .noOp:
            if !isMounted {
                clearSpringTracking()
                pendingOpenToken = nil
                fallbackSettleTask?.cancel()
                fallbackSettleTask = nil
                isOpening = false
                isClosing = false
                isDragging = false
                isExpanded = false
                offsetY = 0
                syncDockFlightState()
            }
        case .unmountClosed:
            transitionToken &+= 1
            pendingOpenToken = nil
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            isOpening = false
            isClosing = false
            isDragging = false
            isExpanded = false
            isMounted = false
            snapOffsetWithoutAnimation(0)
            syncDockFlightState()
            PlayerOrientationController.shared.reset()
        case .snapOpen:
            transitionToken &+= 1
            pendingOpenToken = nil
            fallbackSettleTask?.cancel()
            fallbackSettleTask = nil
            clearSpringTracking()
            isOpening = false
            isClosing = false
            isDragging = false
            isExpanded = true
            snapOffsetWithoutAnimation(0)
            syncDockFlightState()
        }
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
        spindleDiameter: CGFloat = 0,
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
        targetArtSpindleDiameter = spindleDiameter.isFinite ? max(0, spindleDiameter) : 0
        targetArtAngleProvider = angleProvider
        syncDockFlightState()
    }

    public func clearTargetArtwork(token: UUID) {
        guard targetArtOwnerToken == token else { return }
        targetArtOwnerToken = nil
        targetArtRestLocalFrame = .zero
        targetArtUsesCustomShapeMask = false
        targetArtSpindleDiameter = 0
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
        } else if isMounted && !isExpanded && !isClosing && !isOpening && !isDragging {
            isMounted = false
            offsetY = 0
            syncDockFlightState()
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
            // while already open/opening never strand an in-flight transition. Still allow recovery
            // if a prior mount's pending open animation never started (`pendingOpenToken != nil`).
            guard isClosing || pendingOpenToken != nil || (!isOpening && (offsetY > 0.5 || !isExpanded)) else { return }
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
        // Arm the settle guard immediately so a dropped `.onAppear` (e.g. backgrounding mid-mount)
        // can never strand `isOpening == true` with the sheet invisible off-screen.
        fallbackSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            self?.finishOpenIfCurrent(token: token)
        }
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
        guard isMounted, isDragging else {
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
        guard isMounted, isDragging else {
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
        fallbackSettleTask?.cancel()
        fallbackSettleTask = nil
        let from = fromOverride ?? Double(offsetY)
        if reduceMotion || from < 1.0 {
            clearSpringTracking()
            pendingOpenToken = nil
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
        pendingOpenToken = nil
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
