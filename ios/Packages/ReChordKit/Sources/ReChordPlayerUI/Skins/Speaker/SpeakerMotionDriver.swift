// SpeakerSkinView — Swap visual state & 60 Hz cone physics driver.
import CoreGraphics
import Foundation
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Shared Swap Visual State (Arc Glow & Cabinet Jolt Only Update During 820 ms Swap)

@MainActor
@Observable
final class SpeakerSwapVisualState {
    var swapGlow: Double = 1.0
    var jolt: Double = 0.0
    @ObservationIgnored private var lastSubmittedGlow: Double = 1.0
    @ObservationIgnored private var lastSubmittedJolt: Double = 0.0

    /// Checks whether visual state changed without touching `@Observable` properties inside `TimelineView`.
    func claimUpdateIfNeeded(glow: Double, jolt: Double) -> Bool {
        let glowChanged = abs(lastSubmittedGlow - glow) > 0.004 || (glow == 1.0 && lastSubmittedGlow != 1.0)
        let joltChanged = abs(lastSubmittedJolt - jolt) > 0.004 || (jolt == 0.0 && lastSubmittedJolt != 0.0)
        guard glowChanged || joltChanged else { return false }
        lastSubmittedGlow = glow
        lastSubmittedJolt = jolt
        return true
    }

    func update(glow: Double, jolt: Double) {
        lastSubmittedGlow = glow
        lastSubmittedJolt = jolt
        if abs(self.swapGlow - glow) > 0.004 || (glow == 1.0 && self.swapGlow != 1.0) {
            self.swapGlow = glow
        }
        if abs(self.jolt - jolt) > 0.004 || (jolt == 0.0 && self.jolt != 0.0) {
            self.jolt = jolt
        }
    }
}

// MARK: - Reference-Type 60 Hz Cone Physics Driver (Single Pass/Frame, Zero @State Churn)

@MainActor
final class SpeakerMotionDriver {
    struct Ripple: Sendable {
        let originX: Double
        let originY: Double
        let age: Double
        let strength: Double
    }

    struct Frame {
        let conePush: Double
        let screenPush: Double
        let coneScale: CGFloat
        let capScale: CGFloat
        let isSettled: Bool
        let swapGlow: Double
        let screenOldAlpha: Double
        let screenNewAlpha: Double
        let outgoingSong: Song?
        let jolt: Double
        let ripples: [Ripple]
    }

    private struct RippleSlot {
        var startTime: TimeInterval = 0
        var originX: Double = 0
        var originY: Double = 0
        var strength: Double = 0
    }

    private var spring = SpeakerSpringPhysics()
    private var follower = SpeakerFollowerPhysics()
    private var beatDetector = SpeakerBeatDetector()
    private var shownConePos: Double = 0
    private var shownCapPos: Double = 0
    private var lastTickTime: TimeInterval = 0
    private var elapsedPlaySeconds: Double = 0
    private var unheardDuration: Double = 0
    private var didNotifySettled: Bool = true

    // Unified SpeakerSwap + air ripples + cabinet jolt state (1:1 Android SpeakerDriver.kt)
    private var trackedSong: Song? = nil
    private var swapOutgoingSong: Song? = nil
    private var swapStartTime: TimeInterval? = nil
    private var swapDidLandKick: Bool = false
    private var joltStartTime: TimeInterval? = nil
    private var rippleSlots: [RippleSlot] = Array(repeating: RippleSlot(), count: 4)
    private var nextRippleSlot: Int = 0
    private static let rippleDuration: Double = 0.60

    var isSettled: Bool {
        spring.isSettled && follower.isSettled && swapStartTime == nil && joltStartTime == nil
            && shownConePos == 0 && shownCapPos == 0
    }

    var hasActiveSwap: Bool {
        swapStartTime != nil
    }

    func resetClock() {
        lastTickTime = 0
    }

