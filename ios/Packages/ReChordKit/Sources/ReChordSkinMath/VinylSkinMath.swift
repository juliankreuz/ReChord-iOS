// ReChordCore — Pure deterministic geometry, physics, and gesture math for
// Vinyl, Poster, and Tape Deck Now Playing skins (Android parity).
// Zero UIKit/SwiftUI dependencies so every invariant is unit-testable in ReChordCoreTests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Lightweight 2D point for pure geometry calculations independent of CoreGraphics.
public struct SkinPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = SkinPoint(x: 0, y: 0)

    public static func + (lhs: SkinPoint, rhs: SkinPoint) -> SkinPoint {
        SkinPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    public static func - (lhs: SkinPoint, rhs: SkinPoint) -> SkinPoint {
        SkinPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
    }

    public static func * (lhs: SkinPoint, rhs: Double) -> SkinPoint {
        SkinPoint(x: lhs.x * rhs, y: lhs.y * rhs)
    }

    public static func / (lhs: SkinPoint, rhs: Double) -> SkinPoint {
        guard abs(rhs) > 1e-9 else { return .zero }
        return SkinPoint(x: lhs.x / rhs, y: lhs.y / rhs)
    }

    public var length: Double {
        (x * x + y * y).squareRoot()
    }

    public func distance(to other: SkinPoint) -> Double {
        (self - other).length
    }

    public func dot(_ other: SkinPoint) -> Double {
        x * other.x + y * other.y
    }
}

public struct SkinSize: Sendable, Equatable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = max(0, width)
        self.height = max(0, height)
    }
}

// MARK: - 1. Vinyl Platter Physics & Tonearm Geometry

/// Turntable platter inertia accumulator.
/// Never resets phase to 0° when pausing; smoothly ramps angular speed up/down
/// like a real direct-drive turntable motor.
public struct VinylPlatterPhysics: Sendable, Equatable {
    /// Accumulated platter rotation in degrees (monotonically increasing).
    public var angleDegrees: Double
    /// Current angular speed in degrees per second.
    public var angularVelocityDegPerSec: Double

    /// Exact Android `VinylRecord.kt` `VINYL_SPIN_DEG_PER_SEC = 28f` (one revolution every ~12.86 s).
    public static let nominalVelocityDegPerSec: Double = 28.0

    public init(angleDegrees: Double = 0, angularVelocityDegPerSec: Double = 0) {
        self.angleDegrees = angleDegrees
        self.angularVelocityDegPerSec = angularVelocityDegPerSec
    }

    /// Advances platter rotation by `dt` seconds with exponential motor spin-up/coast-down inertia.
    @discardableResult
    public mutating func step(dt: Double, isPlaying: Bool, isScrubbing: Bool = false) -> Double {
        let clampedDt = max(0, min(0.1, dt))
        guard clampedDt > 0 else { return angleDegrees }

        let targetVelocity: Double = (isPlaying && !isScrubbing) ? Self.nominalVelocityDegPerSec : 0.0
        // Matches Android `VinylRecord.kt` 260ms spin-up / 230ms coast-down cadence and settles cleanly to 0 Hz.
        let tau = targetVelocity > angularVelocityDegPerSec ? 0.14 : 0.18
        let alpha = 1.0 - exp(-clampedDt / tau)
        angularVelocityDegPerSec += (targetVelocity - angularVelocityDegPerSec) * alpha
        if abs(angularVelocityDegPerSec) < 0.05 && targetVelocity == 0 {
            angularVelocityDegPerSec = 0
        }
        angleDegrees = (angleDegrees + angularVelocityDegPerSec * clampedDt).truncatingRemainder(dividingBy: 36000.0)
        return angleDegrees
    }
}

/// Exact Vinyl platter + tonearm geometry matching Android `VinylRecord.kt`.
public struct VinylTonearmGeometry: Sendable, Equatable {
    public let platterCenter: SkinPoint
    public let platterRadius: Double
    public let labelRadius: Double
    public let outerGrooveRadius: Double
    public let innerGrooveRadius: Double
    public let pivot: SkinPoint
    public let armLength: Double
    /// Angle (radians from +X axis, screen coords where +Y is down) at progress = 0 (outer groove).
    public let outerGrooveAngleRad: Double
    /// Angle (radians) at progress = 1 (inner run-out groove).
    public let innerGrooveAngleRad: Double
    /// Rest angle slightly outside the outer rim (progress = -0.08).
    public let restAngleRad: Double

