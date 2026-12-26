// ReChordPlayerUI — Dynamic 11x11 Tone Pad, Poweramp-style 12-band + Preamp fader board, and L/R Balance control.
// Exact visual & interactive parity with Android EqualizerScreen.kt and Apple iOS HIG monochrome grammar.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import SwiftUI

// MARK: - 11x11 Tone Pad Canvas (Android TonePad Parity)

struct EqualizerTonePadCanvas: View {
    @Binding var toneX: Int
    @Binding var toneY: Int
    let enabled: Bool
    let hapticsEnabled: Bool
    let colors: ReChordColors
    let onCommit: (Int, Int) -> Void

    private let puckRadius: CGFloat = 15
    private let dotRadius: CGFloat = 2.0
    private let padHeight: CGFloat = 224

    var body: some View {
        let steps = EqLayout.toneSteps
        let columns = steps * 2

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let inset = puckRadius
            let usableW = max(1, w - inset * 2)
            let usableH = max(1, h - inset * 2)
            let puckX = inset + usableW * CGFloat(toneX + steps) / CGFloat(columns)
            let puckY = inset + usableH * CGFloat(steps - toneY) / CGFloat(columns)

            ZStack {
                // 11x11 dot grid drawn in a single Canvas pass (axis cross brighter so origin reads at a glance)
                Canvas { ctx, size in
                    let cw = max(1, size.width - inset * 2)
                    let ch = max(1, size.height - inset * 2)
                    for col in 0...columns {
                        for row in 0...columns {
                            let onAxis = col == steps || row == steps
                            let cx = inset + cw * CGFloat(col) / CGFloat(columns)
                            let cy = inset + ch * CGFloat(row) / CGFloat(columns)
                            let rect = CGRect(
                                x: cx - dotRadius,
                                y: cy - dotRadius,
                                width: dotRadius * 2,
                                height: dotRadius * 2
                            )
                            ctx.fill(
                                Path(ellipseIn: rect),
                                with: .color(colors.onSurfaceVariant.opacity(onAxis ? 0.58 : 0.28))
                            )
                        }
                    }
                }

                // Spring-animated floating monochrome puck (Android 3-ring soft shadow + crisp puck)
                Circle()
                    .fill(colors.isDark ? colors.primary : colors.background)
                    .frame(width: puckRadius * 2, height: puckRadius * 2)
                    .overlay {
                        Circle()
                            .stroke(
                                colors.isDark ? colors.background.opacity(0.28) : colors.outline.opacity(0.55),
                                lineWidth: 1
                            )
                    }
                    .shadow(color: .black.opacity(colors.isDark ? 0.45 : 0.20), radius: 5, y: 2)
                    .position(x: puckX, y: puckY)
                    .animation(.spring(response: 0.24, dampingFraction: 0.76), value: toneX)
                    .animation(.spring(response: 0.24, dampingFraction: 0.76), value: toneY)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled else { return }
                        let fx = min(1.0, max(0.0, Double((value.location.x - inset) / usableW)))
                        let fy = min(1.0, max(0.0, Double((value.location.y - inset) / usableH)))
                        let newX = max(-steps, min(steps, Int((fx * Double(columns)).rounded()) - steps))
                        let newY = max(-steps, min(steps, steps - Int((fy * Double(columns)).rounded())))
                        if newX != toneX || newY != toneY {
                            ReChordHaptics.tick(enabled: hapticsEnabled)
                            onCommit(newX, newY)
                        }
                    }
            )
            .onTapGesture(count: 2) {
                guard enabled, toneX != 0 || toneY != 0 else { return }
                ReChordHaptics.tap(enabled: hapticsEnabled)
                onCommit(0, 0)
            }
        }
        .frame(height: padHeight)
        .padding(.horizontal, 16)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ReChordL10n.string("equalizer_tone", fallback: "Tone"))
        .accessibilityValue(
            "\(ReChordL10n.string("equalizer_tilt", fallback: "Tilt")) \(signedStep(toneX)), \(ReChordL10n.string("equalizer_contour", fallback: "Contour")) \(signedStep(toneY))"
        )
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment:
                onCommit(min(steps, toneX + 1), toneY)
            case .decrement:
                onCommit(max(-steps, toneX - 1), toneY)
            @unknown default:
                break
            }
        }
        .accessibilityAction(named: ReChordL10n.string("equalizer_contour", fallback: "Contour") + " +1") {
            guard enabled else { return }
            onCommit(toneX, min(steps, toneY + 1))
        }
        .accessibilityAction(named: ReChordL10n.string("equalizer_contour", fallback: "Contour") + " -1") {
            guard enabled else { return }
            onCommit(toneX, max(-steps, toneY - 1))
        }
        .accessibilityAction(named: ReChordL10n.string("reset", fallback: "Reset")) {
            guard enabled else { return }
            onCommit(0, 0)
        }
    }

    private func signedStep(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }
}

// MARK: - Tone Readout (Tilt & Contour Numbers under Pad)