    /// Synchronously reconciles song transitions during `body` evaluation so Frame 0 renders the
    /// outgoing cover art immediately without flashing the incoming track first.
    @discardableResult
    func reconcileSong(_ song: Song?, now: TimeInterval, allowSwap: Bool) -> Bool {
        let previous = trackedSong
        guard previous?.id != song?.id else {
            if let song {
                trackedSong = song
            }
            return false
        }
        trackedSong = song
        beatDetector.reset()
        unheardDuration = 0
        guard allowSwap, let prev = previous, song != nil else {
            swapOutgoingSong = nil
            swapStartTime = nil
            return false
        }
        swapOutgoingSong = prev
        startTrackSwap(at: now)
        return true
    }

    func onTrackChanged() {
        beatDetector.reset()
        unheardDuration = 0
    }

    func startTrackSwap(at now: TimeInterval) {
        swapStartTime = now
        swapDidLandKick = false
        joltStartTime = nil
        didNotifySettled = false
    }

    func emitRipple(at now: TimeInterval, strength: Double, normX: Double = 0, normY: Double = 0) {
        rippleSlots[nextRippleSlot] = RippleSlot(
            startTime: now,
            originX: normX,
            originY: normY,
            strength: min(1.0, max(0.0, strength))
        )
        nextRippleSlot = (nextRippleSlot + 1) % rippleSlots.count
        didNotifySettled = false
    }

    func onPause() {
        unheardDuration = 0
        didNotifySettled = false
    }

    func kick(strength: Double) {
        spring.kick(strength: strength)
        didNotifySettled = false
    }

    func consumeSettleNotificationIfNeeded(isDrivingMusic: Bool, frame: Frame) -> Bool {
        guard !isDrivingMusic, frame.isSettled, !didNotifySettled else { return false }
        didNotifySettled = true
        return true
    }

    func advance(
        now: TimeInterval,
        isPlaying: Bool,
        moveWithMusic: Bool,
        reduceAnimation: Bool,
        previewOnly: Bool,
        coneRadius: Double = 0,
        capRadius: Double = 0,
        sampleBassEnergy: (() -> Float)?
    ) -> Frame {
        guard !reduceAnimation else {
            lastTickTime = 0
            swapStartTime = nil
            swapOutgoingSong = nil
            joltStartTime = nil
            shownConePos = 0
            shownCapPos = 0
            return Frame(
                conePush: 0,
                screenPush: 0,
                coneScale: 1.0,
                capScale: 1.0,
                isSettled: true,
                swapGlow: 1.0,
                screenOldAlpha: 0.0,
                screenNewAlpha: 1.0,
                outgoingSong: nil,
                jolt: 0.0,
                ripples: []
            )
        }

        let musicAllowed = !previewOnly && moveWithMusic

        if lastTickTime == 0 {
            if !isPlaying
                && spring.isSettled
                && follower.isSettled
                && swapStartTime == nil
                && joltStartTime == nil
                && !hasActiveRipples(at: now) {
                spring.reset()
                follower.reset()
                shownConePos = 0
                shownCapPos = 0
            } else {
                lastTickTime = now
            }
            return currentFrame(
                now: now,
                coneRadius: coneRadius,
                capRadius: capRadius
            )
        }

        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

        var swapPower: Double = 1.0
        var swapAnticipation: Double = 0.0
        if let swapStart = swapStartTime {
            let t = (now - swapStart) / SpeakerSwapCurve.durationSeconds
            if t >= 1.0 {
                swapStartTime = nil
                swapOutgoingSong = nil
            } else {
                let curve = SpeakerSwapCurve(t: t)
                swapPower = curve.powerDown
                swapAnticipation = curve.anticipation
                if !swapDidLandKick && t >= SpeakerSwapCurve.landsT {
                    swapDidLandKick = true
                    spring.kick(strength: SpeakerSwapCurve.kickStrength)
                    joltStartTime = now
                    emitRipple(at: now, strength: 1.0)
                    emitRipple(at: now + 0.09, strength: 0.8)
                }
            }
        }

        let playingWithMusic = isPlaying && musicAllowed
        if playingWithMusic {
            didNotifySettled = false
            let prevSec = elapsedPlaySeconds
            elapsedPlaySeconds += dt

            var rest = swapAnticipation + SpeakerBeatDetector.fallbackBreath(seconds: elapsedPlaySeconds) * swapPower
            if swapPower > 0.5 {
                let heard = Double(sampleBassEnergy?() ?? -1)
                let kick: Double
                if heard >= 0 {
                    unheardDuration = 0
                    kick = beatDetector.feed(heard: heard, dt: dt)
                    rest += beatDetector.sway * swapPower
                } else {
                    unheardDuration += dt
                    if unheardDuration > 3.0,
                       SpeakerBeatDetector.fallbackBeat(from: prevSec, to: elapsedPlaySeconds) {
                        kick = SpeakerBeatDetector.fallbackKick(seconds: elapsedPlaySeconds)
                    } else {
                        kick = 0
                    }
                }
                if kick > 0 {
                    spring.kick(strength: kick * swapPower)
                    if kick >= 0.6 {
                        emitRipple(at: now, strength: min(1.0, kick))
                    }
                }
            }
            spring.step(dt: dt, rest: rest)
            follower.step(dt: dt, target: spring.position)
        } else {
            spring.step(dt: dt, rest: swapAnticipation)
            follower.step(dt: dt, target: spring.position)
            if spring.isSettled
                && follower.isSettled
                && swapStartTime == nil
                && joltStartTime == nil
                && !hasActiveRipples(at: now) {
                spring.reset()
                follower.reset()
                shownConePos = 0
                shownCapPos = 0
                lastTickTime = 0
            }
        }

        return currentFrame(
            now: now,
            coneRadius: coneRadius,
            capRadius: capRadius
        )
    }

