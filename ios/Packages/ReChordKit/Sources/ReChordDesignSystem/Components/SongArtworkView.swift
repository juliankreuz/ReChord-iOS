// ReChordUI — Downsampled async artwork view backed by bounded ArtworkCache.
// Loads BOTH embedded local metadata AND remote URLs cleanly with zero stale flicker.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import ReChordCore
import ReChordLibrary
import SwiftUI

public struct SongArtworkView: View {
    public let song: Song?
    public let remoteURL: URL?
    public let size: CGFloat?
    public let cornerRadius: CGFloat
    public let placeholderSymbol: String
    public let showsPlaceholderSymbol: Bool
    public let placeholderColor: Color?
    public let showBorder: Bool
    public let preservePreviousDuringLoad: Bool
    public let preferredPixelSize: Int?
    public let onImageLoaded: ((CGImage?) -> Void)?

    @Environment(\.rechordSquareVideoThumbnails) private var squareVideoThumbnails
    @Environment(\.rechordArtworkReloadNonce) private var artworkReloadNonce
    @State private var image: CGImage?
    @State private var loadedKey: String = ""

    public init(
        song: Song?,
        size: CGFloat? = 48,
        cornerRadius: CGFloat = 8,
        placeholderSymbol: String = "music.note",
        showsPlaceholderSymbol: Bool = true,
        placeholderColor: Color? = nil,
        showBorder: Bool = true,
        preservePreviousDuringLoad: Bool = false,
        preferredPixelSize: Int? = nil,
        onImageLoaded: ((CGImage?) -> Void)? = nil
    ) {
        self.song = song
        self.remoteURL = song?.effectiveThumbnailURL
        self.size = size
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = placeholderSymbol
        self.showsPlaceholderSymbol = showsPlaceholderSymbol
        self.placeholderColor = placeholderColor
        self.showBorder = showBorder
        self.preservePreviousDuringLoad = preservePreviousDuringLoad
        self.preferredPixelSize = preferredPixelSize
        self.onImageLoaded = onImageLoaded
    }

    public init(
        remoteURL: URL?,
        size: CGFloat? = 48,
        cornerRadius: CGFloat = 8,
        placeholderSymbol: String = "music.note",
        showsPlaceholderSymbol: Bool = true,
        placeholderColor: Color? = nil,
        showBorder: Bool = true,
        preservePreviousDuringLoad: Bool = false,
        preferredPixelSize: Int? = nil,
        onImageLoaded: ((CGImage?) -> Void)? = nil
    ) {
        self.song = nil
        self.remoteURL = remoteURL
        self.size = size
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = placeholderSymbol
        self.showsPlaceholderSymbol = showsPlaceholderSymbol
        self.placeholderColor = placeholderColor
        self.showBorder = showBorder
        self.preservePreviousDuringLoad = preservePreviousDuringLoad
        self.preferredPixelSize = preferredPixelSize
        self.onImageLoaded = onImageLoaded
    }

    private var effectiveRemoteURL: URL? {
        if let remoteURL {
            return CleartextGuard.upgradingPublicHTTPToHTTPS(remoteURL)
        }
        return song?.effectiveThumbnailURL
    }

    private var targetPixels: Int {
        if let preferredPixelSize {
            return ArtworkCache.cacheBucketPixels(for: preferredPixelSize)
        }
        guard let size else { return 1024 }
        return ArtworkCache.cacheBucketPixels(for: Int((size * 2.5).rounded()))
    }

    private var requestKey: String {
        "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(effectiveRemoteURL?.absoluteString ?? "")|\(targetPixels)|\(artworkReloadNonce)"
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let key = requestKey
        let syncHit: CGImage? = {
            if loadedKey == key, let image {
                return image
            }
            return ArtworkCache.shared.cachedThumbnailSync(
                forAudioURL: song?.localURL,
                remoteURL: effectiveRemoteURL,
                maxPixelSize: targetPixels
            )
        }()
        let displayedImage = syncHit ?? (preservePreviousDuringLoad ? image : nil)
        let displayedKey = syncHit != nil ? key : loadedKey

        let useWidescreenVideoFit = (!squareVideoThumbnails && song?.isVideo == true)
        ZStack {
            Rectangle()
                .fill(useWidescreenVideoFit ? Color.black.opacity(0.88) : (placeholderColor ?? Color.secondary.opacity(0.14)))

            if let displayedImage {
                if useWidescreenVideoFit {
                    Color.clear
                        .overlay {
                            Image(decorative: displayedImage, scale: 1.0)
                                .resizable()
                                .scaledToFit()
                        }
                        .clipped()
                        .id(displayedKey)
                        .transition(.opacity)
                } else {
                    Color.clear
                        .overlay {
                            Image(decorative: displayedImage, scale: 1.0)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                        .id(displayedKey)
                        .transition(.opacity)
                }
            } else if showsPlaceholderSymbol {
                Image(systemName: placeholderSymbol)
                    .font(.system(size: max(14, (size ?? 120) * 0.32), weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
        }
        .animation(preservePreviousDuringLoad ? .easeInOut(duration: 0.24) : nil, value: displayedKey)
        .modifier(OptionalSquareFrame(size: size))
        .clipShape(shape)
        .overlay {
            if showBorder && cornerRadius > 0 {
                shape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
        }
        .task(id: key) {
            if let hit = ArtworkCache.shared.cachedThumbnailSync(
                forAudioURL: song?.localURL,
                remoteURL: effectiveRemoteURL,
                maxPixelSize: targetPixels
            ) {
                if loadedKey != key || image == nil {
                    image = hit
                    loadedKey = key
                    onImageLoaded?(hit)
                }
                return
            }
            if loadedKey != key && !preservePreviousDuringLoad {
                image = nil
            }
            let localURL = song?.localURL
            let remote = effectiveRemoteURL
            guard localURL != nil || remote != nil else {
                image = nil
                loadedKey = key
                onImageLoaded?(nil)
                return
            }
            // Fast-path: local file already known to have no embedded/folder artwork -> zero flicker.
            if remote == nil, let localURL, ArtworkCache.shared.isKnownMissingLocalArtwork(for: localURL) {
                image = nil
                loadedKey = key
                onImageLoaded?(nil)
                return
            }
            let loaded = await ArtworkCache.shared.thumbnail(
                forAudioURL: localURL,
                remoteURL: remote,
                maxPixelSize: targetPixels
            )
            guard !Task.isCancelled else { return }
            image = loaded
            loadedKey = key
            onImageLoaded?(loaded)
        }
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
