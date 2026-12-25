// ReChordUI — Shared collection hero header supporting full-screen cover art and artwork mesh backdrops
// across online & local Albums, Artists, Album Artists, Folders, and Playlists (v1.32.1 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import ReChordCore
import ReChordLibrary
import SwiftUI

struct DetailHeroHeader<SubtitleContent: View, ActionsContent: View>: View {
    let song: Song?
    let remoteURL: URL?
    let title: String
    let isCircular: Bool
    let placeholderSymbol: String
    let framedSize: CGFloat
    let fullBleed: Bool
    let meshBackground: Bool
    let reduceDynamicBlur: Bool
    let colors: ReChordColors
    @ViewBuilder let subtitleContent: () -> SubtitleContent
    @ViewBuilder let actionsContent: () -> ActionsContent

    @State private var sampledTint: ArtworkTintSample?

    private var canShowMesh: Bool {
        meshBackground && !reduceDynamicBlur && sampledTint != nil
    }

    var body: some View {
        Group {
            if fullBleed {
                fullBleedLayout
            } else {
                framedLayout
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            if canShowMesh, let tint = sampledTint, let meshImage = MeshBackdropCache.shared.backdropImage(for: tint) {
                GeometryReader { proxy in
                    Image(decorative: meshImage, scale: 1.0)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
                .opacity(colors.isDark ? 0.56 : 0.24)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white.opacity(0.75), location: 0.58),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .allowsHitTesting(false)
            }
        }
    }

    private var fullBleedLayout: some View {
        ZStack(alignment: .bottom) {
            // Edge-to-edge hero artwork with smooth feather into page surface.
            // Uses Color.clear + overlay so the artwork never distorts layout bounds
            // and spans 100% width with ~1:1 proportions on iPhone without clipping top artwork.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 396)
                .overlay {
                    heroArtworkView(size: nil, cornerRadius: 0)
                }
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.50),
                            .init(color: .white.opacity(0.45), location: 0.78),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: 0.44),
                            .init(color: colors.background.opacity(0.72), location: 0.76),
                            .init(color: colors.background, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            VStack(spacing: 12) {
                VStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(colors.onBackground)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    subtitleContent()
                }
                .padding(.horizontal, 16)

                actionsContent()
                    .padding(.horizontal, 16)
            }
            .padding(.bottom, 12)
        }
    }

    private var framedLayout: some View {
        VStack(spacing: 14) {
            heroArtworkView(
                size: framedSize,
                cornerRadius: isCircular ? framedSize * 0.5 : 14
            )
            .shadow(color: .black.opacity(0.24), radius: 14, y: 6)

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                subtitleContent()
            }

            actionsContent()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func heroArtworkView(size: CGFloat?, cornerRadius: CGFloat) -> some View {
        if let song {
            SongArtworkView(
                song: song,
                size: size,
                cornerRadius: cornerRadius,
                placeholderSymbol: placeholderSymbol,
                showBorder: cornerRadius > 0,
                preservePreviousDuringLoad: true,
                onImageLoaded: handleArtworkLoaded
            )
        } else {
            SongArtworkView(
                remoteURL: remoteURL,
                size: size,
                cornerRadius: cornerRadius,
                placeholderSymbol: placeholderSymbol,
                showBorder: cornerRadius > 0,
                preservePreviousDuringLoad: true,
                onImageLoaded: handleArtworkLoaded
            )
        }
    }

    private func handleArtworkLoaded(_ cgImage: CGImage?) {
        guard let cgImage else {
            sampledTint = nil
            return
        }
        sampledTint = ArtworkCache.extractTintSample(from: cgImage)
    }
}
