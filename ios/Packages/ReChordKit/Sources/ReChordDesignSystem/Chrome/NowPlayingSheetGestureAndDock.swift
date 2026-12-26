// ReChordUI — Interactive Now Playing sheet host, controller, artwork dock flight,
// and gesture-lock bus (Android AppNowPlayingHost.kt + PlayerSheetMotion.kt + PlayerDock.kt parity,
// adapted to Apple HIG continuous top corner detachment and one-handed reach thresholds).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import Observation
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import SwiftUI

// MARK: - Child Gesture Arbitration Bus

/// Shared per-presentation arbitration state preventing conflicts between sheet pull-down
/// and child interactive gestures (tonearm/rim/reel/arc scrub, sliders, horizontal track skip).
@MainActor
@Observable
public final class NowPlayingSheetGestureState {
    /// `true` while a vertical pull-down drag is actively moving the Now Playing sheet.
    public var isSheetDragging: Bool = false

    /// Active child gesture tokens (each scrubber/slider/horizontal-swipe registers its own `UUID`).
    public private(set) var activeChildGestureTokens: Set<UUID> = []

    /// Non-rendering per-drag bookkeeping kept `@ObservationIgnored` so 120Hz sheet drags
    /// never invalidate `NowPlayingView.body`.
    @ObservationIgnored public var activeDragAxis: NowPlayingSheetDragAxis = .undecided
    @ObservationIgnored public var activeDragStartedOnHandle: Bool = false
    @ObservationIgnored public var dragOriginOffsetY: CGFloat = 0
    @ObservationIgnored public var dragStartTranslationY: CGFloat = 0
    @ObservationIgnored public var lastDragOffsetY: CGFloat = 0

    public init() {}

    public var hasActiveChildGesture: Bool {
        !activeChildGestureTokens.isEmpty
    }

    public func setChildGestureActive(_ active: Bool, token: UUID) {
        if active {
            activeChildGestureTokens.insert(token)
        } else {
            activeChildGestureTokens.remove(token)
        }
    }

    public func resetAll() {
        isSheetDragging = false
        activeChildGestureTokens.removeAll()
        activeDragAxis = .undecided
        activeDragStartedOnHandle = false
        dragOriginOffsetY = 0
        dragStartTranslationY = 0
        lastDragOffsetY = 0
    }
}

private struct NowPlayingSheetGestureStateKey: EnvironmentKey {
    static let defaultValue: NowPlayingSheetGestureState? = nil
}

private struct NowPlayingSheetSafeAreaInsetsKey: EnvironmentKey {
    static let defaultValue: EdgeInsets? = nil
}

private struct NowPlayingSheetControllerKey: EnvironmentKey {
    static let defaultValue: NowPlayingSheetController? = nil
}

public extension EnvironmentValues {
    var nowPlayingSheetGestureState: NowPlayingSheetGestureState? {
        get { self[NowPlayingSheetGestureStateKey.self] }
        set { self[NowPlayingSheetGestureStateKey.self] = newValue }
    }

    /// True window safe-area insets captured by the stationary `NowPlayingSheetHost` container
    /// so full-bleed skins (`Default`, `Poster`, `Vinyl`, `Tape Deck`, `Speaker`) keep exact
    /// top/bottom bleed geometry even while `.offset(y:)` moves the sheet below the status bar.
    var nowPlayingSheetSafeAreaInsets: EdgeInsets? {
        get { self[NowPlayingSheetSafeAreaInsetsKey.self] }
        set { self[NowPlayingSheetSafeAreaInsetsKey.self] = newValue }
    }

    /// Interactive sheet controller exposed to `MiniPlayerAccessory` (pull-up-to-open & artwork dock)
    /// and Now Playing artwork targets.
    var nowPlayingSheetController: NowPlayingSheetController? {
        get { self[NowPlayingSheetControllerKey.self] }
        set { self[NowPlayingSheetControllerKey.self] = newValue }
    }
}

// MARK: - Artwork Dock Target & Custom-Mask Lockstep Crossfade Modifiers

/// Animatable modifier that holds resting custom-masked artwork at `opacity(0)` while the flying
/// cover is traveling (`openFraction <= 0.78`) and crossfades `0 -> 1` in lockstep over `[0.78, 1.0]`.
private struct NowPlayingDockCustomMaskFadeAnimatable: ViewModifier, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat
    let active: Bool

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    func body(content: Content) -> some View {
        let opacity: Double = {
            guard active else { return 1.0 }
            let open = NowPlayingSheetMotionMath.openFraction(
                offset: Double(offsetY),
                travel: Double(travel)
            )
            return NowPlayingSheetMotionMath.dockCustomMaskRestingOpacity(openFraction: open)
        }()
        content.opacity(opacity)
    }
}

/// Bridges `NowPlayingSheetController.offsetY` into `NowPlayingDockCustomMaskFadeAnimatable`
/// without altering wrapped content's structural identity or invalidating parent skin bodies.
private struct NowPlayingDockCustomMaskFadeBridge: ViewModifier {
    let controller: NowPlayingSheetController?
    let active: Bool

    func body(content: Content) -> some View {
        content.modifier(
            NowPlayingDockCustomMaskFadeAnimatable(
                offsetY: controller?.offsetY ?? 0,
                travel: controller?.effectiveTravel ?? 852,
                active: active
            )
        )
    }
}

