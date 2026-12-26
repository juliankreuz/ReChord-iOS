// ReChordUI — 12-Band Vertical Equalizer + Interactive 2D Tone Pad + Custom Presets + Limiter & Balance.
// Matches Android EqualizerScreen.kt grammar & ReChord monochrome palette.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

public struct EqualizerSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""
    @State private var showResetConfirm = false
    @State private var pendingDeletePreset: CustomEqualizerPreset?

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isBypassedByPurePath: Bool {
        player.isEffectivePurePathActive
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if isBypassedByPurePath {
                        Label(
                            player.isAutoUsbPurePathActive
                                ? "Equalizer is automatically bypassed while a USB DAC is connected. Your preset will resume on Bluetooth or speakers."
                                : "Equalizer is bypassed while Pure Path (Bit-Perfect) is active.",
                            systemImage: "info.circle"
                        )
                        .font(.footnote)
                        .foregroundStyle(ReChordPalette.warningAmber)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(ReChordPalette.warningAmber.opacity(0.35), lineWidth: 0.75)
                        }
                    }

                    // Master EQ Enable toggle card
                    HStack {
                        Toggle("Enable Equalizer", isOn: Binding(
                            get: { player.settings.eqEnabled },
                            set: {
                                player.settings.eqEnabled = $0
                                player.syncDspSettings()
                            }
                        ))
                        .tint(colors.isDark ? Color(white: 0.45) : .black)
                        .disabled(isBypassedByPurePath)
                    }
                    .padding(14)
                    .background(cardBackground)

                    // Mode picker: Tone Pad vs 12-Band vs 20-Band PEQ (matching Android EqualizerScreen.kt)
                    Picker("Mode", selection: Binding(
                        get: { player.settings.eqMode },
                        set: { newMode in
                            player.settings.eqMode = newMode
                            player.syncDspSettings()
                        }
                    )) {
                        Text(ReChordL10n.string("equalizer_dynamic", fallback: "Tone Pad")).tag(EqualizerMode.dynamic)
                        Text(ReChordL10n.string("equalizer_manual", fallback: "12-Band")).tag(EqualizerMode.manual)
                        Text(ReChordL10n.string("equalizer_peq", fallback: "PEQ")).tag(EqualizerMode.parametric)
                    }
                    .pickerStyle(.segmented)

                    switch player.settings.eqMode {
                    case .dynamic:
                        tonePadSection
                    case .manual:
                        presetRow
                        verticalTwelveBandBoard
                    case .parametric:
                        PeqEditorSection(
                            player: player,
                            colors: colors,
                            isControlsDisabled: isBypassedByPurePath || !player.settings.eqEnabled
                        )
                    }

                    preampAndOutputSection
                }
                .padding()
            }
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle("Equalizer")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("reset", fallback: "Reset")) {
                        showResetConfirm = true
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                }
            }
            .confirmationDialog(
                ReChordL10n.string("reset_equalizer", fallback: "Reset Equalizer"),
                isPresented: $showResetConfirm,
                titleVisibility: .visible
            ) {
                Button(ReChordL10n.string("reset", fallback: "Reset"), role: .destructive) {
                    player.settings.applyPreset(.flat)
                    player.settings.eqPreampDb = 0
                    player.settings.eqToneX = 0
                    player.settings.eqToneY = 0
                    player.settings.eqBalance = 0
                    player.syncDspSettings()
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            } message: {
                Text("Reset all EQ bands, tone pad, preamp, and balance to flat?")
            }
            .confirmationDialog(
                ReChordL10n.string("delete_preset", fallback: "Delete Preset"),
                isPresented: Binding(
                    get: { pendingDeletePreset != nil },
                    set: { if !$0 { pendingDeletePreset = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let preset = pendingDeletePreset {
                    Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                        player.settings.deleteCustomPreset(id: preset.id)
                        pendingDeletePreset = nil
                    }
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                    pendingDeletePreset = nil
                }
            } message: {
                if let preset = pendingDeletePreset {
                    Text("Delete custom preset \"\(preset.name)\"?")
                }
            }
            .alert("Save Custom Preset", isPresented: $showSavePresetAlert) {
                TextField("Preset name", text: $newPresetName)
                Button("Save") {
                    player.settings.saveCustomPreset(name: newPresetName)
                    newPresetName = ""
                }
                Button("Cancel", role: .cancel) {
                    newPresetName = ""
                }
            } message: {
                Text("Save the current 12-band EQ curve and preamp settings.")
            }
        }
        .tint(colors.primary)
    }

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

    // MARK: - Presets + Custom Presets

    private var presetRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PRESETS")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.35)
                    .foregroundStyle(colors.onSurfaceVariant)
                Spacer()
                Button {
                    showSavePresetAlert = true
                } label: {
                    Label("Save", systemImage: "plus.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(colors.onBackground)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(player.settings.customEqPresets) { custom in
                        Button {
                            player.settings.applyCustomPreset(custom)
                            player.syncDspSettings()
                        } label: {
                            Text(custom.name)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(colors.surfaceContainerHigh))
                                .foregroundStyle(colors.onBackground)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                pendingDeletePreset = custom
                            } label: {
                                Label("Delete Preset", systemImage: "trash")
                            }
                        }
                    }

                    let active = EqualizerPreset.matching(bandsDb: player.settings.eqBandsDb)
                    ForEach(EqualizerPreset.allCases.filter { $0 != .custom }) { preset in
                        let isSelected = active == preset
                        Button(preset.displayName) {
                            player.settings.applyPreset(preset)
                            player.syncDspSettings()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            Capsule()
                                .fill(isSelected ? colors.primary : colors.surfaceVariant)
                        )
                        .overlay {
                            if !isSelected && colors.isAmoled {
                                Capsule()
                                    .stroke(colors.outline, lineWidth: 0.75)
                            }
                        }
                        .foregroundStyle(isSelected ? colors.onPrimary : colors.onBackground)
                    }
                }
            }
        }
    }

    // MARK: - Vertical 12-Band Graphic EQ Board (Android EqualizerScreen.kt Parity)

    private var verticalTwelveBandBoard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("12-BAND GRAPHIC EQ")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.35)
                    .foregroundStyle(colors.onSurfaceVariant)
                Spacer()
                Text("±\(Int(EqLayout.manualRangeDb)) dB")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(0..<EqLayout.manualCount, id: \.self) { index in
                        let gain = index < player.settings.eqBandsDb.count ? player.settings.eqBandsDb[index] : 0
                        VerticalBandFader(
                            label: EqLayout.manualBandLabels[index],
                            valueDb: gain,
                            rangeDb: EqLayout.manualRangeDb,
                            disabled: isBypassedByPurePath || !player.settings.eqEnabled,
                            colors: colors
                        ) { updated in
                            var bands = player.settings.eqBandsDb
                            if index < bands.count {
                                bands[index] = updated
                                player.settings.eqBandsDb = bands
                                player.syncDspSettings()
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    // MARK: - Interactive 2D Tone Pad Canvas (Android TonePad parity)

    private var tonePadSection: some View {
        VStack(spacing: 14) {
            InteractiveTonePadCanvas(
                toneX: Binding(
                    get: { player.settings.eqToneX },
                    set: {
                        player.settings.eqToneX = $0
                        if !player.settings.eqEnabled { player.settings.eqEnabled = true }
                        player.syncDspSettings()
                    }
                ),
                toneY: Binding(
                    get: { player.settings.eqToneY },
                    set: {
                        player.settings.eqToneY = $0
                        if !player.settings.eqEnabled { player.settings.eqEnabled = true }
                        player.syncDspSettings()
                    }
                ),
                disabled: isBypassedByPurePath,
                colors: colors
            )
            .frame(height: 230)

            // Broad / Focused choice buttons matching Android TonePad bandwidth picker
            HStack(spacing: 8) {
                bandwidthPill(title: "Broad", subtitle: "Gentle musical shelves", isSelected: !player.settings.eqToneFocused) {
                    player.settings.eqToneFocused = false
                    player.syncDspSettings()
                }
                bandwidthPill(title: "Focused", subtitle: "Tighter vocal & bass", isSelected: player.settings.eqToneFocused) {
                    player.settings.eqToneFocused = true
                    player.syncDspSettings()
                }
            }
        }
        .padding(14)
        .background(cardBackground)
    }

    private func bandwidthPill(title: String, subtitle: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? colors.onPrimary : colors.onBackground)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? colors.onPrimary.opacity(0.75) : colors.onSurfaceVariant)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? colors.primary : colors.surfaceContainerHigh)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Preamp, Limiter & L/R Balance

    private var preampAndOutputSection: some View {
        VStack(spacing: 12) {
            Toggle("Auto Make-Up Preamp", isOn: Binding(
                get: { player.settings.eqAutoPreamp },
                set: {
                    player.settings.eqAutoPreamp = $0
                    player.syncDspSettings()
                }
            ))
            .tint(colors.isDark ? Color(white: 0.45) : .black)

            if player.settings.eqMode != .parametric {
                HStack {
                    Text("Manual Preamp")
                        .foregroundStyle(colors.onBackground)
                    Spacer()
                    Text(String(format: "%+.1f dB", player.settings.eqPreampDb))
                        .monospacedDigit()
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                Slider(
                    value: Binding(
                        get: { Double(player.settings.eqPreampDb) },
                        set: {
                            player.settings.eqPreampDb = Float(($0 * 2).rounded() / 2)
                            player.syncDspSettings()
                        }
                    ),
                    in: -Double(EqLayout.preampRangeDb)...Double(EqLayout.preampRangeDb),
                    step: 0.5
                )
                .tint(colors.primary)
            }

            Divider().overlay(colors.outline)

            Toggle("Soft Clipping Limiter", isOn: Binding(
                get: { player.settings.eqLimiterEnabled },
                set: {
                    player.settings.eqLimiterEnabled = $0
                    player.syncDspSettings()
                }
            ))
            .tint(colors.isDark ? Color(white: 0.45) : .black)

            HStack {
                Text("L / R Balance")
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Text(balanceLabel(player.settings.eqBalance))
                    .monospacedDigit()
                    .foregroundStyle(colors.onSurfaceVariant)
            }
            Slider(
                value: Binding(
                    get: { Double(player.settings.eqBalance) },
                    set: {
                        let snapped = abs($0) < 0.04 ? 0.0 : $0
                        player.settings.eqBalance = Float(snapped)
                        player.syncDspSettings()
                    }
                ),
                in: -1.0...1.0
            )
            .tint(colors.primary)
        }
        .padding(14)
        .background(cardBackground)
    }

    private func balanceLabel(_ value: Float) -> String {
        if abs(value) < 0.03 { return "Center" }
        let pct = Int((abs(value) * 100).rounded())
        return value < 0 ? "L \(pct)%" : "R \(pct)%"
    }
}

// MARK: - Vertical Band Fader

private struct VerticalBandFader: View {
    let label: String
    let valueDb: Float
    let rangeDb: Float
    let disabled: Bool
    let colors: ReChordColors
    let onChange: (Float) -> Void

    private let trackHeight: CGFloat = 148

    var body: some View {
        let normalized = CGFloat((valueDb + rangeDb) / (2 * rangeDb))
        let clamped = min(1, max(0, normalized))

        VStack(spacing: 8) {
            Text(String(format: "%+.0f", valueDb))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(abs(valueDb) > 0.1 ? colors.onBackground : colors.onSurfaceVariant)
                .frame(width: 34)

            GeometryReader { geo in
                let h = geo.size.height
                let midY = h * 0.5
                let knobY = h * (1.0 - clamped)

                ZStack(alignment: .top) {
                    // Track rail
                    Capsule()
                        .fill(colors.outline.opacity(0.65))
                        .frame(width: 4, height: h)
                        .frame(maxWidth: .infinity)

                    // Center 0 dB tick
                    Rectangle()
                        .fill(colors.onSurfaceVariant.opacity(0.55))
                        .frame(width: 12, height: 1)
                        .offset(y: midY)

                    // Active fill from center
                    Capsule()
                        .fill(colors.primary)
                        .frame(width: 4, height: max(2, abs(knobY - midY)))
                        .offset(y: min(midY, knobY))
                        .frame(maxWidth: .infinity)

                    // Knob thumb
                    Circle()
                        .fill(colors.primary)
                        .frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .offset(y: max(0, min(h - 16, knobY - 8)))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            guard !disabled else { return }
                            let frac = 1.0 - min(1.0, max(0.0, drag.location.y / max(1, h)))
                            let raw = Float(frac) * (2 * rangeDb) - rangeDb
                            let stepped = (raw * 2).rounded() / 2
                            onChange(max(-rangeDb, min(rangeDb, stepped)))
                        }
                )
            }
            .frame(width: 34, height: trackHeight)
            .opacity(disabled ? 0.45 : 1.0)

            Text(label)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(colors.onSurfaceVariant)
                .frame(width: 34)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) band")
        .accessibilityValue(String(format: "%+.1f dB", valueDb))
        .accessibilityAdjustableAction { direction in
            guard !disabled else { return }
            switch direction {
            case .increment:
                onChange(min(rangeDb, valueDb + 1.0))
            case .decrement:
                onChange(max(-rangeDb, valueDb - 1.0))
            @unknown default:
                break
            }
        }
    }
}

