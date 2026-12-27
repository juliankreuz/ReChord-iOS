// ReChordCore — Pure math and gesture arbitration for the interactive Now Playing sheet
// (Android PlayerSheetMotion.kt + AppShellState.kt parity).
// Zero UIKit/SwiftUI dependencies so every threshold, velocity rule, scrim curve,
// and axis-lock invariant is directly unit-tested in ReChordCoreTests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Latched gesture axis for a single touch sequence on the Now Playing sheet.
public enum NowPlayingSheetDragAxis: Equatable, Sendable {
    case undecided
    case dismiss
    case rejected
}

/// Latched gesture axis for a single touch sequence on the MiniPlayer bar
/// (matches Android `MiniPlayer.kt` unified `miniPlayerGestures`).
public enum MiniPlayerDragAxis: Equatable, Sendable {
    case undecided
    case pullUp
    case trackSwipe
    case rejected
}

/// Pure motion, threshold, and visual interpolation helpers for Now Playing sheet presentation.
public enum NowPlayingSheetMotionMath: Sendable {
    /// Release fling velocity threshold in pt/s (matches Android `PLAYER_PULL_FLING_VELOCITY = 400.dp`).
    public static let flingVelocityThreshold: Double = 400.0

    /// Minimum downward travel (pt) required before a downward flick triggers dismissal,
    /// preventing accidental dismiss on micro-taps with noisy release velocity.
    public static let minimumFlickOffset: Double = 24.0

    /// Maximum dim scrim opacity behind the player sheet when fully expanded
    /// (matches Android `PLAYER_SCRIM_ALPHA = 0.32f`).
    public static let maxScrimAlpha: Double = 0.32

    /// Critically damped spring stiffness (matches Android `SLIDE_STIFFNESS = 195f`).
    public static let springStiffness: Double = 195.0

    /// Critical damping (`2 * sqrt(stiffness)`) so open, close, and snap-back never bounce.
    public static let springCriticalDamping: Double = 2.0 * springStiffness.squareRoot()

    /// Approximate perceptual response duration of the critically damped spring (`2*pi / sqrt(k)`).
    public static let springResponseSeconds: Double = (2.0 * Double.pi) / springStiffness.squareRoot()

    /// Touch slop (pt) for body/stage drags before latching vertical dismiss vs horizontal/other gestures.
    public static let bodyTouchSlop: Double = 10.0

    /// Touch slop (pt) for drags started directly on the top drag handle pill or compact pane header.
    public static let handleTouchSlop: Double = 6.0

    /// Vertical-to-horizontal dominance ratio required on the main stage/body so horizontal
    /// track-skip swipes and diagonal scrubs never hijack into sheet dismissal.
    public static let bodyVerticalDominanceRatio: Double = 1.25

    /// Slightly more forgiving dominance ratio when dragging directly from the top pull handle pill.
    public static let handleVerticalDominanceRatio: Double = 0.85

    /// Maximum top corner radius (pt) as the full-screen player detaches from the top edge while pulling down.
    public static let maxDetachedCornerRadius: Double = 32.0

    /// Travel distance (pt) over which the top corner radius eases from `0` to `maxDetachedCornerRadius`.
    public static let cornerDetachDistance: Double = 44.0

    /// Resting top pull pill dimensions (matches `UI-SWIFTUI-RULES.md`: `36 × 4.5 pt`).
    public static let pillRestWidth: Double = 36.0
    public static let pillActiveWidth: Double = 44.0
    public static let pillHeight: Double = 4.5

    /// Sanitizes container travel height in points.
    public static func sanitizedTravel(_ travel: Double) -> Double {
        guard travel.isFinite, travel > 0 else { return 0 }
        return travel
    }

    /// Clamps raw finger translation to `[0, travel]` for crisp 1:1 tracking with no upward over-pull.
    public static func clampedInteractiveOffset(rawOffset: Double, travel: Double) -> Double {
        let safeTravel = sanitizedTravel(travel)
        guard rawOffset.isFinite else { return 0 }
        if safeTravel <= 0 { return max(0, rawOffset) }
        return min(safeTravel, max(0, rawOffset))
    }

    /// Normalized open fraction in `[0, 1]` where `1` is fully expanded (`offset == 0`)
    /// and `0` is fully minimized (`offset >= travel`). Matches Android `PlayerDock.openFraction()`.
    public static func openFraction(offset: Double, travel: Double) -> Double {
        let safeTravel = sanitizedTravel(travel)
        guard safeTravel > 0, offset.isFinite else { return 0 }
        if offset <= 0.5 { return 1.0 }
        return min(1.0, max(0.0, 1.0 - (offset / safeTravel)))
    }

