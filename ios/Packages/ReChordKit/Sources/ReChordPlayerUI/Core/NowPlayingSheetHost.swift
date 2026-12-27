// Interactive full-screen Now Playing sheet host overlay & 120 Hz animatable dock flight layers.
import AVFoundation
import CoreGraphics
import Observation
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Full-Screen Edge-Aware Sheet Clip Shape & 120Hz Animatable Layers

/// Clips the sliding Now Playing sheet at the true screen edges (including safe-area bleed)
/// while letting the hosted `NowPlayingView` receive genuine, unmodified window `safeAreaInsets`.
private struct NowPlayingSheetClipShape: Shape {
    var cornerRadius: CGFloat
    var safeAreaInsets: EdgeInsets
    var isRTL: Bool = false

    var animatableData: CGFloat {
        get { cornerRadius }
        set { cornerRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let leftInset = isRTL ? safeAreaInsets.trailing : safeAreaInsets.leading
        let rightInset = isRTL ? safeAreaInsets.leading : safeAreaInsets.trailing
        let expanded = CGRect(
            x: rect.minX - leftInset,
            y: rect.minY - safeAreaInsets.top,
            width: rect.width + leftInset + rightInset,
            height: rect.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
        let r = max(0, min(cornerRadius, min(expanded.width, expanded.height) * 0.5))
        if r <= 0.1 {
            return Path(expanded)
        }
        return UnevenRoundedRectangle(
            topLeadingRadius: r,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: r,
            style: .continuous
        )
        .path(in: expanded)
    }
}

/// Drives offset, top corner detachment, backing shadow, and dock fade together at 60/120Hz
/// via `Animatable` so `NowPlayingView.body` is never invalidated during drags or springs.
private struct NowPlayingSheetPresentationModifier: ViewModifier, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat
    let safeAreaInsets: EdgeInsets
    let size: CGSize
    let dockActive: Bool

    @Environment(\.layoutDirection) private var layoutDirection

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    func body(content: Content) -> some View {
        let cornerRadius = CGFloat(
            NowPlayingSheetMotionMath.detachedCornerRadius(
                offset: Double(offsetY),
                travel: Double(travel)
            )
        )
        let detachFraction = min(
            1.0,
            max(0.0, Double(cornerRadius) / NowPlayingSheetMotionMath.maxDetachedCornerRadius)
        )
        let sheetShape = NowPlayingSheetClipShape(
            cornerRadius: cornerRadius,
            safeAreaInsets: safeAreaInsets,
            isRTL: layoutDirection == .rightToLeft
        )
        let sheetOpacity: Double = {
            guard dockActive else { return 1.0 }
            let open = NowPlayingSheetMotionMath.openFraction(
                offset: Double(offsetY),
                travel: Double(travel)
            )
            return NowPlayingSheetMotionMath.dockSheetOpacity(openFraction: open)
        }()

        ZStack {
            // Unconditional opaque backing guarantees Home, Library, Local, Search, and Settings
            // never peek through during Previous/Next track transitions; shadow only activates while dragging.
            sheetShape
                .fill(Color(red: 0.04, green: 0.04, blue: 0.05))
                .shadow(
                    color: detachFraction > 0.01 ? .black.opacity(0.32 * detachFraction) : .clear,
                    radius: detachFraction > 0.01 ? 18 : 0,
                    y: detachFraction > 0.01 ? -4 : 0
                )
                .allowsHitTesting(false)

            content
                .clipShape(sheetShape)
        }
        .frame(width: size.width, height: size.height)
        .opacity(sheetOpacity)
    }
}

/// Drives the dim scrim behind the sliding player at 60/120Hz across both drags and springs.
private struct NowPlayingSheetScrimView: View, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    var body: some View {
        let alpha = NowPlayingSheetMotionMath.scrimOpacity(
            offset: Double(offsetY),
            travel: Double(travel)
        )
        Color.black.opacity(alpha)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Isolated child view reading `controller.offsetY` for the dim scrim without invalidating `NowPlayingSheetHost.body`.
private struct NowPlayingSheetScrimHost: View {
    let controller: NowPlayingSheetController
    let travel: CGFloat

