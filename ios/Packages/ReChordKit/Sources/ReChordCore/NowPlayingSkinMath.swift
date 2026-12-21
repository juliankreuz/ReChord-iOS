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

    /// Standard 33⅓ RPM = 200°/s; tuned slightly calmer (45°/s) to match Android visual cadence.
    public static let nominalVelocityDegPerSec: Double = 45.0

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
        // Spin-up is brisk (~0.28s tau); spin-down coasts gently (~0.42s tau).
        let tau = targetVelocity > angularVelocityDegPerSec ? 0.24 : 0.40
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

    public init(stageSize: SkinSize, landscape: Bool, fullDisc: Bool) {
        let w = max(1, stageSize.width)
        let h = max(1, stageSize.height)

        if landscape && fullDisc {
            let r = min(w, h) * 0.43
            self.platterRadius = r
            self.platterCenter = SkinPoint(x: w * 0.46, y: h * 0.50)
        } else if landscape {
            let r = min(w * 0.56, h * 0.52)
            self.platterRadius = r
            self.platterCenter = SkinPoint(x: w * 0.26, y: h * 0.52)
        } else {
            // Portrait: large cropped platter anchored toward the left/upper stage like Android VinylRecord.kt
            let r = min(w * 0.62, h * 0.47)
            self.platterRadius = r
            self.platterCenter = SkinPoint(x: w * 0.34, y: h * 0.50)
        }

        self.labelRadius = platterRadius * 0.34
        self.outerGrooveRadius = platterRadius * 0.91
        self.innerGrooveRadius = platterRadius * 0.41

        // Pivot mounted cleanly in the upper-right corner clearing the platter edge
        let pivotX = min(w - 30.0, platterCenter.x + platterRadius * 0.96)
        let pivotY = max(32.0, platterCenter.y - platterRadius * 0.78)
        self.pivot = SkinPoint(x: pivotX, y: pivotY)

        // Effective pivot-to-stylus arm length chosen so the stylus sweeps cleanly across the right-lower grooves.
        let distToCenter = pivot.distance(to: platterCenter)
        let effectiveArm = max(platterRadius * 0.88, distToCenter * 0.82)
        self.armLength = effectiveArm

        // Solve circle-circle intersections between the arm arc (center=pivot, r=armLength)
        // and the outer/inner groove circles (center=platterCenter, r=grooveRadius).
        self.outerGrooveAngleRad = Self.stylusAngle(
            pivot: pivot,
            armLength: effectiveArm,
            platterCenter: platterCenter,
            grooveRadius: outerGrooveRadius,
            fallback: 1.78
        )
        self.innerGrooveAngleRad = Self.stylusAngle(
            pivot: pivot,
            armLength: effectiveArm,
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

    /// Returns true only when a touch lands near the tonearm stylus/arm tube or the playable right-side groove arc,
    /// leaving the rest of the stage free for vertical dismiss and horizontal `AlternateTrackSwipe`.
    public func isInTonearmScrubZone(point: SkinPoint, currentProgress: Double, tolerance: Double = 44.0) -> Bool {
        let tip = stylusPoint(forProgress: currentProgress)
        if point.distance(to: tip) <= tolerance {
            return true
        }
        // Distance to segment pivot -> stylus tip (grabbing anywhere along the tonearm tube)
        let seg = tip - pivot
        let segLenSq = seg.dot(seg)
        if segLenSq > 1e-6 {
            let t = max(0.18, min(1.0, (point - pivot).dot(seg) / segLenSq))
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

// MARK: - 2. Poster Curved Rim Geometry & Visualizer Anchors

/// Pre-computed anchor along the Poster curved rim (`x, y` position + outward unit normal `nx, ny`).
public struct PosterRimAnchor: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let nx: Double
    public let ny: Double

    public init(x: Double, y: Double, nx: Double, ny: Double) {
        self.x = x
        self.y = y
        self.nx = nx
        self.ny = ny
    }
}

/// Projection of a touch point onto the Poster curved seek rim.
public struct PosterRimProjection: Sendable, Equatable {
    public let progress: Double
    public let distance: Double
    public let point: SkinPoint
    public let tangent: SkinPoint
}

/// Exact quadratic Bézier curved rim geometry for Poster skin (portrait bottom curve & landscape right curve).
public struct PosterRimGeometry: Sendable, Equatable {
    /// Touch tolerance in points matching Android `POSTER_RIM_TOUCH_TOLERANCE_DP = 32.dp`.
    public static let touchTolerance: Double = 34.0
    public let p0: SkinPoint
    public let p1: SkinPoint
    public let p2: SkinPoint
    public let isSideways: Bool

    public init(size: SkinSize, sideways: Bool = false) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        self.isSideways = sideways
        if sideways {
            // Landscape: vertical curved right edge bowing slightly outward (rightward)
            let arch = min(44.0, w * 0.14)
            let edgeX = w - arch * 0.55
            self.p0 = SkinPoint(x: edgeX - arch * 0.45, y: 0)
            self.p1 = SkinPoint(x: edgeX + arch * 0.55, y: h * 0.5)
            self.p2 = SkinPoint(x: edgeX - arch * 0.45, y: h)
        } else {
            // Portrait: bottom curved rim bowing softly downward in the center
            let sag = min(48.0, h * 0.12)
            let baseY = h - sag * 0.55
            self.p0 = SkinPoint(x: 0, y: baseY - sag * 0.45)
            self.p1 = SkinPoint(x: w * 0.5, y: baseY + sag * 0.55)
            self.p2 = SkinPoint(x: w, y: baseY - sag * 0.45)
        }
    }

    /// Evaluates the quadratic Bézier curve at `t` in `[0, 1]`.
    public func point(at t: Double) -> SkinPoint {
        let u = max(0, min(1, t))
        let inv = 1.0 - u
        return SkinPoint(
            x: inv * inv * p0.x + 2.0 * inv * u * p1.x + u * u * p2.x,
            y: inv * inv * p0.y + 2.0 * inv * u * p1.y + u * u * p2.y
        )
    }

    /// Evaluates the unit tangent vector at `t` in `[0, 1]`.
    public func unitTangent(at t: Double) -> SkinPoint {
        let u = max(0, min(1, t))
        let tx = 2.0 * (1.0 - u) * (p1.x - p0.x) + 2.0 * u * (p2.x - p1.x)
        let ty = 2.0 * (1.0 - u) * (p1.y - p0.y) + 2.0 * u * (p2.y - p1.y)
        let len = max(1e-6, (tx * tx + ty * ty).squareRoot())
        return SkinPoint(x: tx / len, y: ty / len)
    }

    /// Outward unit normal pointing away from the artwork (downward in portrait, rightward in landscape).
    public func outwardNormal(at t: Double) -> SkinPoint {
        let tan = unitTangent(at: t)
        if isSideways {
            // Tangent goes top -> bottom (dy > 0), so outward right is (+tan.y, -tan.x)
            return SkinPoint(x: tan.y, y: -tan.x)
        } else {
            // Tangent goes left -> right (dx > 0), so outward down is (-tan.y, +tan.x)
            return SkinPoint(x: -tan.y, y: tan.x)
        }
    }

    /// Projects a touch point onto the curved rim using coarse sampling + local refinement.
    public func project(_ target: SkinPoint) -> PosterRimProjection {
        let samples = 48
        var bestT = 0.0
        var bestDistSq = Double.greatestFiniteMagnitude
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let pt = point(at: t)
            let dx = pt.x - target.x
            let dy = pt.y - target.y
            let dSq = dx * dx + dy * dy
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestT = t
            }
        }
        // Refine around bestT
        var step = 1.0 / Double(samples)
        for _ in 0..<6 {
            let leftT = max(0, bestT - step)
            let rightT = min(1, bestT + step)
            let leftD = point(at: leftT).distance(to: target)
            let rightD = point(at: rightT).distance(to: target)
            let curD = bestDistSq.squareRoot()
            if leftD < curD && leftD <= rightD {
                bestT = leftT
                bestDistSq = leftD * leftD
            } else if rightD < curD {
                bestT = rightT
                bestDistSq = rightD * rightD
            }
            step *= 0.5
        }
        let snapped = point(at: bestT)
        return PosterRimProjection(
            progress: bestT,
            distance: bestDistSq.squareRoot(),
            point: snapped,
            tangent: unitTangent(at: bestT)
        )
    }

    /// Pre-computes evenly distributed rim bar anchors matching Android `buildRimBarAnchors`.
    public func visualizerAnchors(count: Int, tRange: ClosedRange<Double>? = nil) -> [PosterRimAnchor] {
        guard count > 0 else { return [] }
        let lower = tRange?.lowerBound ?? 0.04
        let upper = tRange?.upperBound ?? 0.96
        let span = max(0.0, upper - lower)
        return (0..<count).map { idx in
            let t = lower + span * (Double(idx) + 0.5) / Double(count)
            let pt = point(at: t)
            let n = outwardNormal(at: t)
            return PosterRimAnchor(x: pt.x, y: pt.y, nx: n.x, ny: n.y)
        }
    }
}