    /// Exact Android `VinylRecord.kt` `RecordGeometry` proportions (`RECORD_WIDTH_FRACTION` / `RECORD_HEIGHT_FRACTION`).
    public static let recordWidthFraction: Double = 0.703
    public static let recordHeightFraction: Double = 0.446

    public init(
        stageSize: SkinSize,
        landscape: Bool,
        fullDisc: Bool,
        mountTopInset: Double = 0,
        maxDiscBottom: Double? = nil
    ) {
        let w = max(1, stageSize.width)
        let h = max(1, stageSize.height)
        let topInset = max(0, mountTopInset)

        let rawRadius: Double
        if landscape {
            // Exact Android VinylRecord.kt RecordGeometry landscape proportions:
            // fullDisc shows the whole record cleanly beside the controls;
            // cropped mode shows the enlarged close-up record cropped off the leading edge.
            rawRadius = fullDisc ? min(h * 0.48, w * 0.44) : min(h * 0.56, w * 0.62)
        } else {
            let widthFraction = fullDisc ? 0.405 : Self.recordWidthFraction
            let base = min(w * widthFraction, h * Self.recordHeightFraction)
            if let maxDiscBottom, maxDiscBottom > 0 {
                rawRadius = min(base, maxDiscBottom * 0.5)
            } else {
                rawRadius = base
            }
        }
        let r = max(1.0, rawRadius)
        self.platterRadius = r

        let unit = r / Self.recordWidthFraction
        let reach = max(1.0, r * ((landscape || fullDisc) ? 1.24 : 1.39))
        self.armLength = reach

        // Exact Android VinylRecord.kt RecordGeometry proportions (51.6% album label, 56.5%..95.2% grooves).
        self.labelRadius = r * 0.516
        self.outerGrooveRadius = r * 0.952
        self.innerGrooveRadius = r * 0.565

        if fullDisc {
            // Whole-disc placement matching Android RecordGeometry `beside` (landscape whole-disc + previews).
            let center = SkinPoint(
                x: r + max(4.0, w * 0.025),
                y: landscape ? h * 0.50 : r
            )
            self.platterCenter = center
            self.pivot = SkinPoint(
                x: min(center.x + r * 1.11, w - unit * 0.09),
                y: max(center.y - r * 0.62, max(topInset, 12.0) + unit * 0.08)
            )
        } else if landscape {
            // Exact Android RecordGeometry landscape cropped close-up disc with natural 1.24x tonearm reach.
            let pivotY = min(h * 0.35, max(h * 0.14, topInset + unit * 0.088))
            let pivotPt = SkinPoint(x: w * 0.89, y: pivotY)
            self.pivot = pivotPt
            let centerY = h * 0.50
            let vertical = centerY - pivotY
            let maxDistance = max(0.0, reach + innerGrooveRadius - r * 0.02)
            let maxHorizontal = max(0.0, maxDistance * maxDistance - vertical * vertical).squareRoot()
            self.platterCenter = SkinPoint(x: max(w * 0.16, pivotPt.x - maxHorizontal), y: centerY)
        } else {
            // Portrait cropped close-up disc matching Android RecordGeometry:
            // top edge starts at y = 0 (`center.y = r`), cropped off the left edge, reaching down to `maxDiscBottom`.
            let pivotY = min(r * 1.6, max(w * 0.125, topInset + unit * 0.088))
            let pivotPt = SkinPoint(x: w * 0.895, y: pivotY)
            self.pivot = pivotPt
            let vertical = r - pivotY
            let maxDistance = max(0.0, reach + innerGrooveRadius - r * 0.02)
            let maxHorizontal = max(0.0, maxDistance * maxDistance - vertical * vertical).squareRoot()
            self.platterCenter = SkinPoint(x: max(w * 0.163, pivotPt.x - maxHorizontal), y: r)
        }

        // Solve circle-circle intersections between the arm arc (center=pivot, r=armLength)
        // and the outer/inner groove circles (center=platterCenter, r=grooveRadius).
        self.outerGrooveAngleRad = Self.stylusAngle(
            pivot: pivot,
            armLength: reach,
            platterCenter: platterCenter,
            grooveRadius: outerGrooveRadius,
            fallback: 1.78
        )
        self.innerGrooveAngleRad = Self.stylusAngle(
            pivot: pivot,
            armLength: reach,
            platterCenter: platterCenter,
            grooveRadius: innerGrooveRadius,
            fallback: 2.34
        )
        let sweep = innerGrooveAngleRad - outerGrooveAngleRad
        self.restAngleRad = outerGrooveAngleRad - sweep * 0.14
    }

