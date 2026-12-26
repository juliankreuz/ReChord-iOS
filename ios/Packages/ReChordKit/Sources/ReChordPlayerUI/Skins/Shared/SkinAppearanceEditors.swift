// ReChordPlayerUI — Shared helpers & controls for Vinyl, Tape Deck, and Speaker appearance editors.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import SwiftUI

enum SkinAppearanceHelpers {
    static func paletteHex(for tintSample: ArtworkTintSample?) -> String? {
        guard let tintSample, tintSample != .neutral else { return nil }
        let r = ReChordSafeMath.safeRoundedInt(tintSample.primaryRed * 255.0, min: 0, max: 255)
        let g = ReChordSafeMath.safeRoundedInt(tintSample.primaryGreen * 255.0, min: 0, max: 255)
        let b = ReChordSafeMath.safeRoundedInt(tintSample.primaryBlue * 255.0, min: 0, max: 255)
        return String(format: "%02X%02X%02X", r, g, b)
    }

    static func buildSwatches(
        presets: [(name: String, hex: String)],
        tintSample: ArtworkTintSample?
    ) -> [(name: String, hex: String)] {
        var list: [(name: String, hex: String)] = []
        var seen: Set<String> = []
        if let albumHex = paletteHex(for: tintSample) {
            list.append(("Album", albumHex))
            seen.insert(albumHex)
        }
        for preset in presets where !seen.contains(preset.hex) {
            list.append(preset)
            seen.insert(preset.hex)
        }
        return list
    }

    static func normalizedHex(_ raw: String) -> String? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
            .uppercased()
        guard cleaned.count == 6, Color(hexString: cleaned) != nil else { return nil }
        return cleaned
    }

    static func artworkTaskKey(for song: Song?) -> String {
        "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.effectiveThumbnailURL?.absoluteString ?? "")"
    }

    static func backdropTopColor(for tintSample: ArtworkTintSample?) -> Color {
        let baseR = 0x14 / 255.0
        let baseG = 0x14 / 255.0
        let baseB = 0x17 / 255.0
        let accentR: Double
        let accentG: Double
        let accentB: Double
        if let tintSample, tintSample != .neutral {
            accentR = tintSample.primaryRed
            accentG = tintSample.primaryGreen
            accentB = tintSample.primaryBlue
        } else {
            accentR = 0x5E / 255.0
            accentG = 0x5F / 255.0
            accentB = 0x70 / 255.0
        }
        return Color(
            red: baseR + (accentR - baseR) * 0.30,
            green: baseG + (accentG - baseG) * 0.30,
            blue: baseB + (accentB - baseB) * 0.30
        )
    }
}

struct SkinCustomColorPickerCard: View {
    let swatches: [(name: String, hex: String)]
    let selectedHex: String?
    @Binding var hexDraft: String
    let hapticsEnabled: Bool
    let colors: ReChordColors
    var allowAutoReset: Bool = false
    var onSelectHex: (String?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 8)], spacing: 8) {
                if allowAutoReset {
                    let isAuto = selectedHex == nil || selectedHex?.isEmpty == true
                    Button {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        hexDraft = ""
                        onSelectHex(nil)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(colors.surfaceContainerHigh)
                                .frame(width: 38, height: 38)
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                        }
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isAuto ? colors.primary : colors.outline.opacity(0.45),
                                    lineWidth: isAuto ? 2.5 : 1.0
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReChordL10n.string("auto", fallback: "Auto"))
                }

                ForEach(swatches, id: \.hex) { preset in
                    let selected = selectedHex?.uppercased() == preset.hex
                    Button {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        hexDraft = preset.hex
                        onSelectHex(preset.hex)
                    } label: {
                        Circle()
                            .fill(Color(hexString: preset.hex) ?? .gray)
                            .frame(width: 38, height: 38)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        selected ? colors.primary : .white.opacity(0.25),
                                        lineWidth: selected ? 2.5 : 1.0
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(preset.name) #\(preset.hex)")
                }
            }

            HStack(spacing: 10) {
                Text("#")
                    .font(.system(size: 15, weight: .semibold).monospaced())
                    .foregroundStyle(colors.onSurfaceVariant)
                TextField("RRGGBB", text: $hexDraft)
                    .font(.system(size: 14.5, weight: .medium).monospaced())
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.characters)
                    #endif
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button(ReChordL10n.string("artwork_apply", fallback: "Apply")) {
                    if let cleaned = SkinAppearanceHelpers.normalizedHex(hexDraft) {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        hexDraft = cleaned
                        onSelectHex(cleaned)
                    }
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(colors.onPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(colors.primary, in: Capsule())
            }
        }
        .padding(12)
        .background(colors.surfaceVariant.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