    /// Progressive dark scrim opacity behind the sliding player so the underlying screen
    /// becomes smoothly visible as the user pulls down.
    public static func scrimOpacity(offset: Double, travel: Double) -> Double {
        maxScrimAlpha * openFraction(offset: offset, travel: travel)
    }

    /// Smooth top corner radius (`0` at rest so full-bleed artwork stays edge-to-edge,
    /// easing up to `maxDetachedCornerRadius` as the player pulls down from the top edge).
    public static func detachedCornerRadius(
        offset: Double,
        travel: Double,
        maxCornerRadius: Double = maxDetachedCornerRadius
    ) -> Double {
        guard offset.isFinite, offset > 0.5, maxCornerRadius.isFinite, maxCornerRadius > 0 else {
            return 0
        }
        let safeTravel = sanitizedTravel(travel)
        let ramp = safeTravel > 0 ? min(cornerDetachDistance, safeTravel * 0.15) : cornerDetachDistance
        guard ramp > 0 else { return maxCornerRadius }
        let t = min(1.0, max(0.0, offset / ramp))
        // Smooth ease-out curve for crisp visual detachment from the screen edge.
        let eased = 1.0 - (1.0 - t) * (1.0 - t)
        return maxCornerRadius * eased
    }

    /// Visual highlight progress in `[0, 1]` for the top pull pill while interactively dragging downward.
    public static func pillPullProgress(offset: Double, isDragging: Bool) -> Double {
        guard isDragging, offset.isFinite, offset > 0 else { return 0 }
        return min(1.0, max(0.0, offset / 72.0))
    }