// MARK: - Interactive 2D Tone Pad Canvas

private struct InteractiveTonePadCanvas: View {
    @Binding var toneX: Int
    @Binding var toneY: Int
    let disabled: Bool
    let colors: ReChordColors

    var body: some View {
        let maxSteps = Double(EqLayout.toneSteps)
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let nx = (Double(toneX) / maxSteps + 1.0) * 0.5
            let ny = (1.0 - Double(toneY) / maxSteps) * 0.5
            let knobX = CGFloat(min(1, max(0, nx))) * w
            let knobY = CGFloat(min(1, max(0, ny))) * h

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colors.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    )

                // Subtle crosshair grid
                Canvas { ctx, size in
                    var grid = Path()
                    grid.move(to: CGPoint(x: size.width * 0.5, y: 12))
                    grid.addLine(to: CGPoint(x: size.width * 0.5, y: size.height - 12))
                    grid.move(to: CGPoint(x: 12, y: size.height * 0.5))
                    grid.addLine(to: CGPoint(x: size.width - 12, y: size.height * 0.5))
                    ctx.stroke(grid, with: .color(colors.outline.opacity(0.75)), lineWidth: 0.75)

                    // Radial focus ring around puck
                    let ringRect = CGRect(x: knobX - 24, y: knobY - 24, width: 48, height: 48)
                    ctx.stroke(Path(ellipseIn: ringRect), with: .color(colors.primary.opacity(0.25)), lineWidth: 1)
                }