// MARK: - 3. Tape Deck Geometry, Tangent Routing, Physics & Rotational Scrub

/// Exact Android `TapeDeck.kt` `ReelLayout` modes.
public enum TapeReelLayoutMode: String, Sendable, Equatable {
    case portrait
    case cropped
    case staggered
    case level

    public static func resolve(landscape: Bool, wholeReels: Bool, reelsLevel: Bool) -> TapeReelLayoutMode {
        if !landscape { return .portrait }
        if !wholeReels { return .cropped }
        return reelsLevel ? .level : .staggered
    }
}

/// A stop along the tape ribbon's physical path (roller or gap).
public struct TapePathNode: Sendable, Equatable {
    public let center: SkinPoint
    public let radius: Double

    public init(center: SkinPoint, radius: Double) {
        self.center = center
        self.radius = radius
    }
}

/// Exact Android `TapeDeck.kt` `ReelsGeometry` with true circle-tangent tape routing
/// so the tape ribbon NEVER crosses itself in any of the 4 layouts.
public struct TapeReelsGeometry: Sendable, Equatable {
    public static let reelHubFraction: Double = 0.34
    public static let maxPackFraction: Double = 0.90

    public let layout: TapeReelLayoutMode
    public let radius: Double
    public let hubRadius: Double
    public let supply: SkinPoint
    public let takeUp: SkinPoint
    /// +1 when supply is to the right of take-up (portrait); -1 when supply is to the left (landscape).
    public let supplySide: Double
    public let hasTransport: Bool
    public let guide: SkinPoint
    public let guideRadius: Double
    public let rollerRadius: Double
    public let capstanRadius: Double
    public let pinchRadius: Double
    public let partUnit: Double
    public let rollers: [SkinPoint]
    public let capstanGap: SkinPoint?
    public let capstan: SkinPoint?
    public let pinch: SkinPoint?
    public let runStart: SkinPoint
    public let runEnd: SkinPoint
    public let runNormalSign: Double
    public let sensorAlong: Double
    public let headAlong: Double
    public let tapeNodes: [TapePathNode]

