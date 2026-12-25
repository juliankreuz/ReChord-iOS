import Foundation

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
