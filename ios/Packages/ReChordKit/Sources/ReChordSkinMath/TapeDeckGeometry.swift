import Foundation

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