    /// Interpolated top pull pill width (`36 pt` at rest -> `44 pt` while pulling down).
    public static func pillWidth(offset: Double, isDragging: Bool, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return pillRestWidth }
        let t = pillPullProgress(offset: offset, isDragging: isDragging)
        return pillRestWidth + (pillActiveWidth - pillRestWidth) * t
    }

    /// Interpolated top pull pill opacity (`0.28` at rest -> `0.62` while actively pulling down).
    public static func pillOpacity(offset: Double, isDragging: Bool, reduceMotion: Bool) -> Double {
        let base = 0.28
        if !isDragging { return base }
        let t = reduceMotion ? 1.0 : pillPullProgress(offset: offset, isDragging: true)
        return base + (0.62 - base) * max(0.35, t)
    }

    /// Positional dismissal threshold in points for slow/zero-velocity releases:
    /// scales proportionally with viewport height so both portrait (~213 pt on 852 pt iPhone)
    /// and compact landscape (~100 pt on 393 pt height) feel natural.
    public static func dismissDistanceThreshold(travel: Double) -> Double {
        let safeTravel = sanitizedTravel(travel)
        guard safeTravel > 0 else { return 120.0 }
        return min(220.0, max(100.0, safeTravel * 0.25))
    }

    /// Resolves whether a touch gesture should latch into sheet dismissal, stay undecided, or be rejected.
    /// Once latched to `.dismiss` or `.rejected`, callers hold that state for the remainder of the gesture.
    public static func resolveDragAxis(
        dx: Double,
        dy: Double,
        startedOnHandle: Bool
    ) -> NowPlayingSheetDragAxis {
        guard dx.isFinite, dy.isFinite else { return .undecided }
        let slop = startedOnHandle ? handleTouchSlop : bodyTouchSlop
        let distance = hypot(dx, dy)
        guard distance >= slop else { return .undecided }

        let dominance = startedOnHandle ? handleVerticalDominanceRatio : bodyVerticalDominanceRatio
        if dy > 0 && dy >= abs(dx) * dominance {
            return .dismiss
        }
        return .rejected
    }

    /// Decides whether releasing the sheet at `offset` with vertical velocity `velocityY` (pt/s,
    /// positive downward, negative upward) should finish minimizing (`true`) or spring back open (`false`).
    public static func shouldDismiss(
        offset: Double,
        velocityY: Double,
        travel: Double
    ) -> Bool {
        let safeTravel = sanitizedTravel(travel)
        let clampedOffset = clampedInteractiveOffset(rawOffset: offset, travel: safeTravel)
        let safeVelocity = velocityY.isFinite ? velocityY : 0

        // Fast upward flick cancels dismissal even past the positional threshold (Android parity).
        if safeVelocity <= -flingVelocityThreshold {
            return false
        }
        // Fast downward flick dismisses smoothly once the user has clearly moved downward.
        if safeVelocity >= flingVelocityThreshold && clampedOffset >= minimumFlickOffset {
            return true
        }
        // Otherwise decide by positional threshold.
        return clampedOffset >= dismissDistanceThreshold(travel: safeTravel)
    }

    /// Computes a safe normalized initial velocity for SwiftUI's `Animation.interpolatingSpring`,
    /// where unit velocity is defined as `delta / totalDistance` per second.
    public static func normalizedSpringVelocity(
        velocityY: Double,
        from: Double,
        to: Double
    ) -> Double {
        guard velocityY.isFinite, from.isFinite, to.isFinite else { return 0 }
        let delta = to - from
        guard abs(delta) >= 1.0 else { return 0 }
        let normalized = velocityY / delta
        // Only carry momentum in the direction of the target, capped to avoid extreme spring spikes.
        return min(18.0, max(0.0, normalized))
    }

    // MARK: - MiniPlayer Pull-Up & Horizontal Track Swipe (Android MiniPlayer.kt parity)

    /// Touch slop (pt) for MiniPlayer drags before latching pull-up vs horizontal track swipe.
    public static let miniPlayerTouchSlop: Double = 8.0

    /// Horizontal-to-vertical bias when pulling up from the bottom MiniPlayer bar
    /// (matches Android `PULL_BIAS = 1.5f` — steeper than ~34° above horizontal is a pull-up).
    public static let miniPlayerPullBias: Double = 1.5

    /// Horizontal drag distance (pt) on the MiniPlayer required to skip next/previous on release
    /// (matches Android `TRACK_SWIPE_THRESHOLD = 72.dp`).
    public static let miniPlayerTrackSwipeThreshold: Double = 72.0

    /// Rubber-band lift ease distance and initial rate for the MiniPlayer bar under an upward pull
    /// (matches Android `PULL_LIFT_EASE = 72.dp` and `PULL_LIFT_RATE = 0.5f`).
    public static let miniPlayerPullLiftEase: Double = 72.0
    public static let miniPlayerPullLiftRate: Double = 0.5

    /// Resolves whether a touch drag on the MiniPlayer bar should latch into upward sheet pull,
    /// horizontal track skip, remain undecided, or be rejected.
    public static func resolveMiniPlayerDragAxis(
        dx: Double,
        dy: Double,
        canPullUp: Bool
    ) -> MiniPlayerDragAxis {
        guard dx.isFinite, dy.isFinite else { return .undecided }
        guard hypot(dx, dy) >= miniPlayerTouchSlop else { return .undecided }
        let isPullUp = dy < 0 && abs(dx) < (-dy) * miniPlayerPullBias
        if isPullUp {
            return canPullUp ? .pullUp : .rejected
        }
        if abs(dx) >= abs(dy) {
            return .trackSwipe
        }
        return .rejected
    }

    /// Exact Android rubber-band bar rise (`PULL_LIFT_RATE * 2 * ease * (sqrt(1 + pulled / ease) - 1)`).
    public static func miniPlayerPullLift(
        pulled: Double,
        ease: Double = miniPlayerPullLiftEase
    ) -> Double {
        guard pulled.isFinite, ease.isFinite, pulled > 0, ease > 0 else { return 0 }
        return miniPlayerPullLiftRate * 2.0 * ease * ((1.0 + pulled / ease).squareRoot() - 1.0)
    }

    /// Decides whether releasing an upward MiniPlayer pull at `offset` should expand Now Playing (`true`)
    /// or return it to the bar (`false`). Instant release flicks always win over earlier average velocity
    /// so an explicit downward cancel flick cancels open even after a fast initial upward pull; when the
    /// final touch sample has low velocity, falls back to the post-latch average velocity before falling
    /// back to Apple-standard one-handed distance threshold.
    public static func shouldOpenFromMiniPlayer(
        offset: Double,
        velocityY: Double,
        averageVelocityY: Double,
        travel: Double
    ) -> Bool {
        let safeTravel = sanitizedTravel(travel)
        let clampedOffset = clampedInteractiveOffset(rawOffset: offset, travel: safeTravel)
        let safeInstant = velocityY.isFinite ? velocityY : 0
        let safeAverage = averageVelocityY.isFinite ? averageVelocityY : 0

        if abs(safeInstant) >= flingVelocityThreshold {
            return safeInstant < 0
        }
        if abs(safeAverage) >= flingVelocityThreshold {
            return safeAverage < 0
        }
        let pulledUp = max(0, safeTravel - clampedOffset)
        return pulledUp >= dismissDistanceThreshold(travel: safeTravel)
    }

    /// Picks the release velocity consistent with `shouldOpenFromMiniPlayer` so the settling spring
    /// carries the decisive flick velocity without letting stale average velocity fight a cancel flick.
    public static func miniPlayerReleaseVelocity(
        velocityY: Double,
        averageVelocityY: Double
    ) -> Double {
        let safeInstant = velocityY.isFinite ? velocityY : 0
        let safeAverage = averageVelocityY.isFinite ? averageVelocityY : 0
        if abs(safeInstant) >= flingVelocityThreshold {
            return safeInstant
        }
        if abs(safeAverage) >= flingVelocityThreshold {
            return safeAverage
        }
        return safeInstant
    }

    /// Evaluates the exact analytical position of a critically damped spring (`mass = 1`, `damping = 2 * sqrt(k)`)
    /// after `elapsed` seconds, used to catch mid-flight close/open springs at their live visual position
    /// without teleporting to the model target.
    public static func criticallyDampedSpringValue(
        from: Double,
        to: Double,
        velocity: Double,
        stiffness: Double = springStiffness,
        elapsed: Double
    ) -> Double {
        guard from.isFinite, to.isFinite else { return 0 }
        guard elapsed.isFinite, elapsed > 0 else { return from }
        guard stiffness.isFinite, stiffness > 0 else { return to }
        let safeVelocity = velocity.isFinite ? velocity : 0
        let omega = stiffness.squareRoot()
        let x0 = from - to
        let exponent = -omega * elapsed
        // Guard underflow for long elapsed times
        guard exponent > -60.0 else { return to }
        let value = to + (x0 + (safeVelocity + omega * x0) * elapsed) * exp(exponent)
        let low = min(from, to)
        let high = max(from, to)
        return min(high, max(low, value))
    }

    // MARK: - Artwork Dock Flight & Sheet Fade (Android PlayerDock.kt parity)

    /// Lead-out fraction where the rest of the sheet finishes fading slightly before the flying cover lands.
    public static let dockFadeLead: Double = 0.12

    /// Early landing fraction for circular platter/speaker artwork (matches Android `REEL_COVER_LANDS = 0.85f`).
    public static let dockReelCoverLandsAt: Double = 0.85

    /// Open-fraction start point for lockstep crossfade between the flying cover and custom-masked hero art
    /// (`Default` full-bleed feather, `Poster` curved rim, `Vinyl` spinning center label).
    public static let dockCustomMaskCrossfadeStart: Double = 0.78

    /// Cubic ease-out flight progress (`1 - (1 - f)^3`) matching Android `PlayerDock.artworkInFlight`.
    public static func dockArtworkFlightProgress(
        openFraction: Double,
        landsAt: Double = 1.0
    ) -> Double {
        guard openFraction.isFinite, landsAt.isFinite, landsAt > 0 else { return 0 }
        let f = min(1.0, max(0.0, openFraction / landsAt))
        let inv = 1.0 - f
        return 1.0 - inv * inv * inv
    }

    /// Progressive sheet chrome opacity during artwork dock flight so the cover lands cleanly onto the bar.
    public static func dockSheetOpacity(openFraction: Double) -> Double {
        guard openFraction.isFinite else { return 0 }
        let denom = max(0.001, 1.0 - dockFadeLead)
        return min(1.0, max(0.0, (openFraction - dockFadeLead) / denom))
    }

    /// Flying cover opacity on `usesCustomShapeMask` skins (`1` while flying, fading `1 -> 0` over `[0.78, 1.0]`).
    public static func dockCustomMaskCoverOpacity(openFraction: Double) -> Double {
        guard openFraction.isFinite else { return 0 }
        let clamped = min(1.0, max(0.0, openFraction))
        if clamped <= dockCustomMaskCrossfadeStart { return 1.0 }
        let span = max(0.001, 1.0 - dockCustomMaskCrossfadeStart)
        return min(1.0, max(0.0, (1.0 - clamped) / span))
    }

    /// Resting artwork opacity on `usesCustomShapeMask` skins (`0` while flying, fading `0 -> 1` in exact
    /// lockstep with `dockCustomMaskCoverOpacity` over `[0.78, 1.0]` so zero double-artwork ghosting occurs).
    public static func dockCustomMaskRestingOpacity(openFraction: Double) -> Double {
        guard openFraction.isFinite else { return 1.0 }
        return 1.0 - dockCustomMaskCoverOpacity(openFraction: openFraction)
    }

    /// Clamps the sheet's downward translation contribution to the flying dock target so the
    /// morphing cover stays 100% locked to the sliding sheet near open (including the entire
    /// `[0.78, 1.0]` custom-mask crossfade window) while never dipping below the MiniPlayer bar
    /// onto the iOS floating tab bar as the sheet slides off-screen.
    public static func dockClampedTargetOffsetY(
        offsetY: Double,
        targetRestMaxY: Double,
        miniMaxY: Double
    ) -> Double {
        guard offsetY.isFinite, targetRestMaxY.isFinite, miniMaxY.isFinite else { return 0 }
        let maxShift = max(0.0, miniMaxY - targetRestMaxY)
        return min(max(0.0, offsetY), maxShift)
    }

    /// Linear scalar interpolation helper used for frame/corner dock flight.
    public static func dockInterpolate(from: Double, to: Double, progress: Double) -> Double {
        guard from.isFinite, to.isFinite, progress.isFinite else { return to }
        let t = min(1.0, max(0.0, progress))
        return from + (to - from) * t
    }

    /// Normalizes any angle in degrees into the shortest signed turn `[-180, 180)`
    /// (matching Android `AlternateNowPlaying.kt` `DockCoverRotation.shortest`).
    public static func shortestAngleDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        var wrapped = (degrees + 180.0).truncatingRemainder(dividingBy: 360.0)
        if wrapped < 0 {
            wrapped += 360.0
        }
        let signed = wrapped - 180.0
        return signed == 0 ? 0 : signed
    }

    /// Computes the flying cover's rotation in degrees as it unwinds smoothly from the vinyl
    /// platter's snapshotted spin angle (`openFraction == 1`) back to upright (`0°`, `openFraction == 0`).
    public static func dockCoverRotationDegrees(
        startAngleDegrees: Double,
        openFraction: Double
    ) -> Double {
        guard startAngleDegrees.isFinite, openFraction.isFinite else { return 0 }
        let f = min(1.0, max(0.0, openFraction))
        let result = shortestAngleDegrees(startAngleDegrees) * f
        return result == 0 ? 0 : result
    }

    /// Smooth scale factor `[0, 1]` for the Vinyl center spindle hole during MiniPlayer <-> Now Playing
    /// dock flight. Stays collapsed (`0`) while docked in the square MiniPlayer thumbnail, opens smoothly
    /// as the artwork lifts away from the dock (`[0.06, 0.42]`), and remains full-proportion (`1`) across
    /// the circular vinyl flight while `liveSpindleDiameter` scales continuously with the flying disc.
    public static func dockVinylSpindleScale(openFraction: Double) -> Double {
        guard openFraction.isFinite else { return 0 }
        let t = min(1.0, max(0.0, (openFraction - 0.06) / 0.36))
        return t * t * (3.0 - 2.0 * t)
    }

    /// Smooth opacity `[0, 1]` for the Vinyl center spindle hole during dock flight, staying fully
    /// visible across the circular portion of the flight (`openFraction >= 0.32`) and fading cleanly
    /// to `0` as the cover settles into the square MiniPlayer thumbnail.
    public static func dockVinylSpindleOpacity(openFraction: Double) -> Double {
        guard openFraction.isFinite else { return 0 }
        let t = min(1.0, max(0.0, (openFraction - 0.04) / 0.28))
        return t * t * (3.0 - 2.0 * t)
    }

    // MARK: - System Interruption & Foreground Recovery

    /// Target settled state for `NowPlayingSheetController` when a system interruption
    /// (backgrounding, app switcher, audio interruption, or cancelled gesture) occurs.
    public enum InterruptionResolution: Equatable, Sendable {
        case noOp
        case unmountClosed
        case snapOpen
    }

    /// Decides how to reconcile a mounted Now Playing sheet after backgrounding or a system
    /// interruption so an invisible/stranded sheet never blocks restoring from the MiniPlayer.
    public static func interruptionResolution(
        isMounted: Bool,
        isExpanded: Bool,
        isOpening: Bool,
        isClosing: Bool,
        isDragging: Bool,
        hasPendingOpen: Bool,
        offset: Double,
        travel: Double
    ) -> InterruptionResolution {
        guard isMounted else { return .noOp }
        let safeTravel = sanitizedTravel(travel)
        let clampedOffset = clampedInteractiveOffset(rawOffset: offset, travel: safeTravel)

        if isClosing || !isExpanded || hasPendingOpen {
            return .unmountClosed
        }
        if isDragging || isOpening {
            if safeTravel > 0 && clampedOffset >= safeTravel * 0.5 {
                return .unmountClosed
            }
            return .snapOpen
        }
        if safeTravel > 0 && clampedOffset >= safeTravel * 0.5 {
            return .unmountClosed
        }
        return clampedOffset > 0.5 ? .snapOpen : .noOp
    }
}