public enum NowPlayingSheetCoordinateSpace {
    public static let content = "ReChordNowPlayingSheetContent"
}

/// Registers an expanded Now Playing cover art view as the landing/takeoff anchor for
/// the interactive MiniPlayer artwork morph, hiding the resting artwork while the flying cover
/// owns it (binary hide for crisp rectangular/circular targets; lockstep crossfade for custom masks).
private struct NowPlayingDockTargetModifier: ViewModifier {
    let cornerRadius: CGFloat
    let landsAt: Double
    let usesCustomShapeMask: Bool
    let targetScale: CGFloat
    let spindleDiameter: CGFloat
    let enabled: Bool
    let angleProvider: (@MainActor () -> Double)?

    @Environment(\.nowPlayingSheetController) private var controller
    @State private var anchorToken = UUID()
    @State private var latestMeasuredFrame: CGRect = .zero

    private static func scaledAboutCenter(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard scale.isFinite, scale > 0.01, abs(scale - 1.0) > 0.001 else { return rect }
        let newW = rect.width * scale
        let newH = rect.height * scale
        return CGRect(
            x: rect.midX - newW * 0.5,
            y: rect.midY - newH * 0.5,
            width: newW,
            height: newH
        )
    }

    private func reportCurrentTarget() {
        guard let controller else { return }
        guard enabled, latestMeasuredFrame.width > 1, latestMeasuredFrame.height > 1 else {
            controller.clearTargetArtwork(token: anchorToken)
            return
        }
        let safeScale = (targetScale.isFinite && targetScale > 0.01) ? targetScale : 1.0
        let visualFrame = Self.scaledAboutCenter(latestMeasuredFrame, scale: safeScale)
        controller.reportTargetArtwork(
            restLocalFrame: visualFrame,
            cornerRadius: cornerRadius * safeScale,
            landsAt: landsAt,
            usesCustomShapeMask: usesCustomShapeMask,
            spindleDiameter: spindleDiameter * safeScale,
            angleProvider: angleProvider,
            token: anchorToken
        )
    }

    func body(content: Content) -> some View {
        let dockVisible = enabled && (controller?.isDockFlightVisible ?? false)
        let binaryHide = dockVisible && !usesCustomShapeMask
        let customMaskFade = dockVisible && usesCustomShapeMask

        content
            .opacity(binaryHide ? 0 : 1)
            .animation(nil, value: binaryHide)
            .modifier(NowPlayingDockCustomMaskFadeBridge(controller: controller, active: customMaskFade))
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(NowPlayingSheetCoordinateSpace.content))
            } action: { frame in
                guard frame.width > 1, frame.height > 1,
                      frame.origin.x.isFinite, frame.origin.y.isFinite else { return }
                latestMeasuredFrame = frame
                reportCurrentTarget()
            }
            .onAppear {
                reportCurrentTarget()
            }
            .onChange(of: enabled) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: targetScale) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: cornerRadius) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: landsAt) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: usesCustomShapeMask) { _, _ in
                reportCurrentTarget()
            }
            .onChange(of: spindleDiameter) { _, _ in
                reportCurrentTarget()
            }
            .onDisappear {
                controller?.clearTargetArtwork(token: anchorToken)
            }
    }
}

/// Applies the custom-mask lockstep dock crossfade to a separate artwork view.
private struct NowPlayingDockCustomMaskArtworkModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.nowPlayingSheetController) private var controller

    func body(content: Content) -> some View {
        let active = enabled && (controller?.isDockFlightVisible ?? false)
        content.modifier(NowPlayingDockCustomMaskFadeBridge(controller: controller, active: active))
    }
}

/// Instant binary hide for a separate artwork view (such as the rotating Vinyl label or Picture Disc
/// whose stationary dock anchor sits outside `TimelineView`) so handoff to the angle-matched flying
/// cover is crisp on Frame 0 with zero `TimelineView` animation cancellation or opacity bleed.
private struct NowPlayingDockHideWhileFlyingModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.nowPlayingSheetController) private var controller

    func body(content: Content) -> some View {
        let hidden = enabled && (controller?.isDockFlightVisible ?? false)
        content
            .opacity(hidden ? 0 : 1)
            .animation(nil, value: hidden)
    }
}

public extension View {
    func nowPlayingDockTarget(
        cornerRadius: CGFloat,
        landsAt: Double = 1.0,
        usesCustomShapeMask: Bool = false,
        targetScale: CGFloat = 1.0,
        spindleDiameter: CGFloat = 0,
        enabled: Bool = true,
        angleProvider: (@MainActor () -> Double)? = nil
    ) -> some View {
        modifier(
            NowPlayingDockTargetModifier(
                cornerRadius: cornerRadius,
                landsAt: landsAt,
                usesCustomShapeMask: usesCustomShapeMask,
                targetScale: targetScale,
                spindleDiameter: spindleDiameter,
                enabled: enabled,
                angleProvider: angleProvider
            )
        )
    }

    func nowPlayingDockCustomMaskArtwork(enabled: Bool = true) -> some View {
        modifier(NowPlayingDockCustomMaskArtworkModifier(enabled: enabled))
    }

    func nowPlayingDockHideWhileFlying(enabled: Bool = true) -> some View {
        modifier(NowPlayingDockHideWhileFlyingModifier(enabled: enabled))
    }
}
