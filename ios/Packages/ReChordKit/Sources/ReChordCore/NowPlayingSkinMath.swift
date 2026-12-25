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

/// Exact cubic Bézier curved rim geometry for the Poster skin (Android `AlternateNowPlaying.kt`
/// `addPosterMask` / `addPosterSidewaysMask` parity).
///
/// Portrait: the cover's bottom edge is a single sloped sweep, lowest at the left and rising steadily
/// toward the right (`y = 0.95·H − 0.33·curveHeight·x²`), NOT a symmetric U/sag. Progress runs left → right.
/// Sideways (landscape): the cover's right edge runs from `x = 0.90·W` at the top to `x = 0.66·W`
/// at the bottom. Progress runs bottom → top, matching Android `PosterSidewaysArc`.
/// Canonical miniature stage metrics for `NowPlayingLayoutPickerView` (matching Android
/// `NowPlayingLayoutPicker.kt` `STAGE_SHORT_SIDE = 408.dp` × `STAGE_LONG_SIDE = 776.dp`).
/// Shared between `NowPlayingLayoutPickerView` and unit tests so Vinyl, Poster, Tape Deck,
/// and Speaker previews preserve true portrait proportions and orientation-button clearance.
public struct NowPlayingLayoutPreviewMetrics: Sendable, Equatable {
    public static let portraitWidth: Double = 408.0
    public static let portraitHeight: Double = 776.0
    public static let landscapeWidth: Double = 776.0
    public static let landscapeHeight: Double = 408.0

    public static func portraitStageSize() -> SkinSize {
        SkinSize(width: portraitWidth, height: portraitHeight)
    }

    /// Bottom limit for portrait deck skins (Vinyl, Tape Deck, Speaker) above credits & footer.
    public static func portraitDeckMaxBottom(hideVolumeBar: Bool) -> Double {
        hideVolumeBar ? 580.0 : 548.0
    }

    /// Estimated footer height (volume bar + technical badge + 3-slot action bar) inside the 408×776 preview.
    public static func portraitFooterHeight(hideVolumeBar: Bool) -> Double {
        hideVolumeBar ? 84.0 : 112.0
    }

    /// Exact portrait Poster stage metrics for the 408×776 miniature preview.
    public static func portraitPosterMetrics(hideVolumeBar: Bool) -> PosterPortraitStageMetrics {
        PosterRimGeometry.portraitStageMetrics(
            fullHeight: portraitHeight,
            stageWidth: portraitWidth,
            bottomSafeInset: 0.0,
            estimatedFooterHeight: portraitFooterHeight(hideVolumeBar: hideVolumeBar),
            compact: false
        )
    }
}

public struct PosterPortraitStageMetrics: Sendable, Equatable {
    public let artworkLimit: Double
    public let coverHeight: Double
    public let curveHeight: Double
    public let seekFooter: Double
    public let stageHeight: Double

    public init(
        artworkLimit: Double,
        coverHeight: Double,
        curveHeight: Double,
        seekFooter: Double,
        stageHeight: Double
    ) {
        self.artworkLimit = artworkLimit
        self.coverHeight = coverHeight
        self.curveHeight = curveHeight
        self.seekFooter = seekFooter
        self.stageHeight = stageHeight
    }
}

public struct PosterRimGeometry: Sendable, Equatable {
    /// Touch tolerance in points matching Android `POSTER_RIM_TOUCH_TOLERANCE_DP`.
    public static let touchTolerance: Double = 34.0
    /// Outward gap between the clipped cover edge and the curved seek rim (Android `gap = 9.dp`).
    public static let seekRimGap: Double = 9.0
    /// Reserved gutter right of the sideways cover for the rim track, visualizer bars, and thumb.
    public static let sidewaysGutter: Double = 42.0
    /// Reference portrait seek footer used when deriving Android `curveHeight` (`POSTER_SEEK_FOOTER = 38.dp`).
    public static let portraitSeekFooterReference: Double = 38.0
    /// Reference curve height as a fraction of the cover area (Android `curveHeight` ≈ 0.57 · stage − footer).
    public static let curveHeightFraction: Double = 0.60

    public let p0: SkinPoint
    public let c1: SkinPoint
    public let c2: SkinPoint
    public let p3: SkinPoint
    public let isSideways: Bool

    /// Bottom gap reserved below the portrait cover for the rim track and timestamps
    /// (Android `seekFooter = 9 + 23 + 4 − coverHeight · 0.05`, min 8).
    public static func portraitFooter(forHeight height: Double) -> Double {
        max(8.0, 36.0 - height * 0.05)
    }

    /// Computes Android `AlternateNowPlaying.kt` portrait Poster stage sizing without subtracting
    /// the floating right-hand pill rail, so full-width artwork extends down near the orientation button
    /// while preserving dedicated room for expressive lyrics, credits, and the bottom footer.
    public static func portraitStageMetrics(
        fullHeight: Double,
        stageWidth: Double,
        bottomSafeInset: Double,
        estimatedFooterHeight: Double,
        compact: Bool = false
    ) -> PosterPortraitStageMetrics {
        let safeFullHeight = max(240.0, fullHeight.isFinite ? fullHeight : 240.0)
        let safeWidth = max(120.0, stageWidth.isFinite ? stageWidth : 390.0)
        let safeBottom = max(0.0, bottomSafeInset.isFinite ? bottomSafeInset : 0.0)
        let safeFooter = max(0.0, estimatedFooterHeight.isFinite ? estimatedFooterHeight : 128.0)
        let creditsDeckHeight: Double = compact ? 72.0 : 76.0
        let artworkLimit = max(180.0, safeFullHeight - safeBottom - safeFooter - creditsDeckHeight)
        let lyricsRoom = min(artworkLimit * 0.42, max(112.0, artworkLimit * 0.28))
        let coverHeight = max(120.0, min(artworkLimit - lyricsRoom, safeWidth * 1.22))
        let seekFooter = Self.portraitFooter(forHeight: coverHeight)
        let stageHeight = coverHeight + seekFooter
        let previousHeight = artworkLimit * (compact ? 0.59 : 0.57)
        let curveHeight = max(1.0, min(coverHeight, previousHeight - Self.portraitSeekFooterReference))
        return PosterPortraitStageMetrics(
            artworkLimit: artworkLimit,
            coverHeight: coverHeight,
            curveHeight: curveHeight,
            seekFooter: seekFooter,
            stageHeight: stageHeight
        )
    }

    public init(size: SkinSize, sideways: Bool = false, referenceCurveHeight: Double? = nil) {
        let w = max(1, size.width)
        let h = max(1, size.height)
        self.isSideways = sideways
        if sideways {
            let coverW = max(1, w - Self.sidewaysGutter)
            let topX = coverW * 0.90
            let bottomX = coverW * (0.90 - 0.24)
            // Reverse of Android's top → bottom cubic so progress starts at the bottom.
            self.p0 = SkinPoint(x: bottomX, y: h)
            self.c1 = SkinPoint(x: topX - coverW * 0.08, y: h * 2.0 / 3.0)
            self.c2 = SkinPoint(x: topX, y: h / 3.0)
            self.p3 = SkinPoint(x: topX, y: 0)
        } else {
            let areaH = max(1, h - Self.portraitFooter(forHeight: h))
            let curveHeight: Double
            if let referenceCurveHeight, referenceCurveHeight.isFinite, referenceCurveHeight > 0 {
                curveHeight = min(areaH, referenceCurveHeight)
            } else {
                curveHeight = areaH * Self.curveHeightFraction
            }
            let baseY = areaH * 0.95
            self.p0 = SkinPoint(x: 0, y: baseY)
            self.c1 = SkinPoint(x: w / 3.0, y: baseY)
            self.c2 = SkinPoint(x: w * 2.0 / 3.0, y: baseY - curveHeight * 0.11)
            self.p3 = SkinPoint(x: w, y: baseY - curveHeight * 0.33)
        }
    }

