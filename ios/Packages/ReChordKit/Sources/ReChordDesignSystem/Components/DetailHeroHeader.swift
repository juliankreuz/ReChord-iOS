// ReChordUI — Shared collection hero header supporting full-screen cover art and artwork mesh backdrops
// across online & local Albums, Artists, Album Artists, Folders, and Playlists (v1.32.1 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import ReChordCore
import ReChordLibrary
import SwiftUI

public struct DetailHeroHeader<SubtitleContent: View, ActionsContent: View>: View {
    public let song: Song?
    public let remoteURL: URL?
    public let title: String
    public let isCircular: Bool
    public let placeholderSymbol: String
    public let framedSize: CGFloat
    public let fullBleed: Bool
    public let meshBackground: Bool
    public let reduceDynamicBlur: Bool
    public let colors: ReChordColors
    @ViewBuilder public let subtitleContent: () -> SubtitleContent
    @ViewBuilder public let actionsContent: () -> ActionsContent

    public init(
        song: Song?,
        remoteURL: URL?,
        title: String,
        isCircular: Bool,
        placeholderSymbol: String,
        framedSize: CGFloat,
        fullBleed: Bool,
        meshBackground: Bool,
        reduceDynamicBlur: Bool,
        colors: ReChordColors,
        @ViewBuilder subtitleContent: @escaping () -> SubtitleContent,
        @ViewBuilder actionsContent: @escaping () -> ActionsContent
    ) {
        self.song = song
        self.remoteURL = remoteURL
        self.title = title
        self.isCircular = isCircular
        self.placeholderSymbol = placeholderSymbol
        self.framedSize = framedSize
        self.fullBleed = fullBleed
        self.meshBackground = meshBackground
        self.reduceDynamicBlur = reduceDynamicBlur
        self.colors = colors
        self.subtitleContent = subtitleContent
        self.actionsContent = actionsContent
    }

    @State private var sampledTint: ArtworkTintSample?
    @State private var loadedImage: CGImage?
    @State private var loadedImageKey: String = ""
    @State private var loadedImageToken: UInt64 = 0
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    private var meshEnabled: Bool {
        meshBackground && !reduceDynamicBlur
    }

    private var canShowMesh: Bool {
        meshEnabled && sampledTint != nil
    }

    private var isCompactHeight: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    private var tintCacheKey: String {
        if let song {
            return "hero:\(song.id):\(song.thumbnailURL?.absoluteString ?? "")"
        }
        return "hero:\(remoteURL?.absoluteString ?? title)"
    }

    public var body: some View {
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
        .task(id: "\(meshEnabled)|\(tintCacheKey)|\(loadedImageKey)|\(loadedImageToken)") {
            guard meshEnabled, let image = loadedImage else {
                sampledTint = nil
                return
            }
            guard loadedImageKey == tintCacheKey else { return }
            let sample = await ArtworkCache.shared.tintSample(forKey: tintCacheKey, image: image)
            guard !Task.isCancelled else { return }
            sampledTint = sample
        }
    }

    private var fullBleedLayout: some View {
        ZStack(alignment: .bottom) {
            // Edge-to-edge hero artwork with smooth feather into page surface.
            // Uses Color.clear + overlay so the artwork never distorts layout bounds
            // and spans 100% width with ~1:1 proportions on iPhone without clipping top artwork.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: isCompactHeight ? 240 : 396)
                .overlay {
                    heroArtworkView(size: nil, cornerRadius: 0)
                }
                .clipped()
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0.0),
                            .init(color: .white, location: 0.48),
                            .init(color: .white.opacity(0.40), location: 0.76),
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
                            .init(color: .clear, location: 0.40),
                            .init(color: colors.background.opacity(0.84), location: 0.74),
                            .init(color: colors.background, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            VStack(spacing: 12) {
                VStack(spacing: 4) {
                    Text(title)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(colors.onBackground)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)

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
                    .font(.title3.weight(.bold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)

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
        loadedImage = cgImage
        loadedImageKey = cgImage == nil ? "" : tintCacheKey
        loadedImageToken &+= 1
        if cgImage == nil {
            sampledTint = nil
        }
    }
}