    public init(stageSize: SkinSize, layout: TapeReelLayoutMode, maxBottom: Double? = nil) {
        self.layout = layout
        let w = max(1.0, stageSize.width)
        let h = max(1.0, stageSize.height)
        let landscape = layout != .portrait
        let bottom = landscape ? h : min(h, (maxBottom ?? (h * 0.96)))

        let r: Double
        let s: SkinPoint
        let t: SkinPoint

        switch layout {
        case .level:
            // Side by side with clear gap; transport runs horizontally underneath both reels.
            r = max(1.0, min(bottom * 0.33, w * 0.195))
            let y = bottom * 0.5 - r * 0.24
            s = SkinPoint(x: w * 0.5 - r * 1.24, y: y)
            t = SkinPoint(x: w * 0.5 + r * 1.24, y: y)
        case .staggered:
            // Both reels whole on a gentle diagonal, with transport underneath.
            r = max(1.0, min(bottom * 0.29, w * 0.225))
            s = SkinPoint(x: w * 0.5 - r, y: bottom * 0.5 - r * 0.65)
            t = SkinPoint(x: w * 0.5 + r, y: bottom * 0.5 + r * 0.65)
        case .cropped:
            // Diagonal inside the landscape stage: supply upper-left, take-up lower-right.
            let cs = SkinPoint(x: w * 0.18, y: bottom * 0.30)
            let ct = SkinPoint(x: w * 0.62, y: bottom * 0.72)
            r = max(1.0, min(ct.distance(to: cs) / 2.04, w - ct.x - w * 0.02))
            s = cs
            t = ct
        case .portrait:
            // Portrait: supply upper-right, take-up lower-left (matching Android ReelsGeometry PORTRAIT).
            var candR = min(w * 0.40, bottom * 0.50)
            var cs = SkinPoint.zero
            var ct = SkinPoint.zero
            var guardIter = 0
            while guardIter < 40 {
                cs = SkinPoint(x: w * 0.80, y: candR + 8.0)
                ct = SkinPoint(x: w * 0.18, y: bottom - candR - 8.0)
                if ct.distance(to: cs) >= candR * 2.04 || candR <= w * 0.18 {
                    break
                }
                candR *= 0.97
                guardIter += 1
            }
            r = max(1.0, candR)
            s = cs
            t = ct
        }

        self.radius = r
        self.supply = s
        self.takeUp = t
        self.hubRadius = r * Self.reelHubFraction
        let side: Double = s.x > t.x ? 1.0 : -1.0
        self.supplySide = side
        self.hasTransport = layout != .portrait
        self.sensorAlong = hasTransport ? 0.26 : 0.22
        self.headAlong = 0.62

        // Helper matching Android `beside(along, across)` between supply and takeUp
        let mid = SkinPoint(x: (s.x + t.x) * 0.5, y: (s.y + t.y) * 0.5)
        let axis = t - s
        let axisLen = max(1.0, axis.length)
        let uAxis = axis / axisLen
        let perp = SkinPoint(x: -uAxis.y, y: uAxis.x) * side
        func beside(_ along: Double, _ across: Double) -> SkinPoint {
            mid + uAxis * (along * r) + perp * (across * r)
        }

        switch layout {
        case .portrait:
            let pUnit = r * 0.72
            let rRad = r * 0.06
            let gRad = r * 0.055
            let guidePt = beside(0.0, 0.78)
            let roller0 = beside(-0.75, 1.07)
            let roller1 = beside(0.50, 0.95)
            let d = guidePt - roller0
            let len = max(1.0, d.length)
            let u = d / len
            let corner = SkinPoint(x: -u.y, y: u.x) * side
            let lean = max(0.0, min(1.0, (rRad + gRad) / len))
            let v = u * lean + corner * max(0.0, 1.0 - lean * lean).squareRoot()

            self.partUnit = pUnit
            self.rollerRadius = rRad
            self.guideRadius = gRad
            self.capstanRadius = 0
            self.pinchRadius = 0
            self.guide = guidePt
            self.rollers = [roller0, roller1]
            self.capstanGap = nil
            self.capstan = nil
            self.pinch = nil
            self.runStart = roller0 + v * rRad
            self.runEnd = guidePt - v * gRad
            self.runNormalSign = -side
            self.tapeNodes = [
                TapePathNode(center: roller0, radius: rRad),
                TapePathNode(center: guidePt, radius: gRad),
                TapePathNode(center: roller1, radius: rRad),
            ]

        case .level:
            let rRad = r * 0.06
            let gRad = r * 0.055
            let cRad = r * 0.032
            let pRad = r * 0.075
            let runY = s.y + r * 1.30 + rRad
            let r0 = SkinPoint(x: s.x, y: runY - rRad)
            let r1 = SkinPoint(x: t.x, y: runY - rRad)
            let gap = SkinPoint(x: (s.x + t.x) * 0.5 + r * 0.40, y: runY)

            self.partUnit = r
            self.rollerRadius = rRad
            self.guideRadius = gRad
            self.capstanRadius = cRad
            self.pinchRadius = pRad
            self.guide = .zero
            self.rollers = [r0, r1]
            self.capstanGap = gap
            self.capstan = SkinPoint(x: gap.x, y: gap.y - cRad)
            self.pinch = SkinPoint(x: gap.x, y: gap.y + pRad)
            self.runStart = SkinPoint(x: s.x, y: runY)
            self.runEnd = gap
            self.runNormalSign = 1.0
            self.tapeNodes = [
                TapePathNode(center: r0, radius: rRad),
                TapePathNode(center: gap, radius: 0),
                TapePathNode(center: r1, radius: rRad),
            ]

        case .staggered, .cropped:
            let rRad = r * 0.06
            let gRad = r * 0.055
            let cRad = r * 0.032
            let pRad = r * 0.075
            // Horizontal transport run sits cleanly beneath supply reel & clears take-up reel
            let runY = min(h - r * 0.18, max(s.y + r * 1.24, t.y + r * 0.92))
            let leftX = max(rRad * 2.5, s.x - r * 0.10)
            let rightX = min(w - rRad * 2.5, t.x + r * 0.72)
            let r0 = SkinPoint(x: leftX, y: runY - rRad)
            let r1 = SkinPoint(x: rightX, y: runY - rRad)
            let gap = SkinPoint(x: leftX + (rightX - leftX) * 0.60, y: runY)

            self.partUnit = r * (layout == .cropped ? 0.85 : 0.96)
            self.rollerRadius = rRad
            self.guideRadius = gRad
            self.capstanRadius = cRad
            self.pinchRadius = pRad
            self.guide = .zero
            self.rollers = [r0, r1]
            self.capstanGap = gap
            self.capstan = SkinPoint(x: gap.x, y: gap.y - cRad)
            self.pinch = SkinPoint(x: gap.x, y: gap.y + pRad)
            self.runStart = SkinPoint(x: leftX, y: runY)
            self.runEnd = gap
            self.runNormalSign = 1.0
            self.tapeNodes = [
                TapePathNode(center: r0, radius: rRad),
                TapePathNode(center: gap, radius: 0),
                TapePathNode(center: r1, radius: rRad),
            ]
        }
    }