    /// Computes tonearm angle (radians) for normalized progress in `[-0.14, 1.0]`.
    public func armAngleRad(forProgress progress: Double) -> Double {
        let clamped = max(-0.14, min(1.0, progress))
        if clamped < 0 {
            let t = clamped / -0.14
            return outerGrooveAngleRad + (restAngleRad - outerGrooveAngleRad) * t
        }
        return outerGrooveAngleRad + (innerGrooveAngleRad - outerGrooveAngleRad) * clamped
    }

    /// Stylus tip location for a given progress.
    public func stylusPoint(forProgress progress: Double) -> SkinPoint {
        let theta = armAngleRad(forProgress: progress)
        return SkinPoint(
            x: pivot.x + cos(theta) * armLength,
            y: pivot.y + sin(theta) * armLength
        )
    }

    /// Converts a user touch point to normalized progress `[0, 1]` using the angle from the tonearm pivot.
    public func progress(forTouchPoint point: SkinPoint) -> Double {
        let dx = point.x - pivot.x
        let dy = point.y - pivot.y
        var angle = atan2(dy, dx)
        if angle < 0 { angle += 2.0 * .pi }
        let span = innerGrooveAngleRad - outerGrooveAngleRad
        guard abs(span) > 1e-4 else { return 0 }
        let raw = (angle - outerGrooveAngleRad) / span
        return max(0, min(1, raw))
    }

    /// Computes relative scrub progress from a touch-down anchor so touching the headshell never
    /// snaps/jumps playback position before the finger actually moves.
    public func relativeProgress(
        startingProgress: Double,
        anchorPoint: SkinPoint,
        currentPoint: SkinPoint
    ) -> Double {
        let a0 = rawAngleRad(for: anchorPoint)
        let a1 = rawAngleRad(for: currentPoint)
        var delta = a1 - a0
        if delta > .pi { delta -= 2.0 * .pi }
        if delta < -.pi { delta += 2.0 * .pi }
        let span = innerGrooveAngleRad - outerGrooveAngleRad
        guard abs(span) > 1e-4 else { return max(0, min(1, startingProgress)) }
        return max(0, min(1, startingProgress + delta / span))
    }

    private func rawAngleRad(for point: SkinPoint) -> Double {
        let dx = point.x - pivot.x
        let dy = point.y - pivot.y
        var angle = atan2(dy, dx)
        if angle < 0 { angle += 2.0 * .pi }
        return angle
    }

    /// Returns true only when a touch lands on the headshell/stylus region of the tonearm
    /// (`t ∈ [0.72, 1.0]` with a comfortable 40pt stylus halo), matching Android's mistouch
    /// prevention so upper-arm or disc swipes never accidentally grab the tonearm.
    public func isInTonearmScrubZone(point: SkinPoint, currentProgress: Double, tolerance: Double = 40.0) -> Bool {
        let tip = stylusPoint(forProgress: currentProgress)
        if point.distance(to: tip) <= tolerance {
            return true
        }
        // Restrict shaft hit-testing to the headshell & lower neck (0.72...1.0) so disc swipes
        // near the pivot or mid-platter cannot misfire tonearm scrubbing.
        let seg = tip - pivot
        let segLenSq = seg.dot(seg)
        if segLenSq > 1e-6 {
            let t = max(0.72, min(1.0, (point - pivot).dot(seg) / segLenSq))
            let closest = pivot + seg * t
            if point.distance(to: closest) <= tolerance * 0.72 {
                return true
            }
        }
        return false
    }

    private static func stylusAngle(
        pivot: SkinPoint,
        armLength: Double,
        platterCenter: SkinPoint,
        grooveRadius: Double,
        fallback: Double
    ) -> Double {
        let d = pivot.distance(to: platterCenter)
        guard d > 1e-4 else { return fallback }
        let cosAlpha = (armLength * armLength + d * d - grooveRadius * grooveRadius) / (2.0 * armLength * d)
        let clampedCos = max(-1.0, min(1.0, cosAlpha))
        let alpha = acos(clampedCos)
        // Base vector from pivot toward platterCenter (points down-left, angle ~ 2.4 rad)
        var base = atan2(platterCenter.y - pivot.y, platterCenter.x - pivot.x)
        if base < 0 { base += 2.0 * .pi }
        // Subtracting alpha places the stylus on the lower-right playable side of the platter
        let candidate = base - alpha
        return candidate
    }
}