    private func hasActiveRipples(at now: TimeInterval) -> Bool {
        rippleSlots.contains { slot in
            slot.startTime > 0 && (now - slot.startTime) < Self.rippleDuration
        }
    }

    private func currentFrame(
        now: TimeInterval,
        coneRadius: Double,
        capRadius: Double
    ) -> Frame {
        if SpeakerDriverGeometry.coneMoved(
            shown: shownConePos,
            next: spring.position,
            travelPx: coneRadius * SpeakerDriverGeometry.coneTravel
        ) {
            shownConePos = spring.position
        }
        if SpeakerDriverGeometry.coneMoved(
            shown: shownCapPos,
            next: follower.position,
            travelPx: capRadius * (SpeakerDriverGeometry.coneTravel + SpeakerDriverGeometry.screenTravel)
        ) {
            shownCapPos = follower.position
        }
        let coneScale = CGFloat(1.0 + shownConePos * SpeakerDriverGeometry.coneTravel)
        let capScale = CGFloat(
            1.0 + shownCapPos * (SpeakerDriverGeometry.coneTravel + SpeakerDriverGeometry.screenTravel)
        )

        var swapGlow = 1.0
        var screenOldAlpha = 0.0
        var screenNewAlpha = 1.0
        if let swapStart = swapStartTime {
            let t = (now - swapStart) / SpeakerSwapCurve.durationSeconds
            if t < 1.0 {
                let curve = SpeakerSwapCurve(t: t)
                swapGlow = curve.glow
                screenOldAlpha = t < SpeakerSwapCurve.offT ? curve.screenOld : 0.0
                screenNewAlpha = curve.screenNew
            }
        }

        var jolt = 0.0
        if let jStart = joltStartTime {
            let elapsed = max(0.0, now - jStart)
            let decayed = exp(-elapsed / SpeakerSwapCurve.joltDurationSeconds)
            if decayed < 0.01 {
                joltStartTime = nil
            } else {
                jolt = decayed
            }
        }

        var activeRipples: [Ripple] = []
        for slot in rippleSlots where slot.startTime > 0 {
            let age = (now - slot.startTime) / Self.rippleDuration
            if age >= 0 && age < 1.0 {
                activeRipples.append(
                    Ripple(originX: slot.originX, originY: slot.originY, age: age, strength: slot.strength)
                )
            }
        }

        let settledNow = isSettled && activeRipples.isEmpty
        return Frame(
            conePush: shownConePos,
            screenPush: shownCapPos,
            coneScale: coneScale,
            capScale: capScale,
            isSettled: settledNow,
            swapGlow: swapGlow,
            screenOldAlpha: screenOldAlpha,
            screenNewAlpha: screenNewAlpha,
            outgoingSong: swapStartTime != nil ? swapOutgoingSong : nil,
            jolt: jolt,
            ripples: activeRipples
        )
    }
}
