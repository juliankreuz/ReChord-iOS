import Foundation
import ReChordCore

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
