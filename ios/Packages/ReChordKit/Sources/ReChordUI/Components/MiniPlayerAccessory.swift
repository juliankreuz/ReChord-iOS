// ReChordUI — Adaptive MiniPlayer bar.
// Uses native iOS 26 TabView bottom accessory placement on iOS 26+ and frosted floating bar on iOS 18.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import SwiftUI

public struct MiniPlayerAccessory: View {
    public let player: ReChordPlayerEngine
    public let onExpand: () -> Void

    public init(player: ReChordPlayerEngine, onExpand: @escaping () -> Void) {
        self.player = player
        self.onExpand = onExpand
    }

    public var body: some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            LiquidGlassMiniPlayerAccessory(player: player, onExpand: onExpand)
        } else {
            MiniPlayerAccessoryContent(player: player, isInline: false, onExpand: onExpand)
        }
        #else
        MiniPlayerAccessoryContent(player: player, isInline: false, onExpand: onExpand)
        #endif
    }
}

#if os(iOS)
@available(iOS 26.0, *)
private struct LiquidGlassMiniPlayerAccessory: View {
    let player: ReChordPlayerEngine
    let onExpand: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayerAccessoryContent(
            player: player,
            isInline: placement == .inline,
            onExpand: onExpand
        )
    }
}
#endif

private struct MiniPlayerAccessoryContent: View {
    let player: ReChordPlayerEngine
    let isInline: Bool
    let onExpand: () -> Void

    var body: some View {
        HStack(spacing: isInline ? 8 : 12) {
            SongArtworkView(
                song: player.currentSong,
                size: isInline ? 30 : 40,
                cornerRadius: isInline ? 6 : 8
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(player.currentSong?.title ?? "Not Playing")
                    .font(isInline ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                    .lineLimit(1)
                if !isInline {
                    Text(player.currentSong?.artist ?? "Choose a track to listen")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: isInline ? 8 : 14) {
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(isInline ? .subheadline : .title3)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .disabled(player.currentSong == nil)

                if !isInline {
                    Button {
                        player.skipNext(manual: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.body)
                    }
                    .buttonStyle(.plain)
                    .disabled(player.queue.nextSong == nil)
                }
            }
        }
        .padding(.horizontal, isInline ? 10 : 14)
        .padding(.vertical, isInline ? 4 : 6)
        .contentShape(Rectangle())
        .onTapGesture {
            if player.currentSong != nil {
                onExpand()
            }
        }
    }
}
