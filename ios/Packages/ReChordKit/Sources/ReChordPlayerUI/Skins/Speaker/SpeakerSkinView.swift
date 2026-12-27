// SpeakerSkinView — Interactive physical Speaker Driver Now Playing skin.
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

// MARK: - Interactive Physical Speaker Driver View

/// Interactive physical Speaker Driver Now Playing skin (1:1 Android `SpeakerDriver.kt`).
public struct SpeakerSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let progress: Double
    public let clock: PlaybackClock?
    public let finish: SpeakerConeFinish
    public let colorMode: SpeakerColorMode
    public let customColorHex: String?
    public let fullView: Bool
    public let moveWithMusic: Bool
    public let reduceAnimation: Bool
    public let landscape: Bool
    public let tintSample: ArtworkTintSample
    public let previewOnly: Bool
    public let centeredPreview: Bool
    public let mountTopInset: Double
    public let maxDiscBottom: Double?
    public let sampleBassEnergy: (() -> Float)?
    public let hapticEnabled: Bool
    public let automixLiveStatus: AutomixLiveStatus?
    public let upcomingAutomixSummary: AutomixUpcomingSummary?
    public let automixVisualState: AutomixVisualState?
    public let automixArtTransition: Bool
    public let onSeekProgress: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isArcDragActive: Bool = false
    @State private var scrubGestureToken = UUID()
    @State private var motionDriver = SpeakerMotionDriver()
    @State private var swapVisual = SpeakerSwapVisualState()
    @State private var hasActiveImpulse: Bool = false
    @State private var activeArcClaimed: Bool? = nil
    @State private var isScrubbingArc: Bool = false
    @State private var scrubPreviewProgress: Double?
    @State private var tapFlashOpacity: Double = 0
    @State private var swipeState = TrackSwipeState()
    @State private var cachedPortraitScrewTurn: Double = 0.0
    @State private var punchStartTime: TimeInterval = 0
    @State private var textureCacheEpoch: Int = 0

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    static func coneCanvasSide(coneRadius: CGFloat) -> CGFloat {
        coneRadius * SpeakerTextureCache.coneCanvasFactor
    }

    public init(
        song: Song?,
        isPlaying: Bool,
        progress: Double = 0.32,
        clock: PlaybackClock? = nil,
        finish: SpeakerConeFinish = .paper,
        colorMode: SpeakerColorMode = .graphite,
        customColorHex: String? = nil,
        fullView: Bool = false,
        moveWithMusic: Bool = true,
        reduceAnimation: Bool = false,
        landscape: Bool = false,
        tintSample: ArtworkTintSample = .neutral,
        previewOnly: Bool = false,
        centeredPreview: Bool = false,
        mountTopInset: Double = 0,
        maxDiscBottom: Double? = nil,
        sampleBassEnergy: (() -> Float)? = nil,
        hapticEnabled: Bool = true,
        automixLiveStatus: AutomixLiveStatus? = nil,
        upcomingAutomixSummary: AutomixUpcomingSummary? = nil,
        automixVisualState: AutomixVisualState? = nil,
        automixArtTransition: Bool = true,
        onSeekProgress: ((Double) -> Void)? = nil,
        onScrubChanged: ((Bool) -> Void)? = nil,
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.progress = progress
        self.clock = clock
        self.finish = finish
        self.colorMode = colorMode
        self.customColorHex = customColorHex
        self.fullView = fullView
        self.moveWithMusic = moveWithMusic
        self.reduceAnimation = reduceAnimation
        self.landscape = landscape
        self.tintSample = tintSample
        self.previewOnly = previewOnly
        self.centeredPreview = centeredPreview
        self.mountTopInset = mountTopInset
        self.maxDiscBottom = maxDiscBottom
        self.sampleBassEnergy = sampleBassEnergy
        self.hapticEnabled = hapticEnabled
        self.automixLiveStatus = automixLiveStatus
        self.upcomingAutomixSummary = upcomingAutomixSummary
        self.automixVisualState = automixVisualState
        self.automixArtTransition = automixArtTransition
        self.onSeekProgress = onSeekProgress
        self.onScrubChanged = onScrubChanged
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    private var palette: SpeakerVisualPalette {
        SpeakerVisualPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            tintSample: tintSample
        )
    }

    private func makePrewarmTaskKey(
        driverRadius: CGFloat,
        screwTurn: Double,
        palette: SpeakerVisualPalette
    ) -> String {
        let p = palette.rgb
        let isLargeBucket = driverRadius >= 110.0
        let screwTurnHalfDeg = ReChordSafeMath.safeRoundedInt(screwTurn * 2.0, min: -720, max: 720)
        return "\(landscape)|\(fullView)|\(isLargeBucket)|\(screwTurnHalfDeg)|\(finish.rawValue)|\(p.frameLight.quantizedRGB24)|\(p.frameDark.quantizedRGB24)|\(p.screw.quantizedRGB24)|\(p.cone.quantizedRGB24)|\(p.coneDeep.quantizedRGB24)|\(Int(displayScale * 4))|\(previewOnly)|\(centeredPreview)|\(SpeakerTextureCache.shared.purgeEpoch)"
    }

    public var body: some View {
        let resolvedPalette = palette
        let glowColor = SpeakerLighting.screenGlowColor(from: tintSample)
        let arcTintRGB = SpeakerLighting.arcTintRGB(from: tintSample)

        GeometryReader { geo in
            if geo.size.width > 16, geo.size.height > 16 {
            let geometry = SpeakerDriverGeometry(
                stageSize: SkinSize(width: geo.size.width, height: geo.size.height),
                mountTopInset: mountTopInset,
                maxDiscBottom: maxDiscBottom,
                landscape: landscape,
                whole: fullView,
                centered: centeredPreview,
                full: fullView
            )
            let center = CGPoint(x: geometry.center.x, y: geometry.center.y)
            let driverRadius = CGFloat(geometry.radius)
            let chassisSide = driverRadius * SpeakerTextureCache.chassisCanvasFactor
            let coneRadius = CGFloat(geometry.coneRadius)
            let coneSide = Self.coneCanvasSide(coneRadius: coneRadius)
            let capDiameter = max(16.0, CGFloat(geometry.capRadius * 2.0))
            let bezelDiameter = capDiameter * SpeakerLighting.bezelRatio
            let warmupTaskKey = makePrewarmTaskKey(
                driverRadius: driverRadius,
                screwTurn: geometry.screwTurn,
                palette: resolvedPalette
            )

            let _ = textureCacheEpoch
            let cachedChassis = SpeakerTextureCache.shared.cachedChassisBitmap(
                driverRadius: driverRadius,
                screwTurn: geometry.screwTurn,
                palette: resolvedPalette
            )
            let cachedCone = SpeakerTextureCache.shared.cachedConeBitmap(
                driverRadius: driverRadius,
                finish: finish,
                palette: resolvedPalette
            )

            ZStack(alignment: .topLeading) {
                SpeakerAnimatedDriverLayer(
                    stageSize: geo.size,
                    geometry: geometry,
                    finish: finish,
                    palette: resolvedPalette,
                    chassisBitmap: cachedChassis,
                    chassisCanvasSide: chassisSide,
                    coneBitmap: cachedCone,
                    coneCanvasSide: coneSide,
                    coneRadius: coneRadius,
                    displayScale: displayScale,
                    center: center,
                    capDiameter: capDiameter,
                    bezelDiameter: bezelDiameter,
                    song: song,
                    glowColor: glowColor,
                    tapFlashOpacity: tapFlashOpacity,
                    isPlaying: isPlaying,
                    moveWithMusic: moveWithMusic,
                    reduceAnimation: effectiveReduceAnimation,
                    previewOnly: previewOnly,
                    centeredPreview: centeredPreview,
                    landscape: landscape,
                    sceneActive: scenePhase == .active,
                    hasActiveImpulse: hasActiveImpulse,
                    motionDriver: motionDriver,
                    swapVisual: swapVisual,
                    automixVisualState: automixVisualState,
                    automixArtTransition: automixArtTransition,
                    sampleBassEnergy: sampleBassEnergy,
                    onSettled: {
                        if hasActiveImpulse {
                            hasActiveImpulse = false
                        }
                    }
                )
                .allowsHitTesting(false)

                // Isolated curved seek arc (ONLY this tiny leaf subscribes to `clock?.progress`)
                if !centeredPreview {
                    SpeakerSeekArcLayer(
                        clock: clock,
                        fallbackProgress: progress,
                        scrubPreviewProgress: scrubPreviewProgress,
                        isScrubbingArc: isScrubbingArc,
                        geometry: geometry,
                        stageSize: geo.size,
                        fullView: fullView,
                        arcTintRGB: arcTintRGB,
                        reduceAnimation: effectiveReduceAnimation,
                        swapVisual: swapVisual,
                        durationSeconds: clock?.duration ?? song?.durationSeconds ?? 0,
                        previewOnly: previewOnly,
                        automixLiveStatus: automixLiveStatus,
                        upcomingAutomixSummary: upcomingAutomixSummary,
                        onSeekProgress: onSeekProgress
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .task(id: warmupTaskKey) {
                // Rasterize static chassis & cone textures strictly outside SwiftUI `View.body`
                // so `ImageRenderer` never re-enters an active AttributeGraph layout pass.
                let needsWarmup = SpeakerTextureCache.shared.cachedChassisBitmap(
                    driverRadius: driverRadius,
                    screwTurn: geometry.screwTurn,
                    palette: resolvedPalette
                ) == nil || SpeakerTextureCache.shared.cachedConeBitmap(
                    driverRadius: driverRadius,
                    finish: finish,
                    palette: resolvedPalette
                ) == nil
                if needsWarmup {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    _ = SpeakerTextureCache.shared.chassisBitmap(
                        driverRadius: driverRadius,
                        screwTurn: geometry.screwTurn,
                        palette: resolvedPalette,
                        displayScale: displayScale
                    )
                    _ = SpeakerTextureCache.shared.coneBitmap(
                        driverRadius: driverRadius,
                        finish: finish,
                        palette: resolvedPalette,
                        displayScale: displayScale
                    )
                    textureCacheEpoch &+= 1
                }
                guard !previewOnly, !centeredPreview else { return }
                if !landscape {
                    cachedPortraitScrewTurn = geometry.screwTurn
                }
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                SpeakerTextureCache.shared.prewarmOppositeOrientation(
                    driverRadius: driverRadius,
                    portraitScrewTurn: cachedPortraitScrewTurn,
                    fullView: fullView,
                    finish: finish,
                    palette: resolvedPalette,
                    displayScale: displayScale,
                    currentlyLandscape: landscape
                )
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($isArcDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, !centeredPreview else { return }
                        if sheetGestureState?.isSheetDragging == true {
                            activeArcClaimed = false
                            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                            if isScrubbingArc {
                                isScrubbingArc = false
                                scrubPreviewProgress = nil
                                onScrubChanged?(false)
                            }
                            return
                        }
                        if activeArcClaimed == nil {
                            punchStartTime = Date.timeIntervalSinceReferenceDate
                            let startPt = SkinPoint(x: value.startLocation.x, y: value.startLocation.y)
                            let hitTol = max(26.0, geometry.radius * 0.12)
                            if geometry.isOnArc(startPt, tolerance: hitTol) {
                                activeArcClaimed = true
                                isScrubbingArc = true
                                sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                                onScrubChanged?(true)
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            } else {
                                activeArcClaimed = false
                            }
                        }
                        if activeArcClaimed == true && isScrubbingArc {
                            let pt = SkinPoint(x: value.location.x, y: value.location.y)
                            scrubPreviewProgress = geometry.progress(at: pt)
                        }
                    }
                    .onEnded { value in
                        let wasArc = activeArcClaimed == true
                        activeArcClaimed = nil
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard !previewOnly, !centeredPreview else { return }
                        if wasArc && isScrubbingArc {
                            let pt = SkinPoint(x: value.location.x, y: value.location.y)
                            let finalProgress = scrubPreviewProgress ?? geometry.progress(at: pt)
                            isScrubbingArc = false
                            scrubPreviewProgress = nil
                            onScrubChanged?(false)
                            onSeekProgress?(finalProgress)
                        } else if !wasArc {
                            // Android SpeakerScrubber punch gesture: only claim on lift if finger stayed inside touch slop & <= 500ms.
                            let dx = value.location.x - value.startLocation.x
                            let dy = value.location.y - value.startLocation.y
                            let moved = hypot(dx, dy)
                            let elapsed = Date.timeIntervalSinceReferenceDate - punchStartTime
                            if moved < 14.0 && elapsed <= 0.50 && sheetGestureState?.isSheetDragging != true {
                                let startPt = SkinPoint(x: value.startLocation.x, y: value.startLocation.y)
                                let strength = geometry.punchStrength(at: startPt)
                                if strength > 0 {
                                    let normX = (startPt.x - geometry.center.x) / max(1.0, geometry.coneRadius)
                                    let normY = (startPt.y - geometry.center.y) / max(1.0, geometry.coneRadius)
                                    triggerConePunch(strength: strength, normX: normX, normY: normY)
                                }
                            }
                        }
                    }
            )
            .onChange(of: isArcDragActive) { _, active in
                if !active {
                    activeArcClaimed = nil
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if isScrubbingArc {
                        isScrubbingArc = false
                        scrubPreviewProgress = nil
                        onScrubChanged?(false)
                    }
                }
            }
            .onChange(of: sheetGestureState?.isSheetDragging ?? false) { _, dragging in
                if dragging {
                    activeArcClaimed = isArcDragActive ? false : nil
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if isScrubbingArc {
                        isScrubbingArc = false
                        scrubPreviewProgress = nil
                        onScrubChanged?(false)
                    }
                }
            }
            .onDisappear {
                activeArcClaimed = nil
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                if isScrubbingArc {
                    isScrubbingArc = false
                    scrubPreviewProgress = nil
                    onScrubChanged?(false)
                }
            }
            // Horizontal track swipe in BOTH Portrait and Landscape (cabinet holds still while playing SpeakerSwap!)
            .alternateTrackSwipe(
                enabled: !previewOnly && !centeredPreview && !isScrubbingArc && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
            }
        }
        .onChange(of: song?.id) { _, _ in
            activeArcClaimed = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if isScrubbingArc {
                isScrubbingArc = false
                scrubPreviewProgress = nil
                onScrubChanged?(false)
            }
            guard !effectiveReduceAnimation, !previewOnly, !centeredPreview else { return }
            if motionDriver.hasActiveSwap || !motionDriver.isSettled {
                hasActiveImpulse = true
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                motionDriver.onPause()
                if !motionDriver.isSettled && !effectiveReduceAnimation && !previewOnly {
                    hasActiveImpulse = true
                }
            } else {
                motionDriver.resetClock()
            }
        }
        .onChange(of: moveWithMusic) { _, moving in
            if !moving {
                motionDriver.onPause()
                if !motionDriver.isSettled && !effectiveReduceAnimation && !previewOnly {
                    hasActiveImpulse = true
                }
            } else {
                motionDriver.resetClock()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                motionDriver.resetClock()
            }
        }
        .onDisappear {
            motionDriver.resetClock()
            swapVisual.update(glow: 1.0, jolt: 0.0)
        }
    }

    private func triggerConePunch(strength: Double, normX: Double, normY: Double) {
        if strength > 0.85 {
            ReChordHaptics.medium(enabled: hapticEnabled)
        } else {
            ReChordHaptics.tap(enabled: hapticEnabled)
        }
        if effectiveReduceAnimation {
            tapFlashOpacity = 1.0
            withAnimation(.easeOut(duration: 0.15)) {
                tapFlashOpacity = 0
            }
        } else {
            motionDriver.kick(strength: 1.2 * strength)
            motionDriver.emitRipple(
                at: Date.timeIntervalSinceReferenceDate,
                strength: strength,
                normX: normX,
                normY: normY
            )
            hasActiveImpulse = true
        }
    }
}