                // Axis corner labels
                VStack {
                    Text("MID BOOST")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.8))
                        .padding(.top, 8)
                    Spacer()
                    HStack {
                        Text("WARM")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.8))
                        Spacer()
                        Text("BRIGHT")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.8))
                    }
                    .padding(.horizontal, 12)
                    Spacer()
                    Text("MID SCOOP")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.8))
                        .padding(.bottom, 8)
                }
                .overlay(alignment: .topTrailing) {
                    Text("X \(toneX >= 0 ? "+" : "")\(toneX) · Y \(toneY >= 0 ? "+" : "")\(toneY)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(colors.surfaceContainerHigh.opacity(0.85), in: Capsule())
                        .padding(8)
                }

                // Draggable monochrome tone puck
                Circle()
                    .fill(colors.primary)
                    .frame(width: 22, height: 22)
                    .overlay(
                        Circle()
                            .stroke(colors.onPrimary, lineWidth: 2)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                    .position(x: max(14, min(w - 14, knobX)), y: max(14, min(h - 14, knobY)))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !disabled else { return }
                        let fx = min(1, max(0, Double(value.location.x / max(1, w))))
                        let fy = min(1, max(0, Double(value.location.y / max(1, h))))
                        let newX = Int(((fx * 2.0 - 1.0) * maxSteps).rounded())
                        let newY = Int((((1.0 - fy) * 2.0 - 1.0) * maxSteps).rounded())
                        toneX = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, newX))
                        toneY = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, newY))
                    }
            )
            .opacity(disabled ? 0.45 : 1.0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tone Pad")
        .accessibilityValue("Warmth to brightness \(toneX), midrange \(toneY)")
        .accessibilityAdjustableAction { direction in
            guard !disabled else { return }
            switch direction {
            case .increment:
                toneX = min(EqLayout.toneSteps, toneX + 1)
            case .decrement:
                toneX = max(-EqLayout.toneSteps, toneX - 1)
            @unknown default:
                break
            }
        }
        .accessibilityAction(named: "Boost Midrange") {
            guard !disabled else { return }
            toneY = min(EqLayout.toneSteps, toneY + 1)
        }
        .accessibilityAction(named: "Scoop Midrange") {
            guard !disabled else { return }
            toneY = max(-EqLayout.toneSteps, toneY - 1)
        }
        .accessibilityAction(named: "Reset Tone") {
            guard !disabled else { return }
            toneX = 0
            toneY = 0
        }
    }
}