    var body: some View {
        NowPlayingSheetScrimView(
            offsetY: controller.offsetY,
            travel: travel
        )
    }
}

/// Isolated child container reading `controller.offsetY` & `controller.isDockFlightVisible`
/// so `NowPlayingSheetHost.body` and `content()` (`NowPlayingView.body`) stay completely
/// un-invalidated during 120Hz drags and springs.
private struct NowPlayingSheetPresentedContainer<Content: View>: View {
    let controller: NowPlayingSheetController
    let travel: CGFloat
    let safeAreaInsets: EdgeInsets
    let size: CGSize
    let content: Content

    var body: some View {
        content
            .modifier(
                NowPlayingSheetPresentationModifier(
                    offsetY: controller.offsetY,
                    travel: travel,
                    safeAreaInsets: safeAreaInsets,
                    size: size,
                    dockActive: controller.isDockFlightVisible
                )
            )
            .offset(y: controller.offsetY)
            .allowsHitTesting(controller.shouldAcceptHitTesting)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .onAppear {
                controller.startPendingOpenAnimationIfNeeded()
            }
    }
}

/// Zero-flash flying cover image that synchronously falls back to any already-resident RAM bitmap
/// (`1024 -> 512 -> 256`, e.g. the MiniPlayer's cached thumbnail) on Frame 0 while decoding `1024px`
/// off the main thread, and renders a proportionally scaled `music.note` placeholder for artless tracks.
private struct DockFlyingCoverImage: View {
    let song: Song?

    @Environment(\.rechordSquareVideoThumbnails) private var squareVideoThumbnails
    @Environment(\.rechordArtworkReloadNonce) private var artworkReloadNonce
    @State private var highResImage: CGImage?
    @State private var loadedKey: String = ""

    private var requestKey: String {
        "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.effectiveThumbnailURL?.absoluteString ?? "")|\(artworkReloadNonce)"
    }

