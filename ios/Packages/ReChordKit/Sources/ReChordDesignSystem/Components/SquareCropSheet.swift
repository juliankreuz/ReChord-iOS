// ReChordUI — Square photo crop sheet for custom YouTube Music playlist covers
// (Upstream v1.31.0 SquareCropDialog + Scotty thumbnail upload parity).
// Monochrome Liquid Glass styling across Light / Dark / AMOLED Black.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ImageIO
import PhotosUI
import ReChordCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Lets the user pick a photo from the Photos library, pan & zoom inside a 1:1 square crop frame,
/// reset crop, and export a 1080×1080 JPEG payload ready for YouTube Music playlist cover upload.
public struct SquareCropSheet: View {
    public let playlistTitle: String
    public let customNavigationTitle: String?
    public let onSaveJPEG: (Data) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedPhotoItem: PhotosPickerItem?
    #if os(iOS)
    @State private var sourceImage: UIImage?
    #endif
    @State private var baseScale: CGFloat = 1.0
    @State private var baseOffset: CGSize = .zero
    @GestureState private var dragTranslation: CGSize = .zero
    @GestureState private var gestureMagnification: CGFloat = 1.0
    @State private var stageSide: CGFloat = 300
    @State private var isDecodingImage = false
    @State private var isUploading = false
    @State private var photoLoadGeneration = 0
    @State private var errorMessage: String?

    public init(
        playlistTitle: String,
        navigationTitle: String? = nil,
        onSaveJPEG: @escaping (Data) async throws -> Void
    ) {
        self.playlistTitle = playlistTitle
        self.customNavigationTitle = navigationTitle
        self.onSaveJPEG = onSaveJPEG
    }