    /// Equal-area tape pack radius on a reel for normalized tape fullness `fraction` in `[0, 1]`.
    public func packRadius(fraction: Double) -> Double {
        let f = max(0.0, min(1.0, fraction))
        let maxR = radius * Self.maxPackFraction
        let minR = hubRadius * 1.06
        return (minR * minR + f * (maxR * maxR - minR * minR)).squareRoot()
    }

    /// Computes exact non-crossing polyline points for the magnetic tape ribbon from supply pack -> rollers/transport -> take-up pack.
    /// Guarantees supply exit tangent points cleanly to `tapeNodes.first` and `tapeNodes.last` connects cleanly to take-up entry tangent.
    public func tapeRibbonPoints(progress: Double) -> [SkinPoint] {
        let p = max(0.0, min(1.0, progress))
        let supplyPackR = packRadius(fraction: 1.0 - p)
        let takeUpPackR = packRadius(fraction: p)

        guard let firstNode = tapeNodes.first, let lastNode = tapeNodes.last else {
            return [supply, takeUp]
        }

        // Choose the outer tangent side consistently (+1 for supply, -1 for take-up) so the tape wraps
        // cleanly around the outer rim of each reel and travels straight through the rollers without crossing.
        let supplyExit = Self.tangentPoint(
            onCircle: supply,
            radius: supplyPackR,
            toward: firstNode.center,
            side: 1.0
        )
        let takeUpEntry = Self.tangentPoint(
            onCircle: takeUp,
            radius: takeUpPackR,
            toward: lastNode.center,
            side: -1.0
        )

        var pts: [SkinPoint] = [supplyExit]
        if layout == .portrait {
            // roller[0] (upper-left of supply) -> guide -> roller[1] (upper-left of take-up)
            let r1 = rollers[1]
            pts.append(runStart)
            pts.append(runEnd)
            pts.append(SkinPoint(x: r1.x - rollerRadius * 0.70, y: r1.y - rollerRadius * 0.70))
        } else {
            // Level / Staggered / Cropped horizontal transport below the reels:
            // supplyExit -> bottom of roller[0] -> capstanGap -> bottom of roller[1] -> takeUpEntry
            let r0 = rollers[0]
            let r1 = rollers[1]
            pts.append(SkinPoint(x: r0.x, y: r0.y + rollerRadius))
            if let gap = capstanGap {
                pts.append(gap)
            }
            pts.append(SkinPoint(x: r1.x, y: r1.y + rollerRadius))
        }
        pts.append(takeUpEntry)
        return pts
    }

    /// Position of the magnetic read/write head along the straight tape run.
    public var headCenter: SkinPoint {
        let along = runStart + (runEnd - runStart) * headAlong
        return along
    }

    /// Position of the optical end-of-tape sensor along the straight tape run.
    public var sensorCenter: SkinPoint {
        runStart + (runEnd - runStart) * sensorAlong
    }

    /// External tangent point on circle `(center, radius)` facing `target`.
    /// `side` (+1 or -1) selects which of the two tangents is returned.
    public static func tangentPoint(
        onCircle center: SkinPoint,
        radius: Double,
        toward target: SkinPoint,
        side: Double
    ) -> SkinPoint {
        let diff = target - center
        let d = diff.length
        guard d > radius + 1e-3, radius > 0 else {
            let dir = d > 1e-6 ? diff / d : SkinPoint(x: 0, y: 1)
            return center + dir * radius
        }
        let base = atan2(diff.y, diff.x)
        let offset = acos(max(-1.0, min(1.0, radius / d)))
        let angle = base + side * offset
        return SkinPoint(
            x: center.x + cos(angle) * radius,
            y: center.y + sin(angle) * radius
        )
    }
}

