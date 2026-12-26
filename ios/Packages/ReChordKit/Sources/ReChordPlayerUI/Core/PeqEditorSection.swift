// ReChordPlayerUI — 20-Band Parametric EQ (PEQ) profile manager, band inspector, and AutoEQ / Poweramp importer.
// Follows Apple iOS HIG monochrome inset-card grammar & upstream EqualizerScreen.kt PEQ parity.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Embedded Parametric EQ section shown inside `EqualizerSheet` when `EqualizerMode == .parametric`.
struct PeqEditorSection: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors
    let isControlsDisabled: Bool

    @State private var showFileImporter = false
    @State private var importFeedback: (message: String, isError: Bool)?
    @State private var renameTarget: PeqProfile?
    @State private var renameDraft = ""
    @State private var deleteTarget: PeqProfile?

    private static let maxImportBytes = 1_048_576

    private var activeProfile: PeqProfile? {
        player.settings.activePeqProfile
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            importCard

            if let feedback = importFeedback {
                HStack(spacing: 8) {
                    Image(systemName: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(feedback.isError ? ReChordPalette.warningAmber : ReChordPalette.verifiedGreen)
                    Text(feedback.message)
                        .font(.footnote)
                        .foregroundStyle(colors.onBackground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        importFeedback = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReChordL10n.string("dismiss", fallback: "Dismiss"))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(cardBackground)
            }

            profilesSection

            if let activeProfile, !activeProfile.bands.isEmpty {
                activeBandsSection(profile: activeProfile)
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.plainText, .json, .text],
            allowsMultipleSelection: false
        ) { result in
            handleFileImportResult(result)
        }
        .alert(
            ReChordL10n.string("equalizer_rename_preset_title", fallback: "Rename profile"),
            isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )
        ) {
            TextField(
                ReChordL10n.string("equalizer_peq_default_name", fallback: "Imported PEQ"),
                text: $renameDraft
            )
            Button(ReChordL10n.string("save", fallback: "Save")) {
                if let target = renameTarget {
                    _ = player.settings.renamePeqProfile(id: target.id, newName: renameDraft)
                }
                renameTarget = nil
                renameDraft = ""
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                renameTarget = nil
                renameDraft = ""
            }
        }
        .confirmationDialog(
            ReChordL10n.string("delete", fallback: "Delete"),
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = deleteTarget {
                Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                    player.settings.deletePeqProfile(id: target.id)
                    player.syncDspSettings()
                    deleteTarget = nil
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                deleteTarget = nil
            }
        } message: {
            if let target = deleteTarget {
                Text(target.name)
            }
        }
    }

    // MARK: - Import Card

    private var importCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showFileImporter = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("equalizer_peq_import", fallback: "Import PEQ profile"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("equalizer_peq_import_subtitle", fallback: "Load AutoEQ .txt or Poweramp .json"))
                            .font(.caption)
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(cardBackground)

            Text(ReChordL10n.string(
                "equalizer_peq_import_footer",
                fallback: "Supports Equalizer APO, AutoEQ, squig.link (.txt), and Poweramp (.json) files up to 20 bands."
            ))
            .font(.caption)
            .foregroundStyle(colors.onSurfaceVariant)
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Profiles List

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ReChordL10n.string("equalizer_peq_profiles", fallback: "Parametric EQ profiles").uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.35)
                .foregroundStyle(colors.onSurfaceVariant)
                .padding(.horizontal, 4)

            if player.settings.peqProfiles.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.title3)
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                    Text(ReChordL10n.string("equalizer_peq_empty_title", fallback: "No PEQ profiles imported"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(colors.onBackground)
                    Text(ReChordL10n.string("equalizer_peq_empty_subtitle", fallback: "Import a .txt or .json file to apply parametric EQ"))
                        .font(.caption)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .padding(.horizontal, 16)
                .background(cardBackground)
            } else {
                VStack(spacing: 0) {
                    let profiles = player.settings.peqProfiles
                    ForEach(Array(profiles.enumerated()), id: \.element.id) { idx, profile in
                        if idx > 0 {
                            Divider()
                                .overlay(colors.outline)
                                .padding(.leading, 48)
                        }
                        profileRow(profile, selected: activeProfile?.id == profile.id)
                    }
                }
                .background(cardBackground)
            }
        }
    }

    private func profileRow(_ profile: PeqProfile, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                player.settings.setActivePeqProfile(profile.id)
                if !player.settings.eqEnabled && !player.isEffectivePurePathActive {
                    player.settings.eqEnabled = true
                }
                player.syncDspSettings()
                ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "slider.horizontal.3")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(selected ? colors.primary : colors.onSurfaceVariant)
                        .frame(width: 24, height: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Text(ReChordL10n.format(
                            "equalizer_peq_profile_meta",
                            fallback: "%1$d bands · Preamp %2$@",
                            profile.bands.count,
                            formatGain(profile.preampDb)
                        ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    renameDraft = profile.name
                    renameTarget = profile
                } label: {
                    Label(ReChordL10n.string("rename", fallback: "Rename"), systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deleteTarget = profile
                } label: {
                    Label(ReChordL10n.string("delete", fallback: "Delete"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReChordL10n.string("more_options", fallback: "More options"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
    }

    // MARK: - Active Bands Table

    private func activeBandsSection(profile: PeqProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ReChordL10n.format(
                "equalizer_peq_bands_header",
                fallback: "Active bands (%1$d)",
                profile.bands.count
            ).uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.35)
            .foregroundStyle(colors.onSurfaceVariant)
            .padding(.horizontal, 4)

            VStack(spacing: 8) {
                HStack {
                    Text(ReChordL10n.string("equalizer_preamp", fallback: "Preamp"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                    Spacer()
                    Text(formatGain(profile.preampDb))
                        .font(.caption.weight(.semibold).monospaced())
                        .foregroundStyle(colors.onBackground)
                }

                Divider().overlay(colors.outline)

                ForEach(Array(profile.bands.enumerated()), id: \.offset) { idx, band in
                    HStack(spacing: 8) {
                        Text(String(
                            format: "%02d  %-2s  %@",
                            idx + 1,
                            (filterCode(band.kind) as NSString).utf8String ?? "PK",
                            formatFrequency(band.frequencyHz)
                        ))
                        .font(.caption.monospaced())
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                        Spacer()
                        Text(String(format: "%@   Q %.2f", formatGain(band.gainDb), band.q))
                            .font(.caption.monospaced())
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }
                }
            }
            .padding(14)
            .background(cardBackground)
            .opacity(isControlsDisabled ? 0.50 : 1.0)
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(colors.surfaceVariant)
            .overlay {
                if colors.isAmoled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                }
            }
    }

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        switch result {
        case .failure:
            importFeedback = (
                ReChordL10n.string("equalizer_peq_import_failed", fallback: "Could not read PEQ profile"),
                true
            )
        case .success(let urls):
            guard let url = urls.first else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didAccess { url.stopAccessingSecurityScopedResource() }
            }
            guard let rawText = readBoundedUTF8Text(from: url, maxBytes: Self.maxImportBytes) else {
                importFeedback = (
                    ReChordL10n.string("equalizer_peq_import_failed", fallback: "Could not read PEQ profile"),
                    true
                )
                return
            }
            let stem = url.deletingPathExtension().lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = stem.isEmpty
                ? ReChordL10n.string("equalizer_peq_default_name", fallback: "Imported PEQ")
                : stem

            switch PeqProfileParser.parse(rawText, fallbackName: fallbackName) {
            case .success(let profiles):
                let imported = player.settings.importPeqProfiles(profiles)
                player.settings.eqMode = .parametric
                if !player.settings.eqEnabled && !player.isEffectivePurePathActive {
                    player.settings.eqEnabled = true
                }
                player.syncDspSettings()
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                if profiles.count == 1 {
                    let name = imported?.name ?? profiles[0].name
                    importFeedback = (
                        ReChordL10n.format("equalizer_peq_imported_single", fallback: "Imported %1$@", name),
                        false
                    )
                } else {
                    importFeedback = (
                        ReChordL10n.format("equalizer_peq_imported_multiple", fallback: "Imported %1$d PEQ profiles", profiles.count),
                        false
                    )
                }
            case .failure(let reason):
                let prefix = ReChordL10n.string("equalizer_peq_import_failed", fallback: "Could not read PEQ profile")
                importFeedback = ("\(prefix): \(reason)", true)
            }
        }
    }

    private func readBoundedUTF8Text(from url: URL, maxBytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while true {
            guard let chunk = try? handle.read(upToCount: 8_192), !chunk.isEmpty else { break }
            if data.count + chunk.count > maxBytes { return nil }
            data.append(chunk)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private func filterCode(_ kind: FilterKind) -> String {
        switch kind {
        case .bell: return "PK"
        case .lowShelf: return "LS"
        case .highShelf: return "HS"
        }
    }

    private func formatGain(_ db: Float) -> String {
        let clamped = abs(db) < 0.05 ? 0.0 : Double(db)
        return String(format: "%+.1f dB", clamped)
    }

    private func formatFrequency(_ hz: Float) -> String {
        if hz >= 1_000 {
            let khz = Double(hz) / 1_000.0
            let rounded = (khz * 10).rounded() / 10
            if abs(rounded - rounded.rounded()) < 0.01 {
                return String(format: "%.0f kHz", rounded)
            }
            return String(format: "%.1f kHz", rounded)
        }
        return "\(Int(hz.rounded())) Hz"
    }
}
