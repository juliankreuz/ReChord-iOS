import Foundation
import ReChordCore

/// Frame-by-frame angular integrator for Tape Deck supply reel, take-up reel, and guide rollers.
/// Driven by linear tape velocity `v` so `omega = v / r_pack(progress)`. Never snaps to 0° on pause
/// and never multiplies wall-clock timestamps by time-varying pack radii!
public struct TapeDeckPhysics: Sendable, Equatable {
    public var supplyAngleDeg: Double
    public var takeUpAngleDeg: Double
    public var rollerAngleDeg: Double
    /// Cumulative linear tape travel in reel radii (drives moving specular glints & pinch roller hub).
    public var tapeTravelRadii: Double
    /// Current linear tape speed in normalized points/sec (0 when stopped).
    public var linearSpeed: Double

    /// Nominal linear tape speed in normalized units/sec (scaled by `geometry.radius`),
    /// aligned with Android `REEL_BASE_DEG_PER_SEC = 34°/s` at full pack (`0.90 * r * 34°/s ≈ 0.534 r/s`).
    public static let nominalLinearSpeedFactor: Double = 0.54

    public var isMoving: Bool {
        abs(linearSpeed) > 0.05
    }

    public init(
        supplyAngleDeg: Double = 0,
        takeUpAngleDeg: Double = 0,
        rollerAngleDeg: Double = 0,
        tapeTravelRadii: Double = 0,
        linearSpeed: Double = 0
    ) {
        self.supplyAngleDeg = supplyAngleDeg
        self.takeUpAngleDeg = takeUpAngleDeg
        self.rollerAngleDeg = rollerAngleDeg
        self.tapeTravelRadii = tapeTravelRadii
        self.linearSpeed = linearSpeed
    }

