// NowPlayingView — Artwork-driven backdrop & interactive sheet drag arbitration.
import AVFoundation
import CoreGraphics
#if os(iOS)
import MediaPlayer
import UIKit
#endif
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension NowPlayingView {
    // MARK: - Dynamic Artwork-Driven Backdrop & Lyrics Accent (Android MeshGradient.kt + ArtworkPalette.kt Parity)

    var backdropTintTaskKey: String {
        let song = player.currentSong
        return "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.effectiveThumbnailURL?.absoluteString ?? "")|\(player.settings.dynamicArtworkTint)|\(artworkReloadNonce)"
    }

    var dynamicLyricAccent: Color {
        player.settings.dynamicArtworkTint ? tintSample.lyricAccent : .white
    }

    var backdropLayer: some View {
        let theme = skin == .default ? player.settings.playerTheme : .default
        let useTint = player.settings.dynamicArtworkTint && theme != .simple
        let effectiveTint = useTint ? tintSample : .neutral
        return ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.05)
            if theme != .simple {
                DynamicMeshBackdropView(
                    tint: effectiveTint,
                    reduceBlur: reduceBlur || theme == .legacy
                )
                .opacity(theme == .legacy ? 0.68 : 1.0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: effectiveTint)
            }
        }
    }

    func updateBackdropTint(for song: Song?) async {
        let effectiveURL = song?.effectiveThumbnailURL
        guard player.settings.dynamicArtworkTint,
              let song,
              song.localURL != nil || effectiveURL != nil else {
            if !Task.isCancelled {
                tintSample = .neutral
            }
            return
        }
        // Hold the previous song's palette while the new artwork decodes (zero neutral flash between skips).
        let key = "v3:\(song.localURL?.absoluteString ?? effectiveURL?.absoluteString ?? song.videoId)"
        if let cgImage = await ArtworkCache.shared.thumbnail(
            forAudioURL: song.localURL,
            remoteURL: effectiveURL,
            maxPixelSize: 160
        ) {
            let sample = await ArtworkCache.shared.tintSample(forKey: key, image: cgImage)
            if !Task.isCancelled {
                tintSample = sample
            }
        } else if !Task.isCancelled {
            tintSample = .neutral
        }
    }

    // MARK: - Interactive Sheet Drag Arbitration (Android PlayerSheetMotion Parity)

    var hasBlockingOverlay: Bool {
        showContextMenu || showAudioOutput || showAudioPipeline
            || showLayoutPicker || showListenTogether || showEqualizer
            || showSleepTimer || showSongInfo || showLyricsOffsetSheet
            || showAutoMixOverview || editingTagSong != nil
            || playlistPickerSong != nil || webdavUploadSong != nil
            || changeArtworkSong != nil || openFolderRequest != nil
            || pendingDeleteSong != nil || actionErrorMessage != nil
            || relatedBrowse != nil || sharePayload != nil
    }

    var currentSheetOffsetY: CGFloat {
        sheetController?.offsetY ?? fallbackDismissOffset
    }

    func dismissPlayer(velocityY: CGFloat = 0) {
        if let sheetController {
            sheetController.close(
                animated: !reduceMotion,
                velocityY: velocityY,
                reduceMotion: reduceMotion
            )
        } else if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    var handleSheetDragGesture: some Gesture {
        DragGesture(
            minimumDistance: CGFloat(NowPlayingSheetMotionMath.handleTouchSlop),
            coordinateSpace: .global
        )
        .updating($isHandleDragAlive) { _, alive, _ in
            alive = true
        }
        .onChanged { value in
            handleSheetDragChanged(value, startedOnHandle: true)
        }
        .onEnded { value in
            handleSheetDragEnded(value, startedOnHandle: true)
        }
    }

    var bodySheetDragGesture: some Gesture {
        DragGesture(
            minimumDistance: CGFloat(NowPlayingSheetMotionMath.bodyTouchSlop),
            coordinateSpace: .global
        )
        .updating($isBodyDragAlive) { _, alive, _ in
            alive = true
        }
        .onChanged { value in
            handleSheetDragChanged(value, startedOnHandle: false)
        }
        .onEnded { value in
            handleSheetDragEnded(value, startedOnHandle: false)
        }
    }

    func handleSheetDragChanged(_ value: DragGesture.Value, startedOnHandle: Bool) {
        guard !hasBlockingOverlay else { return }

        if !startedOnHandle {
            // Handle drag owns the gesture if started on the pill or compact header.
            if sheetGestureState.activeDragStartedOnHandle || isHandleDragAlive { return }
            // Lyrics and Queue panes scroll vertically inside their bodies; only the top handle
            // and compact header drag down to minimize when those panes are active.
            if showLyrics || showQueue { return }
        }

        // Clear any stale `.rejected` latch left behind when an earlier gesture was cancelled
        // without delivering `.onEnded` (e.g. backgrounding or system gesture interruption).
        if sheetGestureState.activeDragAxis == .rejected,
           sheetGestureState.activeDragStartedOnHandle != startedOnHandle {
            sheetGestureState.activeDragAxis = .undecided
            sheetGestureState.activeDragStartedOnHandle = false
        }

        if sheetGestureState.activeDragAxis == .undecided {
            if !startedOnHandle && sheetGestureState.hasActiveChildGesture {
                sheetGestureState.activeDragAxis = .rejected
                sheetGestureState.activeDragStartedOnHandle = false
                return
            }

            let resolved = NowPlayingSheetMotionMath.resolveDragAxis(
                dx: Double(value.translation.width),
                dy: Double(value.translation.height),
                startedOnHandle: startedOnHandle
            )
            guard resolved != .undecided else { return }

            sheetGestureState.activeDragAxis = resolved
            sheetGestureState.activeDragStartedOnHandle = startedOnHandle

            if resolved == .dismiss {
                let slop = CGFloat(
                    startedOnHandle
                        ? NowPlayingSheetMotionMath.handleTouchSlop
                        : NowPlayingSheetMotionMath.bodyTouchSlop
                )
                sheetController?.beginDrag()
                sheetGestureState.dragOriginOffsetY = currentSheetOffsetY
                sheetGestureState.dragStartTranslationY = min(value.translation.height, slop)
                sheetGestureState.isSheetDragging = true
            } else {
                return
            }
        }

        guard sheetGestureState.activeDragAxis == .dismiss,
              sheetGestureState.activeDragStartedOnHandle == startedOnHandle else {
            return
        }

        let deltaY = value.translation.height - sheetGestureState.dragStartTranslationY
        let nextOffset = max(0, sheetGestureState.dragOriginOffsetY + deltaY)
        sheetGestureState.lastDragOffsetY = nextOffset

        if let sheetController {
            sheetController.updateDrag(offset: nextOffset)
        } else {
            fallbackDismissOffset = nextOffset
        }
    }

    func handleSheetDragEnded(_ value: DragGesture.Value, startedOnHandle: Bool) {
        guard sheetGestureState.activeDragStartedOnHandle == startedOnHandle
                || sheetGestureState.activeDragAxis == .undecided else {
            return
        }

        let wasDismissing = (sheetGestureState.activeDragAxis == .dismiss)
        let origin = sheetGestureState.dragOriginOffsetY
        let startTranslation = sheetGestureState.dragStartTranslationY

        sheetGestureState.activeDragAxis = .undecided
        sheetGestureState.activeDragStartedOnHandle = false
        sheetGestureState.dragStartTranslationY = 0
        sheetGestureState.isSheetDragging = false

        guard wasDismissing else { return }

        let finalOffset = max(0, origin + (value.translation.height - startTranslation))
        let velocityY = value.velocity.height
        sheetGestureState.lastDragOffsetY = finalOffset

        if let sheetController {
            sheetController.endDrag(
                offset: finalOffset,
                velocityY: velocityY,
                reduceMotion: reduceMotion
            )
        } else {
            let shouldDismiss = NowPlayingSheetMotionMath.shouldDismiss(
                offset: Double(finalOffset),
                velocityY: Double(velocityY),
                travel: 852
            )
            if shouldDismiss {
                dismissPlayer(velocityY: velocityY)
            } else if reduceMotion {
                fallbackDismissOffset = 0
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 1.0)) {
                    fallbackDismissOffset = 0
                }
            }
        }
    }

    func settleInterruptedSheetDragIfNeeded(force: Bool = false) {
        guard force || (!isHandleDragAlive && !isBodyDragAlive) else { return }
        guard sheetGestureState.activeDragAxis != .undecided || sheetGestureState.isSheetDragging else { return }

        let wasDismissing = (sheetGestureState.activeDragAxis == .dismiss) || sheetGestureState.isSheetDragging
        let lastOffset = sheetGestureState.lastDragOffsetY
        sheetGestureState.activeDragAxis = .undecided
        sheetGestureState.activeDragStartedOnHandle = false
        sheetGestureState.dragStartTranslationY = 0
        sheetGestureState.isSheetDragging = false

        guard wasDismissing else { return }

        if let sheetController {
            sheetController.endDrag(
                offset: lastOffset,
                velocityY: 0,
                reduceMotion: reduceMotion
            )
        } else if reduceMotion {
            fallbackDismissOffset = 0
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 1.0)) {
                fallbackDismissOffset = 0
            }
        }
    }

}
