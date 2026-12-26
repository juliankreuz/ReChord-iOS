// ReChordDesignSystem — Reusable AutoMix cover-art reveal transition (Android AndroidAutoMixReveal.kt parity).
// Smoothly blends outgoing & incoming artwork with smoothstep reveal and gentle focus-in blur (0 blur under Reduce Motion).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import ReChordCore
import SwiftUI

public struct AutomixCoverTransitionView: View {
    public let song: Song?
    public let visualState: AutomixVisualState?
    public let enabled: Bool
    public let reduceMotion: Bool
    public let size: CGFloat?
    public let cornerRadius: CGFloat
    public let showsPlaceholderSymbol: Bool
    public let placeholderColor: Color?
    public let showBorder: Bool
    public let preservePreviousDuringLoad: Bool
    public let preferredPixelSize: Int?
    public let maxBlurRadius: Double
    public let onImageLoaded: ((CGImage?) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(
        song: Song?,
        visualState: AutomixVisualState?,
        enabled: Bool,
        reduceMotion: Bool = false,
        size: CGFloat? = nil,
        cornerRadius: CGFloat = 8,
        showsPlaceholderSymbol: Bool = true,
        placeholderColor: Color? = nil,
        showBorder: Bool = true,
        preservePreviousDuringLoad: Bool = false,
        preferredPixelSize: Int? = nil,
        maxBlurRadius: Double = 6.0,
        onImageLoaded: ((CGImage?) -> Void)? = nil
    ) {
        self.song = song
        self.visualState = visualState
        self.enabled = enabled
        self.reduceMotion = reduceMotion
        self.size = size
        self.cornerRadius = cornerRadius
        self.showsPlaceholderSymbol = showsPlaceholderSymbol
        self.placeholderColor = placeholderColor
        self.showBorder = showBorder
        self.preservePreviousDuringLoad = preservePreviousDuringLoad
        self.preferredPixelSize = preferredPixelSize
        self.maxBlurRadius = maxBlurRadius
        self.onImageLoaded = onImageLoaded
    }

    private var activeBlend: AutomixVisualState? {
        guard enabled,
              let state = visualState,
              state.phase == .mixing,
              let songId = song?.videoId,
              state.outgoingSong.videoId == songId,
              state.incomingSong.videoId != songId else {
            return nil
        }
        return state
    }

    public var body: some View {
        let effectiveReduceMotion = reduceMotion || systemReduceMotion
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            SongArtworkView(
                song: song,
                size: size,
                cornerRadius: cornerRadius,
                showsPlaceholderSymbol: showsPlaceholderSymbol,
                placeholderColor: placeholderColor,
                showBorder: showBorder,
                preservePreviousDuringLoad: preservePreviousDuringLoad,
                preferredPixelSize: preferredPixelSize,
                onImageLoaded: onImageLoaded
            )

            if let blend = activeBlend {
                let reveal = AutomixArtworkRevealMath.easedReveal(progress: blend.progress)
                let blur = AutomixArtworkRevealMath.incomingBlurRadius(
                    eased: reveal,
                    reduceMotion: effectiveReduceMotion,
                    maxRadius: maxBlurRadius
                )
                SongArtworkView(
                    song: blend.incomingSong,
                    size: size,
                    cornerRadius: cornerRadius,
                    showsPlaceholderSymbol: showsPlaceholderSymbol,
                    placeholderColor: placeholderColor,
                    showBorder: false,
                    preservePreviousDuringLoad: true,
                    preferredPixelSize: preferredPixelSize
                )
                .blur(radius: blur)
                .opacity(reveal)
                .clipShape(shape)
                .allowsHitTesting(false)
                .animation(effectiveReduceMotion ? nil : .linear(duration: 0.12), value: blend.progress)
            }
        }
        .modifier(OptionalSquareFrame(size: size))
    }
}

private struct OptionalSquareFrame: ViewModifier {
    let size: CGFloat?

    func body(content: Content) -> some View {
        if let size {
            content.frame(width: size, height: size)
        } else {
            content
        }
    }
}