    /// Integrates one frame `dt` (seconds) with realistic capstan motor inertia.
    public mutating func step(
        dt: Double,
        isPlaying: Bool,
        isScrubbing: Bool,
        progress: Double,
        geometry: TapeReelsGeometry
    ) {
        let clampedDt = max(0, min(0.1, dt))
        guard clampedDt > 0, geometry.radius > 1 else { return }

        let targetSpeed = (isPlaying && !isScrubbing) ? (geometry.radius * Self.nominalLinearSpeedFactor) : 0.0
        // Smooth motor spin-up (~0.24s tau) and coast-down (~0.30s tau) matching Android feel.
        let tau = targetSpeed > linearSpeed ? 0.24 : 0.30
        let alpha = 1.0 - exp(-clampedDt / tau)
        linearSpeed += (targetSpeed - linearSpeed) * alpha
        if abs(linearSpeed) < 0.05 && targetSpeed == 0 {
            linearSpeed = 0
        }

        let tapeTravel = linearSpeed * clampedDt
        guard abs(tapeTravel) > 1e-6 else { return }

        let supplyR = max(geometry.hubRadius, geometry.packRadius(fraction: 1.0 - progress))
        let takeUpR = max(geometry.hubRadius, geometry.packRadius(fraction: progress))
        let rollerR = max(2.0, geometry.rollerRadius)

        // Both reels rotate counter-clockwise while paying tape forward from supply to take-up.
        let sign: Double = -1.0
        let radToDeg = 180.0 / .pi
        supplyAngleDeg = (supplyAngleDeg + sign * (tapeTravel / supplyR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        takeUpAngleDeg = (takeUpAngleDeg + sign * (tapeTravel / takeUpR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        rollerAngleDeg = (rollerAngleDeg - sign * (tapeTravel / rollerR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        tapeTravelRadii += tapeTravel / geometry.radius
        // Keep `tapeTravelRadii` bounded so floating-point precision never degrades over multi-hour sessions.
        // Period of specular glint is `0.22 + 0.33 = 0.55` reel radii; 5500.0 is an exact multiple of 0.55.
        if abs(tapeTravelRadii) > 5500.0 {
            tapeTravelRadii = tapeTravelRadii.truncatingRemainder(dividingBy: 5500.0)
        }
    }

    /// Applies an interactive rotational scrub delta (radians) directly to both reels, rollers, and tape glints.
    public mutating func applyScrubDelta(radians: Double, progress: Double, geometry: TapeReelsGeometry) {
        guard geometry.radius > 1 else { return }
        let supplyR = max(geometry.hubRadius, geometry.packRadius(fraction: 1.0 - progress))
        let takeUpR = max(geometry.hubRadius, geometry.packRadius(fraction: progress))
        let rollerR = max(2.0, geometry.rollerRadius)
        let avgR = (supplyR + takeUpR) * 0.5
        let travel = radians * avgR
        let radToDeg = 180.0 / .pi
        supplyAngleDeg = (supplyAngleDeg + (travel / supplyR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        takeUpAngleDeg = (takeUpAngleDeg + (travel / takeUpR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        rollerAngleDeg = (rollerAngleDeg - (travel / rollerR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        // Negative radians = CCW = forward tape motion (increasing travel).
        tapeTravelRadii -= travel / geometry.radius
        if abs(tapeTravelRadii) > 5500.0 {
            tapeTravelRadii = tapeTravelRadii.truncatingRemainder(dividingBy: 5500.0)
        }
    }
}

/// Which reel the user touched for rotational scrubbing.
public enum TouchedTapeReel: Sendable, Equatable {
    case supply
    case takeUp
}

/// Exact Android `TapeDeck.kt` rotational reel scrub arbitration (`reelAt`, `turnsReel`, `ReelScrubState`).
public struct TapeReelScrubSession: Sendable, Equatable {
    /// Horizontal drag ratio above which a touch is treated as a track-skip swipe instead of turning a reel.
    public static let swipeSlopeThreshold: Double = 1.3
    /// Full track scrub per N revolutions of the finger around the reel center.
    public static let revolutionsPerFullTrack: Double = 3.0

    public let reel: TouchedTapeReel
    public let reelCenter: SkinPoint
    public var lastAngleRad: Double
    public var accumulatedRadians: Double
    public let startProgress: Double
    public var currentProgress: Double

    public init(reel: TouchedTapeReel, reelCenter: SkinPoint, touchPoint: SkinPoint, startProgress: Double) {
        self.reel = reel
        self.reelCenter = reelCenter
        self.lastAngleRad = atan2(touchPoint.y - reelCenter.y, touchPoint.x - reelCenter.x)
        self.accumulatedRadians = 0
        self.startProgress = max(0, min(1, startProgress))
        self.currentProgress = self.startProgress
    }

    /// Hit-tests which reel (if any) contains `point`.
    public static func reelAt(point: SkinPoint, geometry: TapeReelsGeometry) -> (TouchedTapeReel, SkinPoint)? {
        let hitRadius = geometry.radius * 1.08
        let dSupply = point.distance(to: geometry.supply)
        let dTakeUp = point.distance(to: geometry.takeUp)
        if dSupply <= hitRadius && dSupply <= dTakeUp {
            return (.supply, geometry.supply)
        }
        if dTakeUp <= hitRadius {
            return (.takeUp, geometry.takeUp)
        }
        return nil
    }

    /// Returns true if a drag delta from `touchPoint` around `reelCenter` is tangential enough to spin the reel
    /// rather than a straight horizontal track-skip swipe (`SWIPE_SLOPE = 1.3`).
    public static func turnsReel(
        delta: SkinPoint,
        touchPoint: SkinPoint,
        reelCenter: SkinPoint
    ) -> Bool {
        let dist = delta.length
        guard dist > 2.0 else { return false }
        let radial = touchPoint - reelCenter
        let rLen = radial.length
        guard rLen > 12.0 else { return false }

        // Tangent unit vector at touchPoint
        let tangent = SkinPoint(x: -radial.y / rLen, y: radial.x / rLen)
        let tangentMag = abs(delta.dot(tangent))
        let radialMag = abs(delta.dot(radial / rLen))

        // If the gesture is strongly horizontal AND mostly straight across the screen (not near top/bottom rim),
        // yield to `AlternateTrackSwipe`.
        let horizontalDominance = abs(delta.x) / max(1e-3, abs(delta.y))
        let radialVerticality = abs(radial.y) / rLen
        if horizontalDominance > swipeSlopeThreshold && radialVerticality < 0.55 {
            return false
        }
        return tangentMag >= radialMag * 0.65
    }

    /// Updates scrub session with a new pointer location and returns `(newProgress, deltaRadians)`.
    public mutating func update(touchPoint: SkinPoint) -> (progress: Double, deltaRadians: Double) {
        let dy = touchPoint.y - reelCenter.y
        let dx = touchPoint.x - reelCenter.x
        guard dy.isFinite, dx.isFinite else { return (currentProgress, 0.0) }
        let angle = atan2(dy, dx)
        guard angle.isFinite else { return (currentProgress, 0.0) }
        let rawDelta = angle - lastAngleRad
        guard rawDelta.isFinite else { return (currentProgress, 0.0) }
        let twoPi = 2.0 * .pi
        var delta = rawDelta.truncatingRemainder(dividingBy: twoPi)
        if delta > .pi { delta -= twoPi }
        if delta < -.pi { delta += twoPi }
        lastAngleRad = angle
        accumulatedRadians += delta

        // Counter-clockwise (-delta) advances playback forward (matches tape travel direction);
        // clockwise (+delta) rewinds.
        let totalSpanRad = twoPi * Self.revolutionsPerFullTrack
        let next = ReChordSafeMath.clampedFinite(startProgress - accumulatedRadians / totalSpanRad, min: 0.0, max: 1.0, default: currentProgress)
        currentProgress = next
        return (next, delta)
    }
}