struct EqualizerToneReadout: View {
    let toneX: Int
    let toneY: Int
    let colors: ReChordColors

    var body: some View {
        HStack(spacing: 24) {
            HStack(spacing: 7) {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .accessibilityLabel(ReChordL10n.string("equalizer_tilt", fallback: "Tilt"))
                Text(signedStep(toneX))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(colors.onBackground)
            }
            HStack(spacing: 7) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .accessibilityLabel(ReChordL10n.string("equalizer_contour", fallback: "Contour"))
                Text(signedStep(toneY))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(colors.onBackground)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 14)
    }

    private func signedStep(_ value: Int) -> String {
        value > 0 ? "+\(value)" : "\(value)"
    }
}

// MARK: - Poweramp-Style Preamp + 12-Band Graphic EQ Board (Android BandSliders Parity)

struct EqualizerManualBandBoard: View {
    let preampDb: Float
    let bandsDb: [Float]
    let enabled: Bool
    let hapticsEnabled: Bool
    let colors: ReChordColors
    let onPreampChange: (Float) -> Void
    let onBandChange: (Int, Float) -> Void

    var body: some View {
        GeometryReader { geo in
            let isWide = geo.size.width >= 600
            if isWide {
                boardContent(isWide: true)
                    .frame(width: geo.size.width)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    boardContent(isWide: false)
                }
            }
        }
        .frame(height: 212)
    }

    private func boardContent(isWide: Bool) -> some View {
        HStack(alignment: .center, spacing: isWide ? 4 : 6) {
            // Dedicated Poweramp-style Preamp fader on the left
            VerticalEqFaderColumn(
                topText: formatGain(preampDb),
                bottomText: ReChordL10n.string("equalizer_preamp", fallback: "Preamp"),
                valueDb: preampDb,
                rangeDb: EqLayout.preampRangeDb,
                enabled: enabled,
                hapticsEnabled: hapticsEnabled,
                isPreamp: true,
                colors: colors,
                onChange: onPreampChange
            )
            .frame(maxWidth: isWide ? .infinity : nil)
            .frame(width: isWide ? nil : 46)

            Rectangle()
                .fill(colors.outline)
                .frame(width: 0.75, height: 148)
                .padding(.horizontal, 3)

            ForEach(0..<EqLayout.manualCount, id: \.self) { index in
                let gain = index < bandsDb.count ? bandsDb[index] : 0
                VerticalEqFaderColumn(
                    topText: formatBandGain(gain),
                    bottomText: EqLayout.manualBandLabels[index],
                    valueDb: gain,
                    rangeDb: EqLayout.manualRangeDb,
                    enabled: enabled,
                    hapticsEnabled: hapticsEnabled,
                    isPreamp: false,
                    colors: colors
                ) { updated in
                    onBandChange(index, updated)
                }
                .frame(maxWidth: isWide ? .infinity : nil)
                .frame(width: isWide ? nil : 36)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
    }

    private func formatGain(_ db: Float) -> String {
        if abs(db) < 0.05 { return "0" }
        let tenths = Int((abs(db) * 10).rounded())
        let sign = db > 0 ? "+" : "-"
        if tenths % 10 == 0 { return "\(sign)\(tenths / 10)" }
        return "\(sign)\(tenths / 10).\(tenths % 10)"
    }

    private func formatBandGain(_ db: Float) -> String {
        if abs(db) < 0.05 { return "0" }
        let tenths = Int((abs(db) * 10).rounded())
        let sign = db > 0 ? "+" : "-"
        if tenths % 10 == 0 { return "\(sign)\(tenths / 10)" }
        return "\(sign)\(tenths / 10).\(tenths % 10)"
    }
}

private struct VerticalEqFaderColumn: View {
    let topText: String
    let bottomText: String
    let valueDb: Float
    let rangeDb: Float
    let enabled: Bool
    let hapticsEnabled: Bool
    let isPreamp: Bool
    let colors: ReChordColors
    let onChange: (Float) -> Void

    private let trackHeight: CGFloat = 148
    private let knobSize: CGFloat = 16

    var body: some View {
        let clamped = CGFloat(min(1, max(0, (valueDb + rangeDb) / (2 * rangeDb))))
        let accent = isPreamp ? ReChordPalette.verifiedGreen : colors.primary

        VStack(spacing: 7) {
            Text(topText)
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(abs(valueDb) > 0.05 ? (isPreamp ? accent : colors.onBackground) : colors.onSurfaceVariant)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            GeometryReader { geo in
                let h = geo.size.height
                let inset = knobSize * 0.5
                let usable = max(1, h - knobSize)
                let midY = inset + usable * 0.5
                let knobY = inset + usable * (1.0 - clamped)

                ZStack(alignment: .top) {
                    // Track rail
                    Capsule()
                        .fill(colors.outline.opacity(0.65))
                        .frame(width: 4, height: usable)
                        .offset(y: inset)
                        .frame(maxWidth: .infinity)

                    // Center 0 dB reference tick
                    Rectangle()
                        .fill(colors.onSurfaceVariant.opacity(0.5))
                        .frame(width: 12, height: 1)
                        .offset(y: midY)

                    // Center-origin active fill
                    if abs(valueDb) > 0.05 {
                        Capsule()
                            .fill(accent)
                            .frame(width: 4, height: max(2, abs(knobY - midY)))
                            .offset(y: min(midY, knobY))
                            .frame(maxWidth: .infinity)
                    }

                    // Knob thumb
                    Circle()
                        .fill(colors.isDark ? accent : colors.background)
                        .frame(width: knobSize, height: knobSize)
                        .overlay {
                            if !colors.isDark {
                                Circle().stroke(colors.outline.opacity(0.65), lineWidth: 1)
                            }
                        }
                        .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                        .offset(y: knobY - inset)
                }
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            guard enabled else { return }
                            let frac = 1.0 - min(1.0, max(0.0, (drag.location.y - inset) / usable))
                            let raw = Float(frac) * (2 * rangeDb) - rangeDb
                            let stepped = (raw * 2).rounded() / 2
                            let bounded = max(-rangeDb, min(rangeDb, stepped))
                            if abs(bounded - valueDb) >= 0.05 {
                                if abs(bounded) < 0.05 && abs(valueDb) >= 0.05 {
                                    ReChordHaptics.tick(enabled: hapticsEnabled)
                                }
                                onChange(bounded)
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    guard enabled, abs(valueDb) >= 0.05 else { return }
                    ReChordHaptics.tick(enabled: hapticsEnabled)
                    onChange(0)
                }
            }
            .frame(height: trackHeight)

            Text(bottomText)
                .font(.system(size: 10, weight: isPreamp ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isPreamp ? colors.onBackground : colors.onSurfaceVariant)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(bottomText)
        .accessibilityValue(String(format: "%+.1f dB", valueDb))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment:
                onChange(min(rangeDb, valueDb + 0.5))
            case .decrement:
                onChange(max(-rangeDb, valueDb - 0.5))
            @unknown default:
                break
            }
        }
    }
}

// MARK: - Center-Detent Stereo Balance Control (Android BalanceControl Parity)

struct EqualizerBalanceControl: View {
    let balance: Float
    let enabled: Bool
    let hapticsEnabled: Bool
    let colors: ReChordColors
    let onChange: (Float) -> Void

    private let knobRadius: CGFloat = 11
    private let detent: Float = 0.05

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(ReChordL10n.string("equalizer_balance_left", fallback: "L"))
                    .font(.body)
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Text(String(format: "%.2f", abs(balance) < 0.005 ? 0.0 : balance))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
                Spacer()
                Text(ReChordL10n.string("equalizer_balance_right", fallback: "R"))
                    .font(.body)
                    .foregroundStyle(colors.onBackground)
            }

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let inset = knobRadius
                let usable = max(1, w - inset * 2)
                let centerX = inset + usable * 0.5
                let knobX = inset + usable * CGFloat((balance + 1.0) * 0.5)
                let centerY = h * 0.5

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(colors.outline.opacity(0.65))
                        .frame(width: usable, height: 4)
                        .offset(x: inset)

                    // Center detent notch
                    Rectangle()
                        .fill(colors.onSurfaceVariant.opacity(0.5))
                        .frame(width: 1.5, height: 10)
                        .offset(x: centerX - 0.75)

                    if abs(balance) > 0.004 {
                        Capsule()
                            .fill(colors.primary)
                            .frame(width: max(2, abs(knobX - centerX)), height: 4)
                            .offset(x: min(centerX, knobX))
                    }

                    Circle()
                        .fill(colors.isDark ? colors.primary : colors.background)
                        .frame(width: knobRadius * 2, height: knobRadius * 2)
                        .overlay {
                            if !colors.isDark {
                                Circle().stroke(colors.outline.opacity(0.65), lineWidth: 1)
                            }
                        }
                        .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.5)
                        .position(x: knobX, y: centerY)
                }
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            guard enabled else { return }
                            let frac = min(1.0, max(0.0, Double((drag.location.x - inset) / usable)))
                            let raw = Float(frac * 2.0 - 1.0)
                            let snapped: Float = abs(raw) < detent ? 0 : raw
                            if abs(snapped - balance) > 0.004 {
                                if snapped == 0 && balance != 0 {
                                    ReChordHaptics.tick(enabled: hapticsEnabled)
                                }
                                onChange(snapped)
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    guard enabled, abs(balance) > 0.004 else { return }
                    ReChordHaptics.tick(enabled: hapticsEnabled)
                    onChange(0)
                }
            }
            .frame(height: knobRadius * 2 + 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ReChordL10n.string("equalizer_balance", fallback: "Balance"))
        .accessibilityValue(String(format: "%.2f", abs(balance) < 0.005 ? 0.0 : balance))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment:
                onChange(min(1.0, balance + 0.1))
            case .decrement:
                onChange(max(-1.0, balance - 0.1))
            @unknown default:
                break
            }
        }
    }
}
