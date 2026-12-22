// ReChordUI — Square photo crop sheet for custom YouTube Music playlist covers
// (Upstream v1.31.0 SquareCropDialog + Scotty thumbnail upload parity).
// Monochrome Liquid Glass styling across Light / Dark / AMOLED Black.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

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
    public let onSaveJPEG: (Data) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedPhotoItem: PhotosPickerItem?
    #if os(iOS)
    @State private var sourceImage: UIImage?
    #endif
    @State private var scale: CGFloat = 1.0
    @State private var baseScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var isUploading = false
    @State private var errorMessage: String?

    public init(
        playlistTitle: String,
        onSaveJPEG: @escaping (Data) async throws -> Void
    ) {
        self.playlistTitle = playlistTitle
        self.onSaveJPEG = onSaveJPEG
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                #if os(iOS)
                if let image = sourceImage {
                    cropStage(image: image)
                        .padding(.top, 16)

                    HStack(spacing: 14) {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label(
                                ReChordL10n.string("choose_photo", fallback: "Choose photo"),
                                systemImage: "photo.on.rectangle"
                            )
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(colors.surfaceVariant, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                scale = 1.0
                                baseScale = 1.0
                                offset = .zero
                                baseOffset = .zero
                            }
                        } label: {
                            Label(
                                ReChordL10n.string("reset_crop", fallback: "Reset crop"),
                                systemImage: "arrow.counterclockwise"
                            )
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(colors.surfaceVariant, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Spacer()
                    VStack(spacing: 14) {
                        Image(systemName: "photo.badge.plus")
                            .font(.system(size: 42, weight: .light))
                            .foregroundStyle(colors.onSurfaceVariant)
                        Text(ReChordL10n.string("change_cover", fallback: "Change cover"))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                        Text("Pick a square image from your Photos library for \"\(playlistTitle)\".")
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)

                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Text(ReChordL10n.string("choose_photo", fallback: "Choose photo"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 12)
                                .background(colors.primary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                    }
                    Spacer()
                }
                #else
                Spacer()
                Text("Custom playlist cover upload is available on iOS.")
                    .font(.subheadline)
                    .foregroundStyle(colors.onSurfaceVariant)
                Spacer()
                #endif

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }

                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("change_cover", fallback: "Change cover"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                    .disabled(isUploading)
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
                    .disabled(sourceImage == nil || isUploading)
                }
                #endif
            }
        }
        .tint(colors.primary)
        #if os(iOS)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            errorMessage = nil
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    sourceImage = img
                    scale = 1.0
                    baseScale = 1.0
                    offset = .zero
                    baseOffset = .zero
                } else {
                    errorMessage = "Could not load selected image."
                }
            }
        }
        #endif
    }

    #if os(iOS)
    private func cropStage(image: UIImage) -> some View {
        let stageSide: CGFloat = 300
        let aspect = max(0.01, image.size.width / max(1, image.size.height))
        let fitW = aspect >= 1 ? stageSide * aspect : stageSide
        let fitH = aspect >= 1 ? stageSide : stageSide / aspect

        return ZStack {
            Image(uiImage: image)
                .resizable()
                .frame(width: fitW, height: fitH)
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: stageSide, height: stageSide)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(colors.onBackground.opacity(0.35), lineWidth: 1.5)
                )
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            let raw = CGSize(
                                width: baseOffset.width + value.translation.width,
                                height: baseOffset.height + value.translation.height
                            )
                            offset = clampedOffset(raw, fitW: fitW, fitH: fitH, stageSide: stageSide, currentScale: scale)
                        }
                        .onEnded { _ in
                            baseOffset = offset
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let next = min(4.0, max(1.0, baseScale * value))
                            scale = next
                            offset = clampedOffset(offset, fitW: fitW, fitH: fitH, stageSide: stageSide, currentScale: next)
                        }
                        .onEnded { _ in
                            baseScale = scale
                            baseOffset = offset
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

    private func renderSquareJPEG(from image: UIImage, outputSide: CGFloat = 1080) -> Data? {
        let stageSide: CGFloat = 300
        let aspect = max(0.01, image.size.width / max(1, image.size.height))
        let fitW = aspect >= 1 ? stageSide * aspect : stageSide
        let fitH = aspect >= 1 ? stageSide : stageSide / aspect
        let ratio = outputSide / stageSide

        let drawW = fitW * scale * ratio
        let drawH = fitH * scale * ratio
        let drawX = (outputSide - drawW) * 0.5 + offset.width * ratio
        let drawY = (outputSide - drawH) * 0.5 + offset.height * ratio

        let format = UIGraphicsImageRendererFormat.default()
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
        guard let image = sourceImage,
              let jpeg = renderSquareJPEG(from: image) else {
            errorMessage = "Could not render square cover image."
            return
        }
        isUploading = true
        errorMessage = nil
        Task {
            defer { isUploading = false }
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