// MARK: - 7. Vinyl Physical Disc-Swap Choreography Math (Android AlternateTrackSwipe.kt + VinylRecord.kt Parity)

/// Deterministic transform & timing constants for physical Vinyl disc lifting, swapping, and dropping.
public enum VinylDiscSwapMath: Sendable {
    /// Portrait horizontal disc-to-disc travel stride (Android `AlternateNowPlaying.kt` `1.64f`).
    public static let portraitStrideFactor: Double = 1.64
    /// Landscape horizontal disc-to-disc travel stride (Android `AlternateNowPlaying.kt` `1.06f`).
    public static let landscapeStrideFactor: Double = 1.06
    /// Maximum vertical lift height when a record is raised off the spindle (`36pt`, Android `36.dp`).
    public static let liftHeightPt: Double = 36.0
    /// Scale boost at full lift height (`+5%`, Android `1f + elev * 0.05f`).
    public static let liftScaleBoost: Double = 0.05
    /// Beat 1 duration: tonearm lifts & clears while outgoing disc rises off the spindle (`90 ms`).
    public static let liftDurationMs: Int = 90
    /// Beat 2 duration: outgoing disc slides away while incoming disc slides over the spindle (`230 ms`).
    public static let slideDurationMs: Int = 230
    /// External track-jump tonearm clearance hold (`70 ms`).
    public static let externalClearMs: Int = 70
    /// Beat 4a duration: tonearm glides from resting edge (`-0.10`) onto the groove (`180 ms`).
    public static let armGlideDurationMs: Int = 180
    /// Beat 4b duration: needle lowers onto the groove (`85 ms`).
    public static let armSeatDurationMs: Int = 85

    /// Resolved 2D visual transform for a disc at `dropElevation ∈ [0, 1]` and horizontal `slotOffset`.
    public struct DiscTransform: Sendable, Equatable {
        public let translationX: Double
        public let translationY: Double
        public let scale: Double
        public let shadowAlpha: Double
        public let shadowScale: Double
        public let shadowShiftX: Double
        public let shadowShiftY: Double
        public let sheenAlpha: Double
    }

    /// Computes physical lift, scale, horizontal travel, and dynamic drop-shadow parameters
    /// matching Android `VinylRecord.kt` (`dropElevation`).
    public static func discTransform(
        slot: Int,
        normalizedOffset: Double,
        stageWidth: Double,
        platterRadius: Double,
        landscape: Bool,
        dropElevation: Double
    ) -> DiscTransform {
        let elev = min(1.0, max(0.0, dropElevation))
        let strideFactor = landscape ? landscapeStrideFactor : portraitStrideFactor
        let tx = (Double(slot) + normalizedOffset) * max(1.0, stageWidth) * strideFactor
        let ty = -elev * liftHeightPt
        let scale = 1.0 + elev * liftScaleBoost
        let shadowAlpha = 1.0 - 0.32 * elev
        let shadowScale = 1.0 + 0.09 * elev
        let shadowShiftX = platterRadius * 0.042 * elev
        let shadowShiftY = platterRadius * 0.075 * elev
        let sheenAlpha = elev > 0.05 ? max(0.0, 1.0 - (elev - 0.05) * 2.5) : 1.0
        return DiscTransform(
            translationX: tx,
            translationY: ty,
            scale: scale,
            shadowAlpha: shadowAlpha,
            shadowScale: shadowScale,
            shadowShiftX: shadowShiftX,
            shadowShiftY: shadowShiftY,
            sheenAlpha: sheenAlpha
        )
    }

    /// Computes interactive swipe lift elevation (`[0, 1]`) for the active disc during horizontal dragging
    /// (Android `AlternateTrackSwipe.kt`: `max(incomingDrop, min(1, abs(offset) * 1.6))`).
    public static func currentDropElevation(
        incomingDrop: Double,
        outgoingLift: Double,
        swipeNormalizedOffset: Double
    ) -> Double {
        let swipeLift = min(1.0, abs(swipeNormalizedOffset) * 1.6)
        return min(1.0, max(0.0, max(max(incomingDrop, outgoingLift), swipeLift)))
    }
}