    /// Evaluates the cubic Bézier cover edge curve at `t` in `[0, 1]`.
    public func point(at t: Double) -> SkinPoint {
        let u = max(0, min(1, t))
        let inv = 1.0 - u
        let a = inv * inv * inv
        let b = 3.0 * inv * inv * u
        let c = 3.0 * inv * u * u
        let d = u * u * u
        return SkinPoint(
            x: a * p0.x + b * c1.x + c * c2.x + d * p3.x,
            y: a * p0.y + b * c1.y + c * c2.y + d * p3.y
        )
    }

    /// Evaluates the curved seek rim point at `t` in `[0, 1]`, offset outward from the cover edge by `gap`
    /// (Android `PosterArc` `-gap` downward in portrait and `PosterSidewaysArc` `+gap` rightward in landscape).
    public func seekPoint(at t: Double, gap: Double = PosterRimGeometry.seekRimGap) -> SkinPoint {
        let base = point(at: t)
        if isSideways {
            return SkinPoint(x: base.x + gap, y: base.y)
        } else {
            return SkinPoint(x: base.x, y: base.y + gap)
        }
    }

    /// Evaluates the unit tangent vector at `t` in `[0, 1]`.
    public func unitTangent(at t: Double) -> SkinPoint {
        let u = max(0, min(1, t))
        let inv = 1.0 - u
        let tx = 3.0 * (inv * inv * (c1.x - p0.x) + 2.0 * inv * u * (c2.x - c1.x) + u * u * (p3.x - c2.x))
        let ty = 3.0 * (inv * inv * (c1.y - p0.y) + 2.0 * inv * u * (c2.y - c1.y) + u * u * (p3.y - c2.y))
        let len = max(1e-6, (tx * tx + ty * ty).squareRoot())
        return SkinPoint(x: tx / len, y: ty / len)
    }

    /// Outward unit normal pointing away from the artwork (downward in portrait, rightward in landscape).
    /// Portrait tangent runs left → right and sideways tangent runs bottom → top, so `(-ty, tx)` is outward in both.
    public func outwardNormal(at t: Double) -> SkinPoint {
        let tan = unitTangent(at: t)
        return SkinPoint(x: -tan.y, y: tan.x)
    }

    /// Projects a touch point onto the curved cover rim using coarse sampling + local refinement.
    public func project(_ target: SkinPoint) -> PosterRimProjection {
        projectCurve(target, gap: 0.0)
    }

    /// Projects a touch point onto the offset curved seek rim (matching Android `seekArc.project`).
    public func projectSeekRim(_ target: SkinPoint, gap: Double = PosterRimGeometry.seekRimGap) -> PosterRimProjection {
        projectCurve(target, gap: gap)
    }

    private func projectCurve(_ target: SkinPoint, gap: Double) -> PosterRimProjection {
        let samples = 48
        var bestT = 0.0
        var bestDistSq = Double.greatestFiniteMagnitude
        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let pt = gap == 0.0 ? point(at: t) : seekPoint(at: t, gap: gap)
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
            let leftPt = gap == 0.0 ? point(at: leftT) : seekPoint(at: leftT, gap: gap)
            let rightPt = gap == 0.0 ? point(at: rightT) : seekPoint(at: rightT, gap: gap)
            let leftD = leftPt.distance(to: target)
            let rightD = rightPt.distance(to: target)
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
        let snapped = gap == 0.0 ? point(at: bestT) : seekPoint(at: bestT, gap: gap)
        return PosterRimProjection(
            progress: bestT,
            distance: bestDistSq.squareRoot(),
            point: snapped,
            tangent: unitTangent(at: bestT)
        )
    }

    /// Pre-computes evenly distributed rim bar anchors matching Android `buildRimBarAnchors`.
    public func visualizerAnchors(
        count: Int,
        tRange: ClosedRange<Double>? = nil,
        seekGap: Double = 0.0
    ) -> [PosterRimAnchor] {
        guard count > 0 else { return [] }
        let lower = tRange?.lowerBound ?? 0.04
        let upper = tRange?.upperBound ?? 0.96
        let span = max(0.0, upper - lower)
        return (0..<count).map { idx in
            let t = lower + span * (Double(idx) + 0.5) / Double(count)
            let pt = seekGap == 0.0 ? point(at: t) : seekPoint(at: t, gap: seekGap)
            let n = outwardNormal(at: t)
            return PosterRimAnchor(x: pt.x, y: pt.y, nx: n.x, ny: n.y)
        }
    }
}

/// Pure orientation override state machine for the Now Playing "Rotate player" pill
/// (Android `AppNowPlayingHost.playerOrientationOverride` parity).
public enum PlayerOrientationOverride: Sendable, Equatable {
    /// Follow the device sensor (Android `SCREEN_ORIENTATION_UNSPECIFIED`).
    case none
    /// Pinned to either landscape direction (Android `SCREEN_ORIENTATION_SENSOR_LANDSCAPE`).
    case landscape
    /// Pinned to upright portrait (Android `SCREEN_ORIENTATION_SENSOR_PORTRAIT`).
    case portrait

    /// Target override after tapping the Rotate pill from the current layout orientation.
    public static func toggled(currentlyLandscape: Bool) -> PlayerOrientationOverride {
        currentlyLandscape ? .portrait : .landscape
    }

