// ReChordUI — Wallet-ratio Replay credit card & horizontal snap row (Android ReplayCard.kt + ReplayScreen.kt parity).
// Renders artwork-sampled static mesh backdrop, "YOUR LISTENING EXPERIENCE" header, ReChord emblem,
// embossed polished-ink headline figure, cardholder name ("RECHORD LISTENER" when signed out), and "MEMBER SINCE" MM/YY.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordLibrary
import SwiftUI

/// Wallet-ratio (`1.586:1`) Replay credit card matching Android `ReplayCreditCard`.
public struct ReplayCreditCardView: View {
    public let label: String
    public let value: String
    public let detail: String?
    public let artworkURL: URL?
    /// Cardholder display name; empty falls back to localized `"ReChord listener"`.
    public let holder: String
    /// Earliest listening month formatted as `MM/YY`, or `nil` if unavailable.
    public let memberSince: String?

    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur
    @State private var sampledTint: ArtworkTintSample?

    private static let cardAspectRatio: CGFloat = 1.586
    private static let cornerRadius: CGFloat = 20

    private static let polishedInk = LinearGradient(
        colors: [
            Color(red: 1.0, green: 1.0, blue: 1.0),
            Color(red: 0xF3 / 255.0, green: 0xF4 / 255.0, blue: 0xF8 / 255.0),
            Color(red: 0xC9 / 255.0, green: 0xCC / 255.0, blue: 0xD6 / 255.0),
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    private static let fallbackTint = ArtworkTintSample(
        primaryRed: 0.24, primaryGreen: 0.25, primaryBlue: 0.28,
        secondaryRed: 0.14, secondaryGreen: 0.15, secondaryBlue: 0.18,
        blob1Red: 0.30, blob1Green: 0.31, blob1Blue: 0.35,
        blob2Red: 0.20, blob2Green: 0.21, blob2Blue: 0.24,
        blob3Red: 0.26, blob3Green: 0.27, blob3Blue: 0.30,
        blob4Red: 0.16, blob4Green: 0.17, blob4Blue: 0.20,
        meshBaseRed: 0.10, meshBaseGreen: 0.10, meshBaseBlue: 0.12
    )

    public init(
        label: String,
        value: String,
        detail: String?,
        artworkURL: URL?,
        holder: String,
        memberSince: String?
    ) {
        self.label = label
        self.value = value
        self.detail = detail
        self.artworkURL = artworkURL
        self.holder = holder
        self.memberSince = memberSince
    }

    private var resolvedHolder: String {
        let trimmed = holder.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ReChordL10n.string("default_replay_holder", fallback: "ReChord listener").localizedUppercase
        }
        return trimmed.localizedUppercase
    }

    public var body: some View {
        let tint = sampledTint ?? Self.fallbackTint
        let cardShape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        // Color.clear drives the exact 1.586:1 wallet aspect ratio; background/overlay never distort height.
        Color.clear
            .aspectRatio(Self.cardAspectRatio, contentMode: .fit)
            .background {
                ZStack {
                    // Static artwork-sampled 4-blob mesh backdrop (pre-rasterized via MeshBackdropCache; zero live GPU blur).
                    cardBackdrop(for: tint)

                    // Deepened vertical scrim toward the foot so embossed lines stay crisp on any artwork palette.
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.18), location: 0.0),
                            .init(color: Color.black.opacity(0.30), location: 0.55),
                            .init(color: Color.black.opacity(0.55), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .clipped()
            }
            .overlay {
                VStack(alignment: .leading, spacing: 0) {
                    // Top row: "YOUR LISTENING EXPERIENCE" left + ReChord emblem right
                    HStack(alignment: .top, spacing: 10) {
                        Text(
                            ReChordL10n.string(
                                "your_listening_experience",
                                fallback: "Your listening experience"
                            ).localizedUppercase
                        )
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(1.4)
                        .lineSpacing(1.5)
                        .foregroundStyle(Color.white.opacity(0.72))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        ReChordLogoMark(color: .white, size: 28)
                            .accessibilityHidden(true)
                    }

                    Spacer(minLength: 6)

                    // Hero metric across the middle of the card
                    VStack(alignment: .leading, spacing: 2) {
                        Text(value)
                            .font(.system(size: 26, weight: .heavy))
                            .foregroundStyle(Self.polishedInk)
                            .shadow(color: Color.black.opacity(0.60), radius: 2.5, x: 0, y: 2)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)
                            .multilineTextAlignment(.leading)

                        Text(label.localizedUppercase)
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(1.8)
                            .foregroundStyle(Color.white.opacity(0.65))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    // Footer row: embossed cardholder + detail on leading; MEMBER SINCE + MM/YY on trailing
                    HStack(alignment: .bottom, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            embossedText(resolvedHolder, size: 13)
                            if let detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.system(size: 11, weight: .regular))
                                    .foregroundStyle(Color.white.opacity(0.60))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if let memberSince, !memberSince.isEmpty {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(
                                    ReChordL10n.string("member_since", fallback: "Member since")
                                        .localizedUppercase
                                )
                                .font(.system(size: 7.5, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(Color.white.opacity(0.55))
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)

                                embossedText(memberSince, size: 12)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .clipShape(cardShape)
            .contentShape(cardShape)
            .overlay(
                cardShape.stroke(Color.white.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 6)
            .task(id: artworkURL?.absoluteString ?? "") {
                await loadArtworkPalette()
            }
    }

    @ViewBuilder
    private func cardBackdrop(for tint: ArtworkTintSample) -> some View {
        if reduceDynamicBlur {
            LinearGradient(
                colors: [tint.blob1, tint.blob2, tint.blob3, tint.meshBase],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else if let meshImage = MeshBackdropCache.shared.backdropImage(for: tint) {
            Image(decorative: meshImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            LinearGradient(
                colors: [tint.blob1, tint.blob2, tint.blob3, tint.meshBase],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private func embossedText(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: .semibold, design: .monospaced))
            .tracking(1.6)
            .foregroundStyle(Self.polishedInk)
            .shadow(color: Color.black.opacity(0.60), radius: 2.0, x: 0, y: 1.5)
            .lineLimit(1)
    }

    private func loadArtworkPalette() async {
        guard let url = artworkURL else {
            sampledTint = nil
            return
        }
        let cacheKey = "replay-card:\(url.absoluteString)"
        if let cgImage = await ArtworkCache.shared.thumbnail(forRemoteURL: url, maxPixelSize: 128) {
            guard !Task.isCancelled else { return }
            sampledTint = await ArtworkCache.shared.tintSample(forKey: cacheKey, image: cgImage)
        }
    }
}

/// Horizontal snap-scrolling row of Replay credit cards matching Android `ReplayCardRow`.
public struct ReplayCardRowView<Destination: View>: View {
    public let cards: [ReplayHeroCard]
    public let holder: String
    public let memberSince: String?
    public let horizontalPadding: CGFloat
    public let destination: (ReplayHeroCard) -> Destination

    public init(
        cards: [ReplayHeroCard],
        holder: String,
        memberSince: String?,
        horizontalPadding: CGFloat = 16,
        @ViewBuilder destination: @escaping (ReplayHeroCard) -> Destination
    ) {
        self.cards = cards
        self.holder = holder
        self.memberSince = memberSince
        self.horizontalPadding = horizontalPadding
        self.destination = destination
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 14) {
                ForEach(cards) { card in
                    NavigationLink {
                        destination(card)
                    } label: {
                        ReplayCreditCardView(
                            label: card.label,
                            value: card.value,
                            detail: card.detail,
                            artworkURL: card.artworkURL,
                            holder: holder,
                            memberSince: memberSince
                        )
                        .frame(width: 300)
                    }
                    .buttonStyle(.plain)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 6)
        }
        .scrollTargetBehavior(.viewAligned)
    }
}