/// Pure, analytical, vsync-locked 4-beat Vinyl disc-swap choreography timeline.
/// Eliminates `Task.sleep` inter-beat gaps, `withAnimation` vs. `TimelineView` contention,
/// and Frame-0 flashes by computing exact platter, lift, and tonearm positions at any elapsed time `t`.
public struct VinylDiscSwapTimeline: Sendable, Equatable {
    public static let dropDurationSeconds: Double = 0.280

    public struct Frame: Sendable, Equatable {
        public let outgoingVisible: Bool
        public let outgoingSlot: Int
        public let outgoingLift: Double
        public let carouselOffset: Double
        public let incomingDrop: Double
        public let armTripProgress: Double
        public let armLift: Double
        public let recordLanded: Bool
        public let armSeated: Bool
        public let isFinished: Bool
    }

    public let direction: Int
    public let outgoingSlot: Int
    public let startOffset: Double
    public let initialArmLift: Double
    public let liftEnd: Double
    public let slideEnd: Double
    public let dropEnd: Double
    public let armGlideEnd: Double
    public let totalDuration: Double
    public let isDragContinuation: Bool

    public init(direction: Int, initialDragNorm: Double? = nil, initialArmLift: Double = 0.0) {
        self.direction = direction
        self.initialArmLift = min(1.0, max(0.0, initialArmLift))
        let dropSec = Self.dropDurationSeconds
        let glideSec = Double(VinylDiscSwapMath.armGlideDurationMs) / 1000.0
        let seatSec = Double(VinylDiscSwapMath.armSeatDurationMs) / 1000.0

        if direction != 0 {
            self.outgoingSlot = direction < 0 ? -1 : 1
            if let dragNorm = initialDragNorm {
                let clampedDrag = max(-1.0, min(1.0, dragNorm))
                let startOff = -Double(direction) + clampedDrag
                let remainingFraction = max(0.35, min(1.0, abs(startOff)))
                let slideSec = (Double(VinylDiscSwapMath.slideDurationMs) / 1000.0) * remainingFraction
                self.startOffset = startOff
                self.isDragContinuation = true
                self.liftEnd = 0.0
                self.slideEnd = slideSec
                self.dropEnd = slideSec + dropSec
                self.armGlideEnd = self.dropEnd + glideSec
                self.totalDuration = self.armGlideEnd + seatSec
            } else {
                let liftSec = Double(VinylDiscSwapMath.liftDurationMs) / 1000.0
                let slideSec = Double(VinylDiscSwapMath.slideDurationMs) / 1000.0
                self.startOffset = -Double(direction)
                self.isDragContinuation = false
                self.liftEnd = liftSec
                self.slideEnd = liftSec + slideSec
                self.dropEnd = self.slideEnd + dropSec
                self.armGlideEnd = self.dropEnd + glideSec
                self.totalDuration = self.armGlideEnd + seatSec
            }
        } else {
            let clearSec = Double(VinylDiscSwapMath.externalClearMs) / 1000.0
            self.outgoingSlot = 0
            self.startOffset = 0.0
            self.isDragContinuation = false
            self.liftEnd = clearSec
            self.slideEnd = clearSec
            self.dropEnd = clearSec + dropSec
            self.armGlideEnd = self.dropEnd + glideSec
            self.totalDuration = self.armGlideEnd + seatSec
        }
    }

