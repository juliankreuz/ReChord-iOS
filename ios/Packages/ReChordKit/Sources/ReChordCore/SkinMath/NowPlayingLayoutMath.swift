import Foundation

// MARK: - 6. Inline Music Video Aspect Layout Math (Upstream v1.31.0 MusicVideoLayout.kt Parity)

/// Pure fitting math for inline Music Video containers (Square 1:1 vs Original aspect ratio).
public enum VideoBoxLayoutMath: Sendable {
    public static let minAspect: Double = 0.45
    public static let maxAspect: Double = 2.6

    /// Fits an inline music video container inside `maxWidth` × `maxHeight`:
    /// - `square == true`: largest 1:1 square that fits (picture crops to fill cleanly).
    /// - `square == false`: largest box at the video's true original aspect ratio clamped to `[0.45, 2.6]`.
    public static func computeVideoBoxSize(
        maxWidth: Double,
        maxHeight: Double,
        videoAspect: Double,
        square: Bool
    ) -> SkinSize {
        let w = max(1.0, maxWidth)
        let h = max(1.0, maxHeight)
        if square {
            let side = min(w, h)
            return SkinSize(width: side, height: side)
        }
        let ratio: Double
        if videoAspect.isFinite && videoAspect > 0 {
            ratio = min(maxAspect, max(minAspect, videoAspect))
        } else {
            ratio = 16.0 / 9.0
        }
        let fitW = min(w, h * ratio)
        let fitH = fitW / ratio
        return SkinSize(width: fitW, height: fitH)
    }
}

// MARK: - 14. Default Skin Native Cover Aspect Ratio & Drag-Only Volume Math (v1.32.1 Parity)

/// Fits artwork with native aspect ratio (`width / height`) strictly inside `maxWidth × maxHeight`
/// with zero overflow or overlap (Android `NowPlayingScreen.kt` `fitNativeAspectBox` parity).
public enum NativeCoverAspectMath {
    public static let minAspect: Double = 0.45
    public static let maxAspect: Double = 2.5

    public static func fitNativeAspectBox(
        maxWidth: Double,
        maxHeight: Double,
        aspect: Double?
    ) -> SkinSize {
        guard maxWidth.isFinite, maxHeight.isFinite, maxWidth > 0, maxHeight > 0 else {
            return SkinSize(width: 0, height: 0)
        }
        let ratio: Double
        if let aspect, aspect.isFinite, aspect > 0 {
            ratio = min(maxAspect, max(minAspect, aspect))
        } else {
            ratio = 1.0
        }
        let fitW = min(maxWidth, maxHeight * ratio)
        let fitH = min(maxHeight, fitW / ratio)
        return SkinSize(width: fitW, height: fitH)
    }
}

/// Pure relative-drag math for drag-only volume sliders (Android `ThinSlider.kt` `stepRelativeSlider` parity).
/// Prevents accidental taps or vertical swipes from jumping volume, clamps every step to `0...1` so
/// reversing direction after hitting either rail end has zero dead-zone, and guards zero/non-finite widths.
public enum DragOnlyVolumeMath {
    public static let defaultHorizontalSlop: Double = 8.0

    public static func stepRelativeSlider(
        current: Double,
        dragDeltaPx: Double,
        widthPx: Double,
        isRTL: Bool = false
    ) -> Double {
        let clamped = current.isFinite ? min(1.0, max(0.0, current)) : 0.0
        guard widthPx.isFinite, widthPx > 0, dragDeltaPx.isFinite else {
            return clamped
        }
        let signedDelta = isRTL ? -dragDeltaPx : dragDeltaPx
        return min(1.0, max(0.0, clamped + signedDelta / widthPx))
    }

    public static func shouldEngageHorizontalDrag(
        translationX: Double,
        translationY: Double,
        slop: Double = defaultHorizontalSlop
    ) -> Bool {
        guard translationX.isFinite, translationY.isFinite, slop.isFinite, slop >= 0 else {
            return false
        }
        let absX = abs(translationX)
        let absY = abs(translationY)
        return absX >= slop && absX > absY
    }
}