    private var resolvedTitle: String {
        customNavigationTitle ?? ReChordL10n.string("change_cover", fallback: "Change cover")
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        let resolvedColors = colors
        NavigationStack {
            GeometryReader { geo in
                let computedSide = min(300, max(160, min(geo.size.width - 40, geo.size.height - 170)))
                ScrollView {
                    VStack(spacing: 18) {
                        #if os(iOS)
                        if isDecodingImage {
                            Spacer(minLength: 40)
                            ProgressView()
                                .tint(resolvedColors.primary)
                            Spacer(minLength: 40)
                        } else if let image = sourceImage {
                            cropStage(image: image, side: computedSide)
                                .padding(.top, 12)

                            HStack(spacing: 14) {
                                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                    Label(
                                        ReChordL10n.string("choose_photo", fallback: "Choose photo"),
                                        systemImage: "photo.on.rectangle"
                                    )
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(resolvedColors.onBackground)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(resolvedColors.surfaceVariant, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(isUploading)

                                Button {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        baseScale = 1.0
                                        baseOffset = .zero
                                    }
                                } label: {
                                    Label(
                                        ReChordL10n.string("reset_crop", fallback: "Reset crop"),
                                        systemImage: "arrow.counterclockwise"
                                    )
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(resolvedColors.onBackground)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(resolvedColors.surfaceVariant, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(isUploading)
                            }
                        } else {
                            Spacer(minLength: 32)
                            VStack(spacing: 14) {
                                Image(systemName: "photo.badge.plus")
                                    .font(.system(size: 42, weight: .light))
                                    .foregroundStyle(resolvedColors.onSurfaceVariant)
                                Text(resolvedTitle)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(resolvedColors.onBackground)
                                Text("Pick a square image from your Photos library for \"\(playlistTitle)\".")
                                    .font(.system(size: 14))
                                    .foregroundStyle(resolvedColors.onSurfaceVariant)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 28)

                                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                    Text(ReChordL10n.string("choose_photo", fallback: "Choose photo"))
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(resolvedColors.onPrimary)
                                        .padding(.horizontal, 22)
                                        .padding(.vertical, 12)
                                        .background(resolvedColors.primary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 6)
                            }
                            Spacer(minLength: 32)
                        }
                        #else
                        Spacer(minLength: 32)
                        Text("Custom playlist cover upload is available on iOS.")
                            .font(.subheadline)
                            .foregroundStyle(resolvedColors.onSurfaceVariant)
                        Spacer(minLength: 32)
                        #endif

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.system(size: 13))
                                .foregroundStyle(ReChordPalette.accentRed)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 20)
                        }

                        Spacer(minLength: 12)
                    }
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
                }
                .onAppear { stageSide = computedSide }
                .onChange(of: computedSide) { oldSide, newSide in
                    guard oldSide > 0, newSide > 0 else {
                        stageSide = newSide
                        return
                    }
                    let ratio = newSide / oldSide
                    stageSide = newSide
                    baseOffset = CGSize(width: baseOffset.width * ratio, height: baseOffset.height * ratio)
                }
            }
            .background(resolvedColors.background.ignoresSafeArea())
            .navigationTitle(resolvedTitle)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                    .disabled(isUploading || isDecodingImage)
                }
                #if os(iOS)
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        uploadCroppedCover()
                    } label: {
                        if isUploading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text(ReChordL10n.string("save", fallback: "Save"))
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(sourceImage == nil || isUploading || isDecodingImage)
                }
                #endif
            }
        }
        .tint(resolvedColors.primary)
        .interactiveDismissDisabled(isUploading || isDecodingImage)
        #if os(iOS)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            photoLoadGeneration += 1
            let generation = photoLoadGeneration
            errorMessage = nil
            isDecodingImage = true
            Task {
                defer {
                    if generation == photoLoadGeneration {
                        isDecodingImage = false
                    }
                }
                guard let data = try? await newItem.loadTransferable(type: Data.self) else {
                    if generation == photoLoadGeneration {
                        errorMessage = "Could not load selected image."
                    }
                    return
                }
                let decoded = await Task.detached(priority: .userInitiated) {
                    Self.downsampleImage(data: data, maxPixelSize: 2160)
                }.value
                guard generation == photoLoadGeneration else { return }
                if let img = decoded {
                    sourceImage = img
                    baseScale = 1.0
                    baseOffset = .zero
                } else {
                    errorMessage = "Could not load selected image."
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private nonisolated static func downsampleImage(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
        }
        return UIImage(data: data)
    }

    private func cropStage(image: UIImage, side: CGFloat) -> some View {
        let aspect = max(0.01, image.size.width / max(1, image.size.height))
        let fitW = aspect >= 1 ? side * aspect : side
        let fitH = aspect >= 1 ? side : side / aspect
        let liveScale = min(4.0, max(1.0, baseScale * gestureMagnification))
        let rawOffset = CGSize(
            width: baseOffset.width + dragTranslation.width,
            height: baseOffset.height + dragTranslation.height
        )
        let liveOffset = clampedOffset(rawOffset, fitW: fitW, fitH: fitH, stageSide: side, currentScale: liveScale)

        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: fitW, height: fitH)
                .scaleEffect(liveScale)
                .offset(liveOffset)
                .frame(width: side, height: side)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(colors.onBackground.opacity(0.35), lineWidth: 1.5)
                )
                .gesture(
                    DragGesture()
                        .updating($dragTranslation) { value, state, _ in
                            state = value.translation
                        }
                        .onEnded { value in
                            let currentScale = min(4.0, max(1.0, baseScale * gestureMagnification))
                            let raw = CGSize(
                                width: baseOffset.width + value.translation.width,
                                height: baseOffset.height + value.translation.height
                            )
                            baseOffset = clampedOffset(raw, fitW: fitW, fitH: fitH, stageSide: side, currentScale: currentScale)
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .updating($gestureMagnification) { value, state, _ in
                            state = value
                        }
                        .onEnded { value in
                            let nextScale = min(4.0, max(1.0, baseScale * value))
                            baseScale = nextScale
                            baseOffset = clampedOffset(baseOffset, fitW: fitW, fitH: fitH, stageSide: side, currentScale: nextScale)
                        }
                )
        }
    }

    private func clampedOffset(
        _ raw: CGSize,
        fitW: CGFloat,
        fitH: CGFloat,
        stageSide: CGFloat,
        currentScale: CGFloat
    ) -> CGSize {
        let maxX = max(0, (fitW * currentScale - stageSide) * 0.5)
        let maxY = max(0, (fitH * currentScale - stageSide) * 0.5)
        return CGSize(
            width: min(maxX, max(-maxX, raw.width)),
            height: min(maxY, max(-maxY, raw.height))
        )
    }

    private nonisolated static func renderSquareJPEG(
        from image: UIImage,
        stageSide: CGFloat,
        scale: CGFloat,
        offset: CGSize,
        outputSide: CGFloat = 1080
    ) -> Data? {
        let safeStage = max(1, stageSide)
        let aspect = max(0.01, image.size.width / max(1, image.size.height))
        let fitW = aspect >= 1 ? safeStage * aspect : safeStage
        let fitH = aspect >= 1 ? safeStage : safeStage / aspect
        let ratio = outputSide / safeStage

        let drawW = fitW * scale * ratio
        let drawH = fitH * scale * ratio
        let drawX = (outputSide - drawW) * 0.5 + offset.width * ratio
        let drawY = (outputSide - drawH) * 0.5 + offset.height * ratio

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outputSide, height: outputSide), format: format)
        let rendered = renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: outputSide, height: outputSide))
            image.draw(in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }
        return rendered.jpegData(compressionQuality: 0.9)
    }

    private func uploadCroppedCover() {
        guard !isUploading, !isDecodingImage, let image = sourceImage else { return }
        let capturedSide = stageSide
        let capturedScale = baseScale
        let capturedOffset = baseOffset
        isUploading = true
        errorMessage = nil
        Task {
            defer { isUploading = false }
            let jpeg = await Task.detached(priority: .userInitiated) {
                Self.renderSquareJPEG(
                    from: image,
                    stageSide: capturedSide,
                    scale: capturedScale,
                    offset: capturedOffset
                )
            }.value
            guard let jpeg else {
                errorMessage = "Could not render square cover image."
                return
            }
            do {
                try await onSaveJPEG(jpeg)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
    #endif
}