/// Frame-by-frame angular integrator for Tape Deck supply reel, take-up reel, and guide rollers.
/// Driven by linear tape velocity `v` so `omega = v / r_pack(progress)`. Never snaps to 0° on pause
/// and never multiplies wall-clock timestamps by time-varying pack radii!
public struct TapeDeckPhysics: Sendable, Equatable {
    public var supplyAngleDeg: Double
    public var takeUpAngleDeg: Double
    public var rollerAngleDeg: Double
    /// Current linear tape speed in normalized points/sec (0 when stopped).
    public var linearSpeed: Double

    /// Nominal linear tape speed in normalized units/sec (scaled by `geometry.radius`).
    public static let nominalLinearSpeedFactor: Double = 0.68

    public init(
        supplyAngleDeg: Double = 0,
        takeUpAngleDeg: Double = 0,
        rollerAngleDeg: Double = 0,
        linearSpeed: Double = 0
    ) {
        self.supplyAngleDeg = supplyAngleDeg
        self.takeUpAngleDeg = takeUpAngleDeg
        self.rollerAngleDeg = rollerAngleDeg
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
        let tau = targetSpeed > linearSpeed ? 0.16 : 0.24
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

        // Direction: in portrait supply is upper-right & tape pays out counter-clockwise;
        // in landscape supply is left & tape pays out counter-clockwise into bottom transport.
        let sign: Double = -1.0
        let radToDeg = 180.0 / .pi
        supplyAngleDeg = (supplyAngleDeg + sign * (tapeTravel / supplyR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        takeUpAngleDeg = (takeUpAngleDeg + sign * (tapeTravel / takeUpR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        rollerAngleDeg = (rollerAngleDeg - sign * (tapeTravel / rollerR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
    }

    /// Applies an interactive rotational scrub delta (radians) directly to both reels & rollers.
    public mutating func applyScrubDelta(radians: Double, progress: Double, geometry: TapeReelsGeometry) {
        let supplyR = max(geometry.hubRadius, geometry.packRadius(fraction: 1.0 - progress))
        let takeUpR = max(geometry.hubRadius, geometry.packRadius(fraction: progress))
        let rollerR = max(2.0, geometry.rollerRadius)
        let avgR = (supplyR + takeUpR) * 0.5
        let travel = radians * avgR
        let radToDeg = 180.0 / .pi
        supplyAngleDeg = (supplyAngleDeg + (travel / supplyR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        takeUpAngleDeg = (takeUpAngleDeg + (travel / takeUpR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
        rollerAngleDeg = (rollerAngleDeg - (travel / rollerR) * radToDeg).truncatingRemainder(dividingBy: 36000.0)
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
        let angle = atan2(touchPoint.y - reelCenter.y, touchPoint.x - reelCenter.x)
        var delta = angle - lastAngleRad
        // Unwrap across the ±π seam cleanly for multi-revolution scrubbing
        while delta > .pi { delta -= 2.0 * .pi }
        while delta < -.pi { delta += 2.0 * .pi }
        lastAngleRad = angle
        accumulatedRadians += delta

        // Counter-clockwise (-delta) advances playback forward (matches tape travel direction);
        // clockwise (+delta) rewinds.
        let totalSpanRad = 2.0 * .pi * Self.revolutionsPerFullTrack
        let next = max(0.0, min(1.0, startProgress - accumulatedRadians / totalSpanRad))
        currentProgress = next
        return (next, delta)
    }
}

// MARK: - 4. Poster Expressive Lyrics & Full-Bleed Feather Math (Android Parity)

public enum PosterLineSide: Sendable, Equatable {
    case left
    case center
    case right
}

public struct PosterTimedWord: Sendable, Equatable {
    public let text: String
    public let startMs: Int64
    public let endMs: Int64
    public let sungLength: Int

    public init(text: String, startMs: Int64, endMs: Int64) {
        self.text = text
        self.startMs = startMs
        self.endMs = max(startMs + 1, endMs)
        self.sungLength = PosterExpressiveMath.sungLength(text)
    }
}

public struct PosterLineEntry: Sendable, Equatable {
    public let line: LyricLine
    public let subText: String?
    public let subAlpha: Double
    public let isBackground: Bool

    public init(
        line: LyricLine,
        subText: String? = nil,
        subAlpha: Double = 0.56,
        isBackground: Bool = false
    ) {
        self.line = line
        self.subText = subText
        self.subAlpha = subAlpha
        self.isBackground = isBackground
    }
}

public struct PosterInterlude: Sendable, Equatable {
    public let startMs: Int64
    public let endMs: Int64
    public let afterIndex: Int
    public let side: PosterLineSide

    public init(startMs: Int64, endMs: Int64, afterIndex: Int, side: PosterLineSide) {
        self.startMs = startMs
        self.endMs = endMs
        self.afterIndex = afterIndex
        self.side = side
    }
}

/// Pure deterministic typography, layout, timing, and easing math matching Android
/// `PosterExpressiveLyrics.kt`, `PlayerLyrics.kt`, and `NowPlayingScreen.kt`.
public enum PosterExpressiveMath {
    public static let enterLeadMs: Int64 = 420
    public static let enterDurationMs: Double = 560.0
    public static let enterStaggerMs: Double = 65.0
    public static let exitDurationMs: Double = 460.0
    public static let exitStaggerMs: Double = 40.0
    public static let gapExitDelayMs: Int64 = 450
    public static let minInterludeGapMs: Int64 = 4_000
    public static let activeFadeMs: Double = 450.0
    public static let heroFadeFraction: Double = 0.42
    public static let pausedArtScale: Double = 0.86

    // MARK: - Easing

    public static func smoothstep(_ x: Double) -> Double {
        let t = max(0.0, min(1.0, x))
        return t * t * (3.0 - 2.0 * t)
    }

    public static func smootherstep(_ x: Double) -> Double {
        let t = max(0.0, min(1.0, x))
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }

    public static func easeOutCubic(_ x: Double) -> Double {
        let u = 1.0 - max(0.0, min(1.0, x))
        return 1.0 - u * u * u
    }

    /// Generates `(location, opacity)` stops for a `smootherstep` edge feather mask
    /// matching Android's `fullBleedHeroFade` (`HERO_FADE_FRACTION = 0.42`).
    public static func smootherStepFeatherStops(
        fadeStart: Double = 1.0 - heroFadeFraction,
        steps: Int = 10
    ) -> [(location: Double, opacity: Double)] {
        let clampedStart = max(0.0, min(0.99, fadeStart))
        let count = max(2, steps)
        var stops: [(Double, Double)] = [(0.0, 1.0)]
        if clampedStart > 0.0 {
            stops.append((clampedStart, 1.0))
        }
        let span = 1.0 - clampedStart
        for i in 1...count {
            let f = Double(i) / Double(count)
            let loc = clampedStart + span * f
            let alpha = max(0.0, min(1.0, 1.0 - smootherstep(f)))
            stops.append((loc, alpha))
        }
        return stops
    }

    // MARK: - Dynamic Sizing & Emphasis

    /// Exact Android `posterMaxBaseSp(widthDp, heightDp)` sizing formula.
    public static func maxBaseFontSize(width: Double, height: Double) -> Double {
        let minBase: Double = height < 100.0 ? 14.0 : 22.0
        let widthCeiling = width * 0.34
        let heightCeiling = height * 0.68
        return max(minBase, min(116.0, min(widthCeiling, heightCeiling)))
    }

    /// Picks the first shortest word (>= 3 chars) to emphasize at `1.55x` when `words.count > 1`,
    /// while stepping down long words (`>= 11` -> `0.74x`, `>= 9` -> `0.86x`).
    public static func wordScales(for words: [String]) -> [Double] {
        guard !words.isEmpty else { return [] }
        var emphasised = -1
        var shortestLen = Int.max
        for (idx, word) in words.enumerated() where word.count >= 3 {
            if word.count < shortestLen {
                shortestLen = word.count
                emphasised = idx
            }
        }
        return words.enumerated().map { idx, word in
            let len = word.count
            if idx == emphasised && words.count > 1 { return 1.55 }
            if len >= 11 { return 0.74 }
            if len >= 9 { return 0.86 }
            return 1.0
        }
    }

    /// First-strong RTL directionality check matching Android `posterIsRtlText`.
    public static func isRtlText(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Hebrew, Arabic, Syriac, Arabic Supplement, Thaana, NKo, Samaritan, Mandaic, Presentation Forms
            if (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v) {
                return true
            }
            // Common LTR ranges (Latin, Greek, Cyrillic, Armenian, Georgian, Hangul, Kana, CJK, Devanagari, Thai)
            if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
                || (0x00C0...0x02AF).contains(v) || (0x0370...0x058F).contains(v)
                || (0x0900...0x1FFF).contains(v) || (0x3040...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                return false
            }
        }
        return false
    }

    /// Letters' worth of singing: each CJK/Hangul syllable counts as 3 Latin letters.
    public static func sungLength(_ text: String) -> Int {
        var n = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isSyllable = (0x3040...0x30FF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
            n += isSyllable ? 3 : 1
        }
        return max(1, n)
    }

    /// Splits a lyric line or multi-word token cleanly for poster wrapping, including unspaced CJK/Thai phrases.
    public static func splitPosterTokens(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawTokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard rawTokens.count <= 2 && trimmed.count > 4 else { return rawTokens }

        let hasUnspaced = trimmed.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3040...0x30FF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x0E00...0x0E7F).contains(v)
                || (0x0E80...0x0EFF).contains(v)
                || (0x1000...0x109F).contains(v)
                || (0x1780...0x17FF).contains(v)
        }
        guard hasUnspaced else { return rawTokens }

        var tokens: [String] = []
        trimmed.enumerateSubstrings(in: trimmed.startIndex..<trimmed.endIndex, options: .byWords) { sub, _, _, _ in
            if let sub {
                let s = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { tokens.append(s) }
            }
        }
        return tokens.isEmpty ? rawTokens : tokens
    }

    // MARK: - DP Balanced Multi-Line Wrapping & Binary Search Max-Fit

    /// Exact Android `balancedPosterWrap` dynamic-programming wrapper that minimizes
    /// row-width raggedness and penalizes single-word orphans.
    public static func balancedPosterWrap(
        wordWidths: [Double],
        space: Double,
        fitWidth: Double
    ) -> [Int] {
        let n = wordWidths.count
        if n == 0 { return [] }
        if n == 1 { return [0] }
        if n > 40 {
            var rows = Array(repeating: 0, count: n)
            var x = 0.0
            var row = 0
            for i in 0..<n {
                let w = wordWidths[i]
                if x > 0.0 && x + w > fitWidth {
                    x = 0.0
                    row += 1
                }
                rows[i] = row
                x += w + space
            }
            return rows
        }

        let safeFit = max(1.0, fitWidth)
        var dp = Array(repeating: Double.infinity, count: n + 1)
        var nextBreak = Array(repeating: n, count: n)
        dp[n] = 0.0

        for i in stride(from: n - 1, through: 0, by: -1) {
            var width = 0.0
            for j in i..<n {
                width += wordWidths[j] + (j > i ? space : 0.0)
                if j > i && width > fitWidth { break }
                let slack = max(0.0, fitWidth - width) / safeFit
                let isLastRow = (j == n - 1)
                let isOrphanLast = isLastRow && i == j && i > 0
                let rowCost: Double
                if isOrphanLast {
                    rowCost = slack * slack * 1.15 + 0.14
                } else if isLastRow {
                    rowCost = slack * slack * 0.50 + 0.05
                } else {
                    rowCost = slack * slack + 0.06
                }
                let total = rowCost + dp[j + 1]
                if total < dp[i] {
                    dp[i] = total
                    nextBreak[i] = j + 1
                }
            }
            if !dp[i].isFinite {
                dp[i] = 1.0 + dp[i + 1]
                nextBreak[i] = i + 1
            }
        }

        var rows = Array(repeating: 0, count: n)
        var row = 0
        var i = 0
        while i < n {
            let end = max(i + 1, min(n, nextBreak[i]))
            for k in i..<end { rows[k] = row }
            row += 1
            i = end
        }
        return rows
    }

    /// Binary searches the largest candidate font size in `[minSize, maxSize]` satisfying `fits`.
    public static func binarySearchMaxFit(
        minSize: Double,
        maxSize: Double,
        iterations: Int = 8,
        fits: (Double) -> Bool
    ) -> Double {
        guard maxSize > minSize else { return minSize }
        if fits(maxSize) { return maxSize }
        var lo = minSize
        var hi = maxSize
        var best = minSize
        for _ in 0..<max(1, iterations) {
            let mid = (lo + hi) * 0.5
            if fits(mid) {
                best = mid
                lo = mid
            } else {
                hi = mid
            }
        }
        return best
    }

    /// Computes live scale factor (`0.35...1.0`) so concurrent stacked voices (2nd voice / duet)
    /// fit strictly inside `containerHeight` with zero clipping.
    public static func stackFitScale(
        heights: [Double],
        holds: [Double],
        gap: Double,
        containerHeight: Double
    ) -> Double {
        guard containerHeight > 0.0, !heights.isEmpty else { return 1.0 }
        var total = 0.0
        var active = 0
        for i in heights.indices {
            let hold = max(0.0, min(1.0, i < holds.count ? holds[i] : 0.0))
            if hold <= 0.001 { continue }
            if active > 0 { total += gap * hold }
            total += heights[i] * hold
            active += 1
        }
        if total <= containerHeight { return 1.0 }
        return max(0.35, min(1.0, containerHeight / total))
    }

    // MARK: - Line Timing, Overlaps & Interludes

    public static func prepareLines(
        lines: [LyricLine],
        subLines: [LyricLine]? = nil,
        subAlpha: Double = 0.56
    ) -> [PosterLineEntry] {
        var out: [PosterLineEntry] = []
        out.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            let sub = (subLines != nil && index < (subLines?.count ?? 0)) ? subLines?[index] : nil
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isGap && !trimmed.isEmpty {
                let subText = sub?.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let validSub = (subText != nil && !(subText?.isEmpty ?? true) && subText != trimmed) ? subText : nil
                let leadLine = LyricLine(
                    id: line.id,
                    timeMs: line.timeMs,
                    text: line.text,
                    words: line.words,
                    sungUntilMs: line.sungUntilMs,
                    background: nil,
                    alignment: line.alignment
                )
                out.append(PosterLineEntry(line: leadLine, subText: validSub, subAlpha: subAlpha, isBackground: false))
            }
            if let bg = line.background {
                let bgTrimmed = bg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !bg.isGap && !bgTrimmed.isEmpty {
                    let bgSub = sub?.background?.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let validBgSub = (bgSub != nil && !(bgSub?.isEmpty ?? true) && bgSub != bgTrimmed) ? bgSub : nil
                    let bgLine = LyricLine(
                        id: bg.id,
                        timeMs: bg.timeMs,
                        text: bg.text,
                        words: bg.words,
                        sungUntilMs: bg.sungUntilMs,
                        background: nil,
                        alignment: .end
                    )
                    out.append(PosterLineEntry(line: bgLine, subText: validBgSub, subAlpha: subAlpha, isBackground: true))
                }
            }
        }
        return out.sorted { $0.line.timeMs < $1.line.timeMs }
    }

    public static func readsRightToLeft(_ entries: [PosterLineEntry]) -> Bool {
        guard !entries.isEmpty else { return false }
        let rtlCount = entries.reduce(0) { $0 + (isRtlText($1.line.text) ? 1 : 0) }
        return rtlCount * 2 > entries.count
    }

    public static func sideOf(_ entry: PosterLineEntry, duet: Bool, rtl: Bool) -> PosterLineSide {
        let answering = duet && (entry.line.alignment == .end || entry.isBackground)
        return (answering != rtl) ? .right : .left
    }

    public static func timedWords(for line: LyricLine, nextStartMs: Int64?) -> [PosterTimedWord] {
        let synced = line.words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !synced.isEmpty {
            var result: [PosterTimedWord] = []
            for w in synced {
                let start = w.startMs
                let end = max(start + 1, w.endMs)
                let parts = splitPosterTokens(w.text)
                if parts.isEmpty { continue }
                if parts.count == 1 {
                    result.append(PosterTimedWord(text: parts[0], startMs: start, endMs: end))
                } else {
                    let totalSpan = Double(end - start)
                    let weights = parts.map { Double($0.count) + 1.5 }
                    let totalWeight = max(1.0, weights.reduce(0, +))
                    var cursor = Double(start)
                    for (idx, part) in parts.enumerated() {
                        let partStart = idx == 0 ? start : min(end - 1, max(start, Int64(cursor)))
                        let len = max(1.0, totalSpan * weights[idx] / totalWeight)
                        cursor += len
                        let partEnd = idx == parts.count - 1 ? end : min(end, max(partStart + 1, Int64(cursor)))
                        result.append(PosterTimedWord(text: part, startMs: partStart, endMs: partEnd))
                    }
                }
            }
            return result
        }

        let words = splitPosterTokens(line.text)
        guard !words.isEmpty else { return [] }
        let lineEnd = max(line.timeMs + 600, line.sungUntilMs ?? nextStartMs ?? (line.timeMs + 4_000))
        let singing = min(Double(words.count) * 900.0, Double(lineEnd - line.timeMs) * 0.86)
        let weights = words.map { Double($0.count) + 1.5 }
        let total = max(1.0, weights.reduce(0, +))
        var cursor = Double(line.timeMs)
        return words.enumerated().map { idx, word in
            let len = max(1.0, singing * weights[idx] / total)
            let start = Int64(cursor)
            let end = max(start + 1, Int64(cursor + len))
            cursor += len
            return PosterTimedWord(text: word, startMs: start, endMs: end)
        }
    }

    public static func enterTimes(for entries: [PosterLineEntry]) -> [Int64] {
        entries.indices.map { i in
            let start = entries[i].line.timeMs
            if i == 0 {
                return start < minInterludeGapMs ? 0 : start - enterLeadMs
            } else {
                return max(entries[i - 1].line.timeMs, start - enterLeadMs)
            }
        }
    }

    public static func interludes(
        entries: [PosterLineEntry],
        ends: [Int64],
        enterAts: [Int64],
        duet: Bool,
        rtl: Bool
    ) -> [PosterInterlude] {
        guard !entries.isEmpty else { return [] }
        var gaps: [PosterInterlude] = []
        if entries[0].line.timeMs >= minInterludeGapMs {
            gaps.append(PosterInterlude(startMs: 300, endMs: enterAts[0], afterIndex: -1, side: sideOf(entries[0], duet: duet, rtl: rtl)))
        }
        if entries.count > 1 {
            for i in 0..<(entries.count - 1) {
                let next = i + 1
                if entries[next].line.timeMs - ends[i] >= minInterludeGapMs {
                    let start = ends[i] + gapExitDelayMs + 250
                    if enterAts[next] - start > 1_500 {
                        gaps.append(PosterInterlude(startMs: start, endMs: enterAts[next], afterIndex: i, side: sideOf(entries[next], duet: duet, rtl: rtl)))
                    }
                }
            }
        }
        return gaps
    }

    public static func overlaps(entries: [PosterLineEntry], ends: [Int64]) -> [Bool] {
        entries.indices.map { i in
            guard i < entries.count - 1 else { return false }
            let cur = entries[i]
            let next = entries[i + 1]
            let crossVoice = next.isBackground || cur.isBackground || next.line.alignment != cur.line.alignment
            let toleranceMs: Int64 = crossVoice ? 100 : 250
            return ends[i] - toleranceMs > next.line.timeMs
        }
    }

    public static func exitTimes(
        entries: [PosterLineEntry],
        ends: [Int64],
        enterAts: [Int64],
        interludes: [PosterInterlude],
        overlaps: [Bool]
    ) -> [Int64?] {
        let interludeAfterSet = Set(interludes.map(\.afterIndex))
        return entries.indices.map { index in
            let next = index + 1
            guard next < entries.count else { return nil }
            if interludeAfterSet.contains(index) {
                return min(enterAts[next], ends[index] + gapExitDelayMs)
            }
            if overlaps[index] {
                return ends[index] + 150
            }
            let lo = enterAts[next]
            let hi = max(lo, entries[next].line.timeMs)
            return min(hi, max(lo, ends[index] - 100))
        }
    }

    public static func lastAtOrBefore(_ times: [Int64], at t: Int64) -> Int {
        var lo = 0
        var hi = times.count - 1
        var found = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if times[mid] <= t {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return found
    }

    public static func wordEnterProgress(order: Int, timeMs: Int64, enterAt: Int64, reduceMotion: Bool) -> Double {
        if reduceMotion { return 1.0 }
        return easeOutCubic((Double(timeMs - enterAt) - Double(order) * enterStaggerMs) / enterDurationMs)
    }

    public static func wordExitProgress(order: Int, timeMs: Int64, exitAt: Int64?, reduceMotion: Bool) -> Double {
        guard let exitAt else { return 0.0 }
        if reduceMotion { return timeMs >= exitAt ? 1.0 : 0.0 }
        return smoothstep((Double(timeMs - exitAt) - Double(order) * exitStaggerMs) / exitDurationMs)
    }

    public static func wordGrowProgress(startMs: Int64, endMs: Int64, timeMs: Int64) -> Double {
        let span = max(520.0, Double(endMs - startMs) * 0.75)
        return smootherstep(Double(timeMs - startMs) / span)
    }
}