    /// Target geometry to request when resetting an active override back to `.none` on iOS,
    /// ensuring the window returns upright rather than remaining stranded in landscape when
    /// switching to Default or closing Now Playing. Returns `nil` when no override was active.
    public func resetRestoreTarget(deviceIsLandscape: Bool) -> PlayerOrientationOverride? {
        guard self != .none else { return nil }
        return deviceIsLandscape ? .landscape : .portrait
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
    public static let woundLayers: Int = 28
    public static let tapeThicknessFraction: Double = (maxPackFraction - reelHubFraction) / Double(woundLayers)
    /// Just short of a full 360° turn so the loose ribbon and outermost wound layer form one unbroken strip.
    public static let packWrapDegrees: Double = 359.0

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
        let resolvedPortraitBottom = (maxBottom != nil && (maxBottom ?? 0) > 0) ? (maxBottom ?? h) : h
        let bottom = landscape ? h : min(h, resolvedPortraitBottom)

        let r: Double
        let s: SkinPoint
        let t: SkinPoint

        switch layout {
        case .level:
            // Enlarged side-by-side whole reels inside horizontal safe bounds; transport runs cleanly underneath.
            r = max(1.0, min(bottom * 0.34, (w - 16.0) / 4.30))
            let y = bottom * 0.44
            s = SkinPoint(x: w * 0.5 - r * 1.12, y: y)
            t = SkinPoint(x: w * 0.5 + r * 1.12, y: y)
        case .staggered:
            // Enlarged whole reels on a gentle diagonal (Android TapeDeck.kt STAGGERED parity), strictly inside safe bounds.
            r = max(1.0, min(bottom * 0.31, (w - 16.0) / 3.92))
            s = SkinPoint(x: w * 0.5 - r * 0.94, y: bottom * 0.46 - r * 0.52)
            t = SkinPoint(x: w * 0.5 + r * 0.94, y: bottom * 0.46 + r * 0.52)
        case .cropped:
            // Enlarged diagonal landscape reels matching Android TapeDeck.kt while keeping supply reel >= 4 pt
            // inside the leading safe edge so iOS Dynamic Island (Landscape Left or Right) NEVER overlaps it.
            var candR = max(1.0, min(bottom * 0.345, w * 0.315))
            var cs = SkinPoint.zero
            var ct = SkinPoint.zero
            var guardIter = 0
            while guardIter < 48 {
                cs = SkinPoint(x: candR + 4.0, y: bottom * 0.31)
                ct = SkinPoint(x: max(cs.x + candR * 1.25, w - candR - 4.0), y: bottom * 0.66)
                if ct.distance(to: cs) >= candR * 2.08 || candR <= w * 0.18 {
                    break
                }
                candR *= 0.97
                guardIter += 1
            }
            r = max(1.0, candR)
            s = cs
            t = ct
        case .portrait:
            // Exact Android TapeDeck.kt `ReelLayout.PORTRAIT` parity:
            // supply reel anchored flush in the upper-right corner (`y = r`),
            // take-up reel anchored on the lower-left right above the track title (`y = bottom - r`).
            var candR = min(w * 0.40, bottom * 0.50)
            var cs = SkinPoint.zero
            var ct = SkinPoint.zero
            var guardIter = 0
            while guardIter < 48 {
                cs = SkinPoint(x: w * 0.80, y: candR)
                ct = SkinPoint(x: w * 0.18, y: bottom - candR)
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
        self.sensorAlong = hasTransport ? 0.26 : 0.20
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
            let runY = min(bottom - 2.0 * pRad - 14.0, s.y + r * 1.24 + rRad)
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

        case .staggered:
            // Android TapeDeck.kt STAGGERED: 1 left roller -> capstan gap directly into take-up reel.
            let rRad = r * 0.06
            let gRad = r * 0.055
            let cRad = r * 0.032
            let pRad = r * 0.075
            let rawCornerY = max(t.y, s.y + r * 1.18 + rRad)
            let maxCornerY = max(0.0, bottom - rRad - 2.0 * pRad - 14.0)
            let cornerY = min(rawCornerY, maxCornerY)
            let runY = cornerY + rRad
            let firstRoller = SkinPoint(x: max(rRad * 1.6, s.x - r * 0.50), y: cornerY)
            let gap = SkinPoint(x: t.x - r * 1.12, y: runY)

            self.partUnit = r
            self.rollerRadius = rRad
            self.guideRadius = gRad
            self.capstanRadius = cRad
            self.pinchRadius = pRad
            self.guide = .zero
            self.rollers = [firstRoller]
            self.capstanGap = gap
            self.capstan = SkinPoint(x: gap.x, y: gap.y - cRad)
            self.pinch = SkinPoint(x: gap.x, y: gap.y + pRad)
            self.runStart = SkinPoint(x: firstRoller.x, y: runY)
            self.runEnd = gap
            self.runNormalSign = 1.0
            self.tapeNodes = [
                TapePathNode(center: firstRoller, radius: rRad),
                TapePathNode(center: gap, radius: 0),
            ]

        case .cropped:
            // Android TapeDeck.kt CROPPED: 1 left roller inside x >= margin, scaled partUnit `u`
            // so the head, capstan, and pinch roller never clip off the bottom edge.
            let leftRollerX = max(s.x - r * 0.50, r * 0.12)
            let capstanGapX = t.x - r * 1.12
            let runLen = max(0.0, capstanGapX - leftRollerX)
            let verticalSupplyRoom = max(0.0, bottom - s.y - r) / 0.44
            let verticalTakeUpRoom = max(0.0, bottom - t.y) / 0.26
            let u = max(0.0, min(r, runLen * 0.95, verticalSupplyRoom, verticalTakeUpRoom))
            let rRad = u * 0.06
            let gRad = r * 0.055
            let cRad = u * 0.032
            let pRad = u * 0.075
            let rawCornerY = max(t.y, s.y + r + u * 0.22)
            let maxCornerY = max(0.0, bottom - rRad - 2.0 * pRad - 14.0)
            let cornerY = min(rawCornerY, maxCornerY)
            let runY = cornerY + rRad
            let firstRoller = SkinPoint(x: leftRollerX, y: cornerY)
            let gap = SkinPoint(x: capstanGapX, y: runY)

            self.partUnit = u
            self.rollerRadius = rRad
            self.guideRadius = gRad
            self.capstanRadius = cRad
            self.pinchRadius = pRad
            self.guide = .zero
            self.rollers = [firstRoller]
            self.capstanGap = gap
            self.capstan = SkinPoint(x: gap.x, y: gap.y - cRad)
            self.pinch = SkinPoint(x: gap.x, y: gap.y + pRad)
            self.runStart = SkinPoint(x: leftRollerX, y: runY)
            self.runEnd = gap
            self.runNormalSign = 1.0
            self.tapeNodes = [
                TapePathNode(center: firstRoller, radius: rRad),
                TapePathNode(center: gap, radius: 0),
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
            // Level (2 rollers) or Staggered/Cropped (1 left roller -> capstanGap -> takeUp):
            if let r0 = rollers.first {
                pts.append(SkinPoint(x: r0.x, y: r0.y + rollerRadius))
            }
            if let gap = capstanGap {
                pts.append(gap)
            }
            if rollers.count > 1 {
                let r1 = rollers[1]
                pts.append(SkinPoint(x: r1.x, y: r1.y + rollerRadius))
            }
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

    /// Both external tangent points from `toward` to `(center, radius)`, or `nil` if `toward` is inside the circle.
    public static func tangentPoints(
        onCircle center: SkinPoint,
        radius: Double,
        toward target: SkinPoint
    ) -> (SkinPoint, SkinPoint)? {
        let diff = target - center
        let dist = diff.length
        guard dist > radius + 1e-3, radius > 0 else { return nil }
        let base = atan2(diff.y, diff.x)
        let offset = acos(max(-1.0, min(1.0, radius / dist)))
        let p1 = SkinPoint(x: center.x + cos(base + offset) * radius, y: center.y + sin(base + offset) * radius)
        let p2 = SkinPoint(x: center.x + cos(base - offset) * radius, y: center.y + sin(base - offset) * radius)
        return (p1, p2)
    }

    /// Exact Android `TapeDeck.kt` `packTangent`: chooses the external tangent on a CCW-rotating reel
    /// where the magnetic tape moves in the same direction as the reel's outer edge.
    public static func packTangent(
        center: SkinPoint,
        radius: Double,
        other: SkinPoint,
        leaving: Bool
    ) -> SkinPoint {
        guard let (p1, p2) = tangentPoints(onCircle: center, radius: radius, toward: other) else {
            return other
        }
        func agrees(_ p: SkinPoint) -> Bool {
            let out = p - center
            let travel = leaving ? (other - p) : (p - other)
            // Counter-clockwise edge tangent in screen coordinates (y-down) is (out.y, -out.x).
            return out.y * travel.x - out.x * travel.y > 0.0
        }
        return agrees(p1) ? p1 : p2
    }

    /// Picks the tangent point on `(center, radius)` facing `toward` that lies further from `awayFrom`
    /// (so the tape wraps the outside of a guide roller).
    public static func outsideTangentPoint(
        center: SkinPoint,
        radius: Double,
        toward: SkinPoint,
        awayFrom: SkinPoint
    ) -> SkinPoint {
        guard let (p1, p2) = tangentPoints(onCircle: center, radius: radius, toward: toward) else {
            let away = center - awayFrom
            let len = max(1e-3, away.length)
            return center + (away / len) * radius
        }
        return p1.distance(to: awayFrom) >= p2.distance(to: awayFrom) ? p1 : p2
    }

    /// Angle in degrees of `point` around `center` (`0°` = +X, `90°` = +Y in screen coordinates).
    public static func angleAroundDegrees(center: SkinPoint, point: SkinPoint) -> Double {
        atan2(point.y - center.y, point.x - center.x) * (180.0 / .pi)
    }

    /// Shortest signed angular sweep in degrees from `fromDeg` to `toDeg` in `(-180, 180]`.
    public static func shortestTurnDegrees(from fromDeg: Double, to toDeg: Double) -> Double {
        var delta = (toDeg - fromDeg).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 { delta -= 360.0 }
        if delta <= -180.0 { delta += 360.0 }
        return delta
    }

    /// Describes one wrapped roller or zero-radius pass-through step along the magnetic tape path.
    public enum TapeNodeStep: Sendable, Equatable {
        case passThrough(SkinPoint)
        case rollerArc(
            center: SkinPoint,
            radius: Double,
            entry: SkinPoint,
            exit: SkinPoint,
            startAngleDeg: Double,
            sweepAngleDeg: Double
        )
    }

    /// Complete continuous magnetic tape path geometry matching Android `TapeDeck.kt` `fillTapePath`.
    public struct TapeContinuousPathSpec: Sendable, Equatable {
        public let supplyCenter: SkinPoint
        public let supplyTurnRadius: Double
        public let supplyExit: SkinPoint
        public let supplyWrapStartDeg: Double
        public let supplyWrapSweepDeg: Double
        public let steps: [TapeNodeStep]
        public let takeUpCenter: SkinPoint
        public let takeUpTurnRadius: Double
        public let takeUpEntry: SkinPoint
        public let takeUpWrapStartDeg: Double
        public let takeUpWrapSweepDeg: Double
    }

    /// Computes the exact continuous wrapped tape path (supply wrap -> outside rollers/capstan -> take-up wrap).
    public func continuousTapePath(progress: Double) -> TapeContinuousPathSpec? {
        guard radius > 1.0, let firstNode = tapeNodes.first, let lastNode = tapeNodes.last else {
            return nil
        }
        let p = max(0.0, min(1.0, progress))
        let tapeWidth = radius * Self.tapeThicknessFraction
        let supplyTurn = max(0.5, packRadius(fraction: 1.0 - p) - tapeWidth * 0.5)
        let takeUpTurn = max(0.5, packRadius(fraction: p) - tapeWidth * 0.5)

        let start = Self.packTangent(center: supply, radius: supplyTurn, other: firstNode.center, leaving: true)
        let end = Self.packTangent(center: takeUp, radius: takeUpTurn, other: lastNode.center, leaving: false)

        let supplyExitDeg = Self.angleAroundDegrees(center: supply, point: start)
        let takeUpEntryDeg = Self.angleAroundDegrees(center: takeUp, point: end)

        var steps: [TapeNodeStep] = []
        steps.reserveCapacity(tapeNodes.count)
        var previous = start
        for i in tapeNodes.indices {
            let node = tapeNodes[i]
            let next = (i + 1 < tapeNodes.count) ? tapeNodes[i + 1].center : end
            let c = node.center
            if node.radius < 0.5 {
                steps.append(.passThrough(c))
                previous = c
                continue
            }
            let rawPrev = previous - c
            let toPrev = rawPrev / max(0.001, rawPrev.length)
            let rawNext = next - c
            let toNext = rawNext / max(0.001, rawNext.length)
            let inside = c + (toPrev + toNext) * (radius * 4.0)
            let entry = Self.outsideTangentPoint(center: c, radius: node.radius, toward: previous, awayFrom: inside)
            let exit = Self.outsideTangentPoint(center: c, radius: node.radius, toward: next, awayFrom: inside)
            let fromDeg = Self.angleAroundDegrees(center: c, point: entry)
            let toDeg = Self.angleAroundDegrees(center: c, point: exit)
            let sweep = Self.shortestTurnDegrees(from: fromDeg, to: toDeg)
            steps.append(.rollerArc(
                center: c,
                radius: node.radius,
                entry: entry,
                exit: exit,
                startAngleDeg: fromDeg,
                sweepAngleDeg: sweep
            ))
            previous = exit
        }

        return TapeContinuousPathSpec(
            supplyCenter: supply,
            supplyTurnRadius: supplyTurn,
            supplyExit: start,
            supplyWrapStartDeg: supplyExitDeg + Self.packWrapDegrees,
            supplyWrapSweepDeg: -Self.packWrapDegrees,
            steps: steps,
            takeUpCenter: takeUp,
            takeUpTurnRadius: takeUpTurn,
            takeUpEntry: end,
            takeUpWrapStartDeg: takeUpEntryDeg,
            takeUpWrapSweepDeg: -Self.packWrapDegrees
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
        self.endMs = max(ReChordSafeMath.saturatingAdd(startMs, 1), endMs)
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
                let end = max(ReChordSafeMath.saturatingAdd(start, 1), w.endMs)
                let parts = splitPosterTokens(w.text)
                if parts.isEmpty { continue }
                if parts.count == 1 {
                    result.append(PosterTimedWord(text: parts[0], startMs: start, endMs: end))
                } else {
                    let totalSpan = Double(ReChordSafeMath.saturatingSubtract(end, start))
                    let weights = parts.map { Double($0.count) + 1.5 }
                    let totalWeight = max(1.0, weights.reduce(0, +))
                    var cursor = Double(start)
                    let endMinusOne = max(start, ReChordSafeMath.saturatingSubtract(end, 1))
                    for (idx, part) in parts.enumerated() {
                        let partStart = idx == 0 ? start : min(endMinusOne, max(start, ReChordSafeMath.safeInt64(cursor, min: start, max: endMinusOne, default: start)))
                        let len = max(1.0, totalSpan * weights[idx] / totalWeight)
                        cursor += len
                        let minPartEnd = min(end, ReChordSafeMath.saturatingAdd(partStart, 1))
                        let partEnd = idx == parts.count - 1 ? end : min(end, max(minPartEnd, ReChordSafeMath.safeInt64(cursor, min: minPartEnd, max: end, default: end)))
                        result.append(PosterTimedWord(text: part, startMs: partStart, endMs: partEnd))
                    }
                }
            }
            return result
        }

        let words = splitPosterTokens(line.text)
        guard !words.isEmpty else { return [] }
        let lineEnd = max(ReChordSafeMath.saturatingAdd(line.timeMs, 600), line.sungUntilMs ?? nextStartMs ?? ReChordSafeMath.saturatingAdd(line.timeMs, 4_000))
        let singing = min(Double(words.count) * 900.0, Double(ReChordSafeMath.saturatingSubtract(lineEnd, line.timeMs)) * 0.86)
        let weights = words.map { Double($0.count) + 1.5 }
        let total = max(1.0, weights.reduce(0, +))
        var cursor = Double(line.timeMs)
        return words.enumerated().map { idx, word in
            let len = max(1.0, singing * weights[idx] / total)
            let start = ReChordSafeMath.safeInt64(cursor, min: 0)
            let end = max(ReChordSafeMath.saturatingAdd(start, 1), ReChordSafeMath.safeInt64(cursor + len, min: start))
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
                return max(entries[i - 1].line.timeMs, ReChordSafeMath.saturatingSubtract(start, enterLeadMs))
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
        let count = min(entries.count, min(ends.count, enterAts.count))
        guard count > 0 else { return [] }
        var gaps: [PosterInterlude] = []
        if entries[0].line.timeMs >= minInterludeGapMs {
            gaps.append(PosterInterlude(startMs: 300, endMs: enterAts[0], afterIndex: -1, side: sideOf(entries[0], duet: duet, rtl: rtl)))
        }
        if count > 1 {
            for i in 0..<(count - 1) {
                let next = i + 1
                if ReChordSafeMath.saturatingSubtract(entries[next].line.timeMs, ends[i]) >= minInterludeGapMs {
                    let start = ReChordSafeMath.saturatingAdd(ends[i], gapExitDelayMs + 250)
                    if ReChordSafeMath.saturatingSubtract(enterAts[next], start) > 1_500 {
                        gaps.append(PosterInterlude(startMs: start, endMs: enterAts[next], afterIndex: i, side: sideOf(entries[next], duet: duet, rtl: rtl)))
                    }
                }
            }
        }
        return gaps
    }

    public static func overlaps(entries: [PosterLineEntry], ends: [Int64]) -> [Bool] {
        let count = entries.count
        return entries.indices.map { i in
            guard i < count - 1, i < ends.count else { return false }
            let cur = entries[i]
            let next = entries[i + 1]
            let crossVoice = next.isBackground || cur.isBackground || next.line.alignment != cur.line.alignment
            let toleranceMs: Int64 = crossVoice ? 100 : 250
            return ReChordSafeMath.saturatingSubtract(ends[i], toleranceMs) > next.line.timeMs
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
            guard next < entries.count,
                  index < ends.count,
                  next < enterAts.count,
                  index < overlaps.count else { return nil }
            if interludeAfterSet.contains(index) {
                return min(enterAts[next], ReChordSafeMath.saturatingAdd(ends[index], gapExitDelayMs))
            }
            if overlaps[index] {
                return ReChordSafeMath.saturatingAdd(ends[index], 150)
            }
            let lo = enterAts[next]
            let hi = max(lo, entries[next].line.timeMs)
            return min(hi, max(lo, ReChordSafeMath.saturatingSubtract(ends[index], 100)))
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

// MARK: - 5. Speaker Driver Geometry, Arc Scrubber & Spring Physics (Upstream v1.31.0 SpeakerDriver.kt Parity)

/// Seek arc span in degrees clockwise from 12 o'clock.
public struct SpeakerArc: Sendable, Equatable {
    public let start: Double
    public let end: Double

    public var sweep: Double { end - start }

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public static let cropped = SpeakerArc(start: 20.0, end: 165.0)
    public static let full = SpeakerArc(start: -140.0, end: 140.0)

    public func angle(forProgress progress: Double) -> Double {
        start + min(1.0, max(0.0, progress)) * sweep
    }

    /// Maps an angle clockwise from 12 o'clock to `[0, 1]`; touches in the bottom/side gap clamp to the nearer end.
    public func progress(forAngle angle: Double) -> Double {
        guard angle.isFinite, start.isFinite, end.isFinite, abs(sweep) > 1e-6 else { return 0.0 }
        let gapMiddle = (end + start + 360.0) * 0.5
        let lo = gapMiddle - 360.0
        var offset = (angle - lo).truncatingRemainder(dividingBy: 360.0)
        if offset < 0 { offset += 360.0 }
        let a = lo + offset
        return ReChordSafeMath.clampedFinite((a - start) / sweep, min: 0.0, max: 1.0, default: 0.0)
    }
}

/// Pure geometry & touch projection for the Speaker skin driver (`SpeakerDriver.kt` parity).
public struct SpeakerDriverGeometry: Sendable, Equatable {
    public static let screwFraction: Double = 0.962
    public static let arcFraction: Double = 0.915
    public static let gasketFraction: Double = 0.885
    public static let surroundOuterFraction: Double = 0.86
    public static let coneFraction: Double = 0.72
    public static let capFraction: Double = 0.33
    public static let screwAngles: [Double] = [-10, 35, 80, 125, 170, 215, 260, 305]
    public static let coneTravel: Double = 0.07
    public static let screenTravel: Double = 0.045
    public static let fallbackBpm: Double = 118.0

    /// Whether moving from `shown` to `next` shifts an edge traveling `travelPx` at full excursion
    /// far enough (>= 0.25 px) to warrant a redraw (upstream `SpeakerDriver.kt` v1.32.0 parity).
    public static func coneMoved(shown: Double, next: Double, travelPx: Double) -> Bool {
        guard next.isFinite else { return false }
        guard shown.isFinite, travelPx.isFinite, travelPx > 0.0 else { return true }
        return abs(next - shown) * travelPx >= 0.25
    }

    /// Where the surround's crest sits across its width with the cone at `push`: 0 at the cone, 1 at the frame
    /// (exact Android `SpeakerDriver.kt` `surroundCrest` parity).
    public static func surroundCrest(push: Double) -> Double {
        ReChordSafeMath.clampedFinite(0.5 - 0.17 * push, min: 0.25, max: 0.65, default: 0.5)
    }

    private static let handleReach: Double = 0.105
    private static let handleDepth: Double = 0.09
    private static let handleTouch: Double = 0.05

    private struct HandleRect: Sendable, Equatable {
        let minX: Double
        let minY: Double
        let maxX: Double
        let maxY: Double
    }

    public let radius: Double
    public let center: SkinPoint
    public let arc: SpeakerArc
    public let screwTurn: Double
    private let handleRect: HandleRect?

    public var arcRadius: Double { radius * Self.arcFraction }
    public var gasketRadius: Double { radius * Self.gasketFraction }
    public var surroundOuterRadius: Double { radius * Self.surroundOuterFraction }
    public var coneRadius: Double { radius * Self.coneFraction }
    public var capRadius: Double { radius * Self.capFraction }
    public var screwRadius: Double { radius * Self.screwFraction }

    public init(
        stageSize: SkinSize,
        mountTopInset: Double = 0,
        maxDiscBottom: Double? = nil,
        landscape: Bool = false,
        whole: Bool = false,
        centered: Bool = false,
        full: Bool = false
    ) {
        let w = max(1.0, stageSize.width)
        let h = max(1.0, stageSize.height)

        if centered || landscape {
            self.handleRect = nil
        } else {
            self.handleRect = HandleRect(
                minX: w * (0.5 - Self.handleReach),
                minY: 0,
                maxX: w * (0.5 + Self.handleReach),
                maxY: mountTopInset + w * Self.handleTouch
            )
        }

        let resolvedRadius: Double
        let resolvedCenter: SkinPoint
        if centered {
            resolvedRadius = min(w, h) * 0.46
            resolvedCenter = SkinPoint(x: w * 0.5, y: h * 0.5)
        } else if full && !landscape {
            let top = mountTopInset + w * 0.05
            let bottom = (maxDiscBottom != nil && (maxDiscBottom ?? 0) > 0) ? (maxDiscBottom ?? h * 0.62) : (h * 0.62)
            resolvedRadius = max(1.0, min(w * 0.44, (bottom - top) * 0.5))
            resolvedCenter = SkinPoint(x: w * 0.5, y: top + resolvedRadius)
        } else if landscape && (whole || full) {
            // Exact Android SpeakerGeometry -> RecordGeometry(landscape = true, wholeDisc = true).
            let r = max(1.0, min(h * 0.48, w * 0.405))
            resolvedRadius = r
            resolvedCenter = SkinPoint(x: r + w * 0.025, y: h * 0.50)
        } else if !landscape && whole {
            // Exact Android SpeakerGeometry -> RecordGeometry(landscape = false, wholeDisc = true).
            let base = min(w * 0.405, h * 0.446)
            let raw = (maxDiscBottom != nil && (maxDiscBottom ?? 0) > 0) ? min(base, (maxDiscBottom ?? 0) * 0.5) : base
            let r = max(1.0, raw)
            resolvedRadius = r
            resolvedCenter = SkinPoint(x: r + w * 0.025, y: r)
        } else {
            // Portrait close-up and landscape close-up: exact Android RecordGeometry reuse.
            let record = VinylTonearmGeometry(
                stageSize: stageSize,
                landscape: landscape,
                fullDisc: false,
                mountTopInset: mountTopInset,
                maxDiscBottom: maxDiscBottom
            )
            resolvedRadius = record.platterRadius
            resolvedCenter = record.platterCenter
        }

        self.radius = resolvedRadius
        self.center = resolvedCenter

        // Compute arc start clear of portrait top pull-handle
        let rawArcRadius = resolvedRadius * Self.arcFraction
        func pointAtRaw(_ deg: Double, _ dist: Double) -> SkinPoint {
            let rad = deg * .pi / 180.0
            return SkinPoint(x: resolvedCenter.x + sin(rad) * dist, y: resolvedCenter.y - cos(rad) * dist)
        }

        let clearedStart: Double
        if centered || full || landscape {
            clearedStart = SpeakerArc.cropped.start
        } else {
            var start = SpeakerArc.cropped.start
            for angleInt in Int(SpeakerArc.cropped.start)...70 {
                let pt = pointAtRaw(Double(angleInt), rawArcRadius)
                let under = abs(pt.x - w * 0.5) < w * Self.handleReach && pt.y < mountTopInset + w * Self.handleDepth
                if under {
                    start = Double(angleInt) + 1.0
                }
            }
            clearedStart = start
        }

        if full && !centered {
            self.arc = .full
        } else if clearedStart > SpeakerArc.cropped.start {
            self.arc = SpeakerArc(start: clearedStart, end: SpeakerArc.cropped.end)
        } else {
            self.arc = .cropped
        }

        if centered {
            self.screwTurn = 0.0
        } else if full {
            self.screwTurn = -12.5
        } else if landscape {
            self.screwTurn = 0.0
        } else {
            let handlePt = SkinPoint(x: w * 0.5, y: mountTopInset + w * Self.handleTouch * 0.5)
            let angle = atan2(handlePt.x - resolvedCenter.x, -(handlePt.y - resolvedCenter.y)) * 180.0 / .pi
            let under = angle - 12.5
            self.screwTurn = under - 45.0 * floor(under / 45.0 + 0.5)
        }
    }

    /// Point at `angle` degrees clockwise from 12 o'clock at `distance` from center.
    public func point(atAngle angle: Double, distance: Double) -> SkinPoint {
        let rad = angle * .pi / 180.0
        return SkinPoint(x: center.x + sin(rad) * distance, y: center.y - cos(rad) * distance)
    }

    public func knobPoint(progress: Double) -> SkinPoint {
        point(atAngle: arc.angle(forProgress: progress), distance: arcRadius)
    }

    /// Angle of `point` in degrees clockwise from 12 o'clock (`-180...180`).
    public func angle(of point: SkinPoint) -> Double {
        atan2(point.x - center.x, -(point.y - center.y)) * 180.0 / .pi
    }

    public func progress(at point: SkinPoint) -> Double {
        arc.progress(forAngle: angle(of: point))
    }

    /// True if `point` hits the curved seek arc within `tolerance` pt and outside the pull-handle exclusion zone.
    public func isOnArc(_ point: SkinPoint, tolerance: Double) -> Bool {
        if let h = handleRect,
           point.x >= h.minX && point.x <= h.maxX && point.y >= h.minY && point.y <= h.maxY {
            return false
        }
        let d = point.distance(to: center)
        guard abs(d - arcRadius) <= tolerance else { return false }
        let a = angle(of: point)
        return a >= arc.start - 12.0 && a <= arc.end + 12.0
    }

    /// How hard a tap at `point` hits the cone: 1.0 on the screen cap, easing down to 0.55 at the rim; 0 off the cone
    /// (exact Android `SpeakerGeometry.punchAt` parity).
    public func punchStrength(at point: SkinPoint) -> Double {
        let d = point.distance(to: center)
        guard radius > 0, d <= coneRadius else { return 0.0 }
        let span = max(1e-6, coneRadius - capRadius)
        let t = ReChordSafeMath.clampedFinite((d - capRadius) / span, min: 0.0, max: 1.0, default: 0.0)
        let eased = t * t * (3.0 - 2.0 * t)
        return 1.0 - 0.45 * eased
    }
}

/// Damped suspension physics for the Speaker driver cone (matching `SpeakerSpring` in `SpeakerDriver.kt`).
public struct SpeakerSpringPhysics: Sendable, Equatable {
    public static let minExcursion: Double = -0.7
    public static let maxExcursion: Double = 1.4
    private static let hz: Double = 9.0
    private static let damping: Double = 0.5
    private static let kickPush: Double = 1.2
    private static let kickVelocity: Double = 14.0

    public private(set) var position: Double = 0.0
    private var velocity: Double = 0.0
    private var push: Double = 0.0
    private var draw: Double = 0.0

    public init() {}

    public mutating func kick(strength: Double) {
        guard strength.isFinite else { return }
        let s = max(0.0, min(5.0, strength))
        push = min(2.0, push + s * Self.kickPush)
        velocity = ReChordSafeMath.clampedFinite(velocity + s * Self.kickVelocity, min: -100.0, max: 100.0, default: 0.0)
    }

    public mutating func step(dt: Double, rest: Double) {
        guard dt.isFinite, rest.isFinite else { return }
        let safeRest = max(-2.0, min(2.0, rest))
        let w = 2.0 * .pi * Self.hz
        var left = min(0.05, max(0.0, dt))
        while left > 0 {
            let h = min(left, 0.004)
            push *= exp(-h / 0.15)
            draw += (push - draw) * h / 0.2
            let target = safeRest + push - 0.8 * draw
            velocity += (-w * w * (position - target) - 2.0 * Self.damping * w * velocity) * h
            if !velocity.isFinite { velocity = 0 }
            position = ReChordSafeMath.clampedFinite(position + velocity * h, min: Self.minExcursion, max: Self.maxExcursion, default: 0.0)
            left -= h
        }
    }

    public var isSettled: Bool {
        abs(position) < 0.002 && abs(velocity) < 0.02 && push < 0.002 && draw < 0.002
    }

    public mutating func reset() {
        position = 0
        velocity = 0
        push = 0
        draw = 0
    }
}

/// Secondary looser follower for the center screen inside the speaker cone.
public struct SpeakerFollowerPhysics: Sendable, Equatable {
    public private(set) var position: Double = 0.0
    private var velocity: Double = 0.0

    public init() {}

    public mutating func step(dt: Double, target: Double) {
        guard dt.isFinite, target.isFinite else { return }
        let safeTarget = max(-2.0, min(2.0, target))
        let w = 2.0 * .pi * 5.0
        var left = min(0.05, max(0.0, dt))
        while left > 0 {
            let h = min(left, 0.004)
            velocity += (w * w * (safeTarget - position) - w * velocity) * h
            if !velocity.isFinite { velocity = 0 }
            position = ReChordSafeMath.clampedFinite(position + velocity * h, min: -1.0, max: 1.6, default: 0.0)
            left -= h
        }
    }

    public var isSettled: Bool {
        abs(position) < 0.002 && abs(velocity) < 0.02
    }

    public mutating func reset() {
        position = 0
        velocity = 0
    }
}

/// Pure RGB color triple (zero UIKit/SwiftUI allocation) for deterministic Speaker palette math & cache keys.
public struct SpeakerRGB: Sendable, Equatable, Hashable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = ReChordSafeMath.clampedFinite(r, min: 0.0, max: 1.0, default: 0.0)
        self.g = ReChordSafeMath.clampedFinite(g, min: 0.0, max: 1.0, default: 0.0)
        self.b = ReChordSafeMath.clampedFinite(b, min: 0.0, max: 1.0, default: 0.0)
    }

    public func blended(with other: SpeakerRGB, fraction: Double) -> SpeakerRGB {
        let t = ReChordSafeMath.clampedFinite(fraction, min: 0.0, max: 1.0, default: 0.0)
        return SpeakerRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }

    /// Quantized 24-bit sRGB key for deterministic texture cache hashing without floating-point drift.
    public var quantizedRGB24: UInt32 {
        let ri = UInt32(ReChordSafeMath.safeRoundedInt(r * 255.0, min: 0, max: 255)) & 0xFF
        let gi = UInt32(ReChordSafeMath.safeRoundedInt(g * 255.0, min: 0, max: 255)) & 0xFF
        let bi = UInt32(ReChordSafeMath.safeRoundedInt(b * 255.0, min: 0, max: 255)) & 0xFF
        return (ri << 16) | (gi << 8) | bi
    }

    public static func parseHex(_ hex: String?) -> SpeakerRGB? {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let cleaned = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        return SpeakerRGB(
            r: Double((value >> 16) & 0xFF) / 255.0,
            g: Double((value >> 8) & 0xFF) / 255.0,
            b: Double(value & 0xFF) / 255.0
        )
    }
}

/// Pure RGB palette math for the Speaker driver (`SpeakerDriver.kt` parity, zero `UIColor` allocations).
public struct SpeakerPaletteRGB: Sendable, Equatable, Hashable {
    public let frameLight: SpeakerRGB
    public let frameDark: SpeakerRGB
    public let surround: SpeakerRGB
    public let cone: SpeakerRGB
    public let coneDeep: SpeakerRGB
    public let screw: SpeakerRGB

    public static func resolve(
        finish: SpeakerConeFinish,
        colorMode: SpeakerColorMode,
        customColorHex: String?,
        albumPrimaryRGB: SpeakerRGB
    ) -> SpeakerPaletteRGB {
        let baseGraphite = SpeakerRGB(r: 0.369, g: 0.373, b: 0.439) // #5E5F70
        let tone: SpeakerRGB
        switch colorMode {
        case .graphite:
            tone = baseGraphite
        case .album:
            let isPureWhite = albumPrimaryRGB.r >= 0.995 && albumPrimaryRGB.g >= 0.995 && albumPrimaryRGB.b >= 0.995
            let usable = isPureWhite ? baseGraphite : albumPrimaryRGB
            tone = SpeakerRGB(r: 0.227, g: 0.231, b: 0.282).blended(with: usable, fraction: 0.60)
        case .custom:
            tone = SpeakerRGB.parseHex(customColorHex) ?? baseGraphite
        }

        let coneColor: SpeakerRGB
        switch finish {
        case .aluminum:
            coneColor = SpeakerRGB(r: 0.663, g: 0.671, b: 0.714).blended(with: tone, fraction: 0.35)
        case .woven:
            coneColor = SpeakerRGB(r: 0.235, g: 0.239, b: 0.282).blended(with: tone, fraction: 0.55)
        case .paper:
            coneColor = tone
        }

        return SpeakerPaletteRGB(
            frameLight: SpeakerRGB(r: 0.231, g: 0.235, b: 0.290).blended(with: tone, fraction: 0.22),
            frameDark: SpeakerRGB(r: 0.110, g: 0.114, b: 0.145).blended(with: tone, fraction: 0.10),
            surround: SpeakerRGB(r: 0.090, g: 0.094, b: 0.122).blended(with: tone, fraction: 0.10),
            cone: coneColor,
            coneDeep: coneColor.blended(with: SpeakerRGB(r: 0.082, g: 0.086, b: 0.110), fraction: 0.45),
            screw: SpeakerRGB(r: 0.557, g: 0.565, b: 0.612)
        )
    }
}

/// Real-time bass envelope & beat onset detector for driving the Speaker cone excursion.
public struct SpeakerBeatDetector: Sendable, Equatable {
    private static let quietest: Double = 0.15
    private var slow: Double = 0
    private var peak: Double = 0
    private var average: Double = 0
    private var level: Double = 0
    private var last: Double = 0
    private var sinceKick: Double = 1.0

    public init() {}

    public mutating func reset() {
        slow = 0
        peak = 0
        average = 0
        level = 0
        last = 0
        sinceKick = 1.0
    }

    public var sway: Double {
        1.2 * (level - 0.75 * average)
    }

    public mutating func feed(heard: Double, dt: Double) -> Double {
        guard heard.isFinite, dt.isFinite, dt >= 0 else { return 0.0 }
        let safeHeard = max(0.0, min(10.0, heard))
        let safeDt = min(1.0, dt)
        sinceKick = min(60.0, sinceKick + safeDt)
        peak = max(safeHeard, peak * exp(-safeDt / 8.0))
        let bass = safeHeard / max(peak, Self.quietest)
        let rise = bass - slow
        let onset = rise > 0.10 && bass > last && sinceKick >= 0.11
        slow += rise * (1.0 - exp(-safeDt / 0.25))
        average += (bass - average) * (1.0 - exp(-safeDt / 1.2))
        level += (bass - level) * (1.0 - exp(-safeDt / (bass > level ? 0.07 : 0.25)))
        last = bass
        guard onset else { return 0.0 }
        sinceKick = 0.0
        return ReChordSafeMath.clampedFinite((0.35 + 1.4 * rise) * (0.5 + 0.5 * bass * bass), min: 0.0, max: 1.05, default: 0.0)
    }

    public static func fallbackBreath(seconds: Double) -> Double {
        guard seconds.isFinite else { return 0.0 }
        let turn = 2.0 * .pi * seconds
        return 0.13 * sin(turn * 0.7) + 0.06 * sin(turn * 1.9)
    }

    public static func fallbackBeat(from: Double, to: Double) -> Bool {
        guard from.isFinite, to.isFinite else { return false }
        let period = 60.0 / SpeakerDriverGeometry.fallbackBpm
        return floor(to / period) > floor(from / period)
    }

    public static func fallbackKick(seconds: Double) -> Double {
        guard seconds.isFinite else { return 0.6 }
        let beatIndex = ReChordSafeMath.safeInt64(floor(seconds * SpeakerDriverGeometry.fallbackBpm / 60.0))
        return beatIndex % 2 == 0 ? 1.0 : 0.6
    }
}

// MARK: - 6. Inline Music Video Aspect Layout Math (Upstream v1.31.0 MusicVideoLayout.kt Parity)

/// Pure fitting math for inline Music Video containers (Square 1:1 vs Original aspect ratio).
public enum VideoBoxLayoutMath: Sendable {
    public static let minAspect: Double = 0.45
    public static let maxAspect: Double = 2.6

    /// Fits an inline music video container inside `maxWidth` × `maxHeight`:
    /// - `square == true`: largest 1:1 square that fits (picture crops to fill cleanly).
    /// - `square == false`: largest box at the video's true original aspect ratio clamped to `[0.45, 2.6]`.
    public static func computeVideoBoxSize(
        maxWidth: Double,
        maxHeight: Double,
        videoAspect: Double,
        square: Bool
    ) -> SkinSize {
        let w = max(1.0, maxWidth)
        let h = max(1.0, maxHeight)
        if square {
            let side = min(w, h)
            return SkinSize(width: side, height: side)
        }
        let ratio: Double
        if videoAspect.isFinite && videoAspect > 0 {
            ratio = min(maxAspect, max(minAspect, videoAspect))
        } else {
            ratio = 16.0 / 9.0
        }
        let fitW = min(w, h * ratio)
        let fitH = fitW / ratio
        return SkinSize(width: fitW, height: fitH)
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

// MARK: - 8. Speaker Track-Change Choreography Curve (Android SpeakerDriver.kt `SpeakerSwap` Parity)

/// Pure timeline evaluation for the 820 ms Speaker song-change sequence:
/// rings dim, center screen powers down, cone draws inward (anticipation), then the new song
/// flickers on and lands with a bass kick and subtle cabinet jolt.
public struct SpeakerSwapCurve: Sendable, Equatable {
    public static let durationSeconds: Double = 0.820
    public static let dimmedT: Double = 240.0 / 820.0
    public static let offFromT: Double = 120.0 / 820.0
    public static let offT: Double = 260.0 / 820.0
    public static let onFromT: Double = 440.0 / 820.0
    public static let pullFromT: Double = 520.0 / 820.0
    public static let landsT: Double = 600.0 / 820.0
    public static let kickStrength: Double = 1.4
    public static let joltDurationSeconds: Double = 0.090

    public let time: Double
    /// Share of music motion still reaching the cone (`1 -> 0 -> 1`).
    public let powerDown: Double
    /// Brightness of the seek arc and perimeter rings (`1 -> 0.4 -> 1`).
    public let glow: Double
    /// Brightness of the outgoing song's center screen (`1 -> 0`).
    public let screenOld: Double
    /// Brightness of the incoming song's center screen (`0 -> flicker -> 1`).
    public let screenNew: Double
    /// Inward cone pull before the kick (`0 -> -0.45 -> 0`).
    public let anticipation: Double

    public init(t: Double) {
        let clamped = min(1.0, max(0.0, t))
        self.time = clamped

        func ease(_ x: Double) -> Double {
            let u = min(1.0, max(0.0, x))
            return u * u * (3.0 - 2.0 * u)
        }

        self.powerDown = clamped >= Self.landsT ? 1.0 : 1.0 - ease(clamped / Self.dimmedT)

        if clamped < Self.dimmedT {
            self.glow = 1.0 - 0.6 * ease(clamped / Self.dimmedT)
        } else if clamped < Self.landsT {
            self.glow = 0.4
        } else {
            self.glow = 0.4 + 0.6 * ease((clamped - Self.landsT) / (1.0 - Self.landsT))
        }

        self.screenOld = 1.0 - ease((clamped - Self.offFromT) / (Self.offT - Self.offFromT))

        let uOn = (clamped - Self.onFromT) / (Self.landsT - Self.onFromT)
        if uOn <= 0.0 {
            self.screenNew = 0.0
        } else if uOn >= 1.0 {
            self.screenNew = 1.0
        } else if uOn < 0.35 {
            self.screenNew = 0.6 * (uOn / 0.35)
        } else if uOn < 0.55 {
            self.screenNew = 0.6 - 0.25 * ((uOn - 0.35) / 0.20)
        } else {
            self.screenNew = 0.35 + 0.65 * ease((uOn - 0.55) / 0.45)
        }

        let uPull = (clamped - Self.pullFromT) / (Self.landsT - Self.pullFromT)
        if uPull <= 0.0 || clamped >= Self.landsT {
            self.anticipation = 0.0
        } else {
            self.anticipation = -0.45 * uPull * uPull
        }
    }
}

// MARK: - 14. Default Skin Native Cover Aspect Ratio & Drag-Only Volume Math (v1.32.1 Parity)

/// Fits artwork with native aspect ratio (`width / height`) strictly inside `maxWidth × maxHeight`
/// with zero overflow or overlap (Android `NowPlayingScreen.kt` `fitNativeAspectBox` parity).
public enum NativeCoverAspectMath {
    public static let minAspect: Double = 0.45
    public static let maxAspect: Double = 2.5

    public static func fitNativeAspectBox(
        maxWidth: Double,
        maxHeight: Double,
        aspect: Double?
    ) -> SkinSize {
        guard maxWidth.isFinite, maxHeight.isFinite, maxWidth > 0, maxHeight > 0 else {
            return SkinSize(width: 0, height: 0)
        }
        let ratio: Double
        if let aspect, aspect.isFinite, aspect > 0 {
            ratio = min(maxAspect, max(minAspect, aspect))
        } else {
            ratio = 1.0
        }
        let fitW = min(maxWidth, maxHeight * ratio)
        let fitH = min(maxHeight, fitW / ratio)
        return SkinSize(width: fitW, height: fitH)
    }
}

/// Pure relative-drag math for drag-only volume sliders (Android `ThinSlider.kt` `stepRelativeSlider` parity).
/// Prevents accidental taps or vertical swipes from jumping volume, clamps every step to `0...1` so
/// reversing direction after hitting either rail end has zero dead-zone, and guards zero/non-finite widths.
public enum DragOnlyVolumeMath {
    public static let defaultHorizontalSlop: Double = 8.0

    public static func stepRelativeSlider(
        current: Double,
        dragDeltaPx: Double,
        widthPx: Double,
        isRTL: Bool = false
    ) -> Double {
        let clamped = current.isFinite ? min(1.0, max(0.0, current)) : 0.0
        guard widthPx.isFinite, widthPx > 0, dragDeltaPx.isFinite else {
            return clamped
        }
        let signedDelta = isRTL ? -dragDeltaPx : dragDeltaPx
        return min(1.0, max(0.0, clamped + signedDelta / widthPx))
    }

    public static func shouldEngageHorizontalDrag(
        translationX: Double,
        translationY: Double,
        slop: Double = defaultHorizontalSlop
    ) -> Bool {
        guard translationX.isFinite, translationY.isFinite, slop.isFinite, slop >= 0 else {
            return false
        }
        let absX = abs(translationX)
        let absY = abs(translationY)
        return absX >= slop && absX > absY
    }
}