    var body: some View {
        let key = requestKey
        let syncExact = ArtworkCache.shared.cachedThumbnailSync(
            forAudioURL: song?.localURL,
            remoteURL: song?.effectiveThumbnailURL,
            maxPixelSize: 1024,
            allowSmallerFallback: false
        )
        let displayedImage: CGImage? = {
            if let syncExact { return syncExact }
            if loadedKey == key, let highResImage { return highResImage }
            return ArtworkCache.shared.cachedThumbnailSync(
                forAudioURL: song?.localURL,
                remoteURL: song?.effectiveThumbnailURL,
                maxPixelSize: 1024,
                allowSmallerFallback: true
            )
        }()
        let useWidescreenVideoFit = (!squareVideoThumbnails && song?.isVideo == true)
        let hasArtSource = song?.localURL != nil || song?.effectiveThumbnailURL != nil

        ZStack {
            Rectangle()
                .fill(useWidescreenVideoFit ? Color.black.opacity(0.88) : Color(white: 0.14))

            if let displayedImage {
                if useWidescreenVideoFit {
                    Color.clear
                        .overlay {
                            Image(decorative: displayedImage, scale: 1.0)
                                .resizable()
                                .scaledToFit()
                        }
                        .clipped()
                } else {
                    Color.clear
                        .overlay {
                            Image(decorative: displayedImage, scale: 1.0)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                }
            } else {
                GeometryReader { g in
                    Image(systemName: "music.note")
                        .font(.system(size: max(13, min(g.size.width, g.size.height) * 0.34), weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .task(id: key) {
            if let syncExact {
                highResImage = syncExact
                loadedKey = key
                return
            }
            guard hasArtSource else {
                highResImage = nil
                loadedKey = key
                return
            }
            let loaded = await ArtworkCache.shared.thumbnail(
                forAudioURL: song?.localURL,
                remoteURL: song?.effectiveThumbnailURL,
                maxPixelSize: 1024
            )
            guard !Task.isCancelled else { return }
            highResImage = loaded
            loadedKey = key
        }
    }
}

/// Morphs the album cover smoothly between the MiniPlayer thumbnail and the Now Playing cover art
/// across every frame of interactive drags and critically damped springs (Android `PlayerDock` +
/// Apple Music parity).
private struct NowPlayingDockFlightOverlay: View, Animatable {
    var offsetY: CGFloat
    let travel: CGFloat
    let isVisible: Bool
    let hostGlobalOrigin: CGPoint
    let miniGlobalFrame: CGRect
    let miniCornerRadius: CGFloat
    let targetRestLocalFrame: CGRect
    let targetCornerRadius: CGFloat
    let landsAt: Double
    let usesCustomShapeMask: Bool
    let targetSpindleDiameter: CGFloat
    let startAngleDegrees: Double
    let song: Song?

    nonisolated var animatableData: CGFloat {
        get { offsetY }
        set { offsetY = newValue }
    }

    var body: some View {
        let openFraction = NowPlayingSheetMotionMath.openFraction(
            offset: Double(offsetY),
            travel: Double(travel)
        )
        let t = NowPlayingSheetMotionMath.dockArtworkFlightProgress(
            openFraction: openFraction,
            landsAt: landsAt
        )
        let hasValidRects = isVisible
            && song != nil
            && miniGlobalFrame.width > 1 && miniGlobalFrame.height > 1
            && targetRestLocalFrame.width > 1 && targetRestLocalFrame.height > 1
        let miniLocal = miniGlobalFrame.offsetBy(dx: -hostGlobalOrigin.x, dy: -hostGlobalOrigin.y)
        let clampedTargetOffsetY = CGFloat(
            NowPlayingSheetMotionMath.dockClampedTargetOffsetY(
                offsetY: Double(offsetY),
                targetRestMaxY: Double(targetRestLocalFrame.maxY),
                miniMaxY: Double(miniLocal.maxY)
            )
        )
        let liveTarget = targetRestLocalFrame.offsetBy(dx: 0, dy: clampedTargetOffsetY)
        let x = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.minX),
            to: Double(liveTarget.minX),
            progress: t
        )
        let y = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.minY),
            to: Double(liveTarget.minY),
            progress: t
        )
        let w = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.width),
            to: Double(liveTarget.width),
            progress: t
        )
        let h = NowPlayingSheetMotionMath.dockInterpolate(
            from: Double(miniLocal.height),
            to: Double(liveTarget.height),
            progress: t
        )
        let corner = CGFloat(
            NowPlayingSheetMotionMath.dockInterpolate(
                from: Double(miniCornerRadius),
                to: Double(targetCornerRadius),
                progress: t
            )
        )
        let rotationDeg = NowPlayingSheetMotionMath.dockCoverRotationDegrees(
            startAngleDegrees: startAngleDegrees,
            openFraction: openFraction
        )
        let safeW = max(1, CGFloat(w))
        let safeH = max(1, CGFloat(h))
        let localCenterX = CGFloat(x) + safeW * 0.5
        let localCenterY = CGFloat(y) + safeH * 0.5
        let shadowAlpha = 0.28 * sin(Double.pi * min(1.0, max(0.0, openFraction)))
        let coverOpacity = usesCustomShapeMask
            ? NowPlayingSheetMotionMath.dockCustomMaskCoverOpacity(openFraction: openFraction)
            : 1.0
        let spindleScale = targetSpindleDiameter > 0.5
            ? NowPlayingSheetMotionMath.dockVinylSpindleScale(openFraction: openFraction)
            : 0.0
        let spindleOpacity = targetSpindleDiameter > 0.5
            ? NowPlayingSheetMotionMath.dockVinylSpindleOpacity(openFraction: openFraction)
            : 0.0
        let coverScaleRatio = safeW / max(1, targetRestLocalFrame.width)
        let liveSpindleDiameter = max(1, targetSpindleDiameter * coverScaleRatio)
        let seatedPinT = min(1.0, max(0.0, (openFraction - 0.72) / 0.28))
        let seatedPinOpacity = seatedPinT * seatedPinT * (3.0 - 2.0 * seatedPinT)

        ZStack {
            if hasValidRects && coverOpacity > 0.005 {
                ZStack {
                    DockFlyingCoverImage(song: song)
                        .frame(width: safeW, height: safeH)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                        .rotationEffect(.degrees(rotationDeg))

                    if targetSpindleDiameter > 0.5 {
                        Circle()
                            .fill(Color(white: 0.08))
                            .frame(width: liveSpindleDiameter, height: liveSpindleDiameter)
                            .overlay(
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [Color(white: 0.84), Color(white: 0.44), Color(white: 0.14)],
                                            center: .topLeading,
                                            startRadius: 0,
                                            endRadius: liveSpindleDiameter * 0.45
                                        )
                                    )
                                    .frame(width: liveSpindleDiameter * 0.42, height: liveSpindleDiameter * 0.42)
                                    .opacity(seatedPinOpacity)
                            )
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [.white.opacity(0.55), .black.opacity(0.6)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1.2
                                    )
                            )
                            .scaleEffect(max(0.01, CGFloat(spindleScale)))
                            .opacity(spindleOpacity)
                    }
                }
                .shadow(color: .black.opacity(shadowAlpha * coverOpacity), radius: 14, y: 6)
                .opacity(coverOpacity)
                .position(x: localCenterX, y: localCenterY)
                .transition(.identity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// Isolated child view reading `controller.offsetY` for the flying artwork overlay.
private struct NowPlayingDockFlightHost: View {
    let controller: NowPlayingSheetController
    let travel: CGFloat
    let hostGlobalOrigin: CGPoint
    let song: Song?

    var body: some View {
        NowPlayingDockFlightOverlay(
            offsetY: controller.offsetY,
            travel: travel,
            isVisible: controller.isDockFlightVisible,
            hostGlobalOrigin: hostGlobalOrigin,
            miniGlobalFrame: controller.miniArtGlobalFrame,
            miniCornerRadius: controller.miniArtCornerRadius,
            targetRestLocalFrame: controller.targetArtRestLocalFrame,
            targetCornerRadius: controller.targetArtCornerRadius,
            landsAt: controller.targetArtLandsAt,
            usesCustomShapeMask: controller.targetArtUsesCustomShapeMask,
            targetSpindleDiameter: controller.targetArtSpindleDiameter,
            startAngleDegrees: controller.dockStartAngleDegrees,
            song: song
        )
    }
}

// MARK: - Interactive Sheet Host Overlay

/// Interactive full-screen overlay host layered directly above `rootTabShell` on iOS.
/// Reads ONLY boundary flags (`isMounted`, `isClosing`) in `body` so `content()` is never
/// re-invoked at 120Hz during interactive drags or spring transitions.
public struct NowPlayingSheetHost<Content: View>: View {
    public let controller: NowPlayingSheetController
    public let song: Song?
    public let reduceMotion: Bool
    public let content: () -> Content

    @Environment(\.scenePhase) private var scenePhase

    public init(
        controller: NowPlayingSheetController,
        song: Song? = nil,
        reduceMotion: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.controller = controller
        self.song = song
        self.reduceMotion = reduceMotion
        self.content = content
    }

    public var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let fullHeight = geo.size.height + safe.top + safe.bottom
            let travel = fullHeight > 1 ? fullHeight : controller.effectiveTravel

            ZStack {
                if controller.isMounted {
                    NowPlayingSheetScrimHost(
                        controller: controller,
                        travel: travel
                    )

                    NowPlayingSheetPresentedContainer(
                        controller: controller,
                        travel: travel,
                        safeAreaInsets: safe,
                        size: geo.size,
                        content: content()
                            .environment(\.nowPlayingSheetSafeAreaInsets, safe)
                            .environment(\.nowPlayingSheetController, controller)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .coordinateSpace(name: NowPlayingSheetCoordinateSpace.content)
                    )

                    NowPlayingDockFlightHost(
                        controller: controller,
                        travel: travel,
                        hostGlobalOrigin: geo.frame(in: .global).origin,
                        song: song
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                controller.setDockReduceMotion(reduceMotion)
                controller.updateContainerHeight(fullHeight)
            }
            .onChange(of: fullHeight) { _, newHeight in
                controller.updateContainerHeight(newHeight)
            }
            .onChange(of: reduceMotion) { _, newReduced in
                controller.setDockReduceMotion(newReduced)
            }
            .onChange(of: scenePhase) { _, _ in
                controller.reconcileAfterSystemInterruption()
            }
            #if os(iOS)
            .task {
                let sheetController = controller
                let stream = AsyncStream<Void> { continuation in
                    let names: [Notification.Name] = [
                        UIApplication.willResignActiveNotification,
                        UIApplication.didBecomeActiveNotification,
                        AVAudioSession.interruptionNotification,
                    ]
                    nonisolated(unsafe) let tokens = names.map { name in
                        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                            continuation.yield(())
                        }
                    }
                    continuation.onTermination = { _ in
                        for token in tokens {
                            NotificationCenter.default.removeObserver(token)
                        }
                    }
                }
                for await _ in stream {
                    sheetController.reconcileAfterSystemInterruption()
                }
            }
            #endif
        }
        .allowsHitTesting(controller.isMounted && !controller.isClosing && (controller.isExpanded || controller.isDragging))
    }
}