    public func sample(elapsed rawElapsed: Double) -> Frame {
        let t = max(0.0, rawElapsed)
        if t >= totalDuration {
            return Frame(
                outgoingVisible: false,
                outgoingSlot: outgoingSlot,
                outgoingLift: 1.0,
                carouselOffset: 0.0,
                incomingDrop: 0.0,
                armTripProgress: 1.0,
                armLift: 0.0,
                recordLanded: true,
                armSeated: true,
                isFinished: true
            )
        }

        // External track jump (no horizontal slide)
        if direction == 0 {
            if t < liftEnd {
                let u = liftEnd > 0 ? t / liftEnd : 1.0
                let lift = initialArmLift + (1.0 - initialArmLift) * Self.smoothstep(min(1.0, u * 1.6))
                return Frame(
                    outgoingVisible: false,
                    outgoingSlot: 0,
                    outgoingLift: 0.0,
                    carouselOffset: 0.0,
                    incomingDrop: 1.0,
                    armTripProgress: 1.0 - Self.smoothstep(u),
                    armLift: lift,
                    recordLanded: false,
                    armSeated: false,
                    isFinished: false
                )
            }
        } else {
            // Directional swap: Beat 1 (Lift)
            if t < liftEnd {
                let u = liftEnd > 0 ? t / liftEnd : 1.0
                let eased = Self.smoothstep(u)
                let lift = initialArmLift + (1.0 - initialArmLift) * Self.smoothstep(min(1.0, u * 1.6))
                return Frame(
                    outgoingVisible: true,
                    outgoingSlot: outgoingSlot,
                    outgoingLift: eased,
                    carouselOffset: startOffset,
                    incomingDrop: 1.0,
                    armTripProgress: 1.0 - eased,
                    armLift: lift,
                    recordLanded: false,
                    armSeated: false,
                    isFinished: false
                )
            }

            // Directional swap: Beat 2 (Dual-Disc Slide)
            if t < slideEnd {
                let span = max(1e-6, slideEnd - liftEnd)
                let u = (t - liftEnd) / span
                let progress = isDragContinuation ? Self.easeOutCubic(u) : Self.smoothstep(u)
                let armTrip: Double
                if isDragContinuation {
                    armTrip = 1.0 - Self.smoothstep(min(1.0, t / 0.090))
                } else {
                    armTrip = 0.0
                }
                return Frame(
                    outgoingVisible: true,
                    outgoingSlot: outgoingSlot,
                    outgoingLift: 1.0,
                    carouselOffset: startOffset * (1.0 - progress),
                    incomingDrop: 1.0,
                    armTripProgress: armTrip,
                    armLift: 1.0,
                    recordLanded: false,
                    armSeated: false,
                    isFinished: false
                )
            }
        }

        // Beat 3: Centered Incoming Disc Damped Spring Drop
        if t < dropEnd {
            let span = max(1e-6, dropEnd - slideEnd)
            let u = (t - slideEnd) / span
            return Frame(
                outgoingVisible: false,
                outgoingSlot: outgoingSlot,
                outgoingLift: 1.0,
                carouselOffset: 0.0,
                incomingDrop: Self.dampedSpringDrop(u),
                armTripProgress: 0.0,
                armLift: 1.0,
                recordLanded: false,
                armSeated: false,
                isFinished: false
            )
        }

        // Beat 4a: Tonearm Glide from Resting Edge onto Groove
        if t < armGlideEnd {
            let span = max(1e-6, armGlideEnd - dropEnd)
            let u = (t - dropEnd) / span
            return Frame(
                outgoingVisible: false,
                outgoingSlot: outgoingSlot,
                outgoingLift: 1.0,
                carouselOffset: 0.0,
                incomingDrop: 0.0,
                armTripProgress: Self.smoothstep(u),
                armLift: 1.0,
                recordLanded: true,
                armSeated: false,
                isFinished: false
            )
        }

        // Beat 4b: Needle Smoothly Lowers onto Groove
        let span = max(1e-6, totalDuration - armGlideEnd)
        let u = (t - armGlideEnd) / span
        return Frame(
            outgoingVisible: false,
            outgoingSlot: outgoingSlot,
            outgoingLift: 1.0,
            carouselOffset: 0.0,
            incomingDrop: 0.0,
            armTripProgress: 1.0,
            armLift: 1.0 - Self.smoothstep(u),
            recordLanded: true,
            armSeated: false,
            isFinished: false
        )
    }

    private static func smoothstep(_ x: Double) -> Double {
        let u = min(1.0, max(0.0, x))
        return u * u * (3.0 - 2.0 * u)
    }

    private static func easeOutCubic(_ x: Double) -> Double {
        let u = min(1.0, max(0.0, x))
        let inv = 1.0 - u
        return 1.0 - inv * inv * inv
    }

    /// Analytical damped spring (`ζ = 0.86`, `response = 0.34s`) dropping from `1.0` to exact `0.0`.
    private static func dampedSpringDrop(_ x: Double) -> Double {
        let u = min(1.0, max(0.0, x))
        if u <= 0.0 { return 1.0 }
        if u >= 1.0 { return 0.0 }
        let zeta = 0.86
        let omegaN = (2.0 * .pi) / 0.34
        let omegaD = omegaN * sqrt(1.0 - zeta * zeta)
        func raw(_ s: Double) -> Double {
            let t = s * Self.dropDurationSeconds
            let decay = exp(-zeta * omegaN * t)
            return decay * (cos(omegaD * t) + (zeta * omegaN / omegaD) * sin(omegaD * t))
        }
        let endResidual = raw(1.0)
        return max(0.0, min(1.0, raw(u) - u * endResidual))
    }
}
