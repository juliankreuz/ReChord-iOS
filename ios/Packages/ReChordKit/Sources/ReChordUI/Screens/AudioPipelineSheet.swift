// ReChordUI — Audio Pipeline Pop-Up Card matching Android `AudioPipelineDialog.kt` & `AudioPopupCard.kt`.
// Features frosted dark popup card, 270° Fidelity gauge, and 5-stage animated signal-flow chain:
// Track Info -> Decoder -> Resampler / DSD to PCM -> DSP -> Output Device.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import SwiftUI

// MARK: - PreferenceKey for 5-Stage Signal Bus Coordinates

private struct PipelineStageCentersKey: PreferenceKey {
    static let defaultValue: [Int: CGPoint] = [:]
    static func reduce(value: inout [Int: CGPoint], nextValue: () -> [Int: CGPoint]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - In-Player Frosted Pop-Up Overlay (Android AudioPopupCard Parity)

public struct AudioPipelinePopupOverlay: View {
    public let player: ReChordPlayerEngine
    public let reduceMotion: Bool
    public let reduceDynamicBlur: Bool
    public let onDismiss: () -> Void

    @State private var appeared = false

    public init(
        player: ReChordPlayerEngine,
        reduceMotion: Bool = false,
        reduceDynamicBlur: Bool = false,
        onDismiss: @escaping () -> Void
    ) {
        self.player = player
        self.reduceMotion = reduceMotion
        self.reduceDynamicBlur = reduceDynamicBlur
        self.onDismiss = onDismiss
    }

    public var body: some View {
        GeometryReader { geo in
            let compactHeight = geo.size.height < 480
            let popupWidth = min(336, max(260, geo.size.width - 28))
            let bodyMaxHeight = min(450, max(160, geo.size.height - (compactHeight ? 148 : 200)))

            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { dismissAnimated() }

                AudioPipelineCardContent(
                    player: player,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceDynamicBlur,
                    compactHeight: compactHeight,
                    bodyMaxHeight: bodyMaxHeight,
                    showHardwareToggles: false,
                    onDone: { dismissAnimated() }
                )
                .frame(width: popupWidth)
                .scaleEffect(appeared ? 1.0 : 0.94)
                .opacity(appeared ? 1.0 : 0.0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
    }

    private func dismissAnimated() {
        if reduceMotion {
            onDismiss()
            return
        }
        withAnimation(.easeIn(duration: 0.16)) {
            appeared = false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            onDismiss()
        }
    }
}

// MARK: - Sheet Entry Point (Settings & Direct Modal Callers)

public struct AudioPipelineSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.rechordReduceDynamicBlur) private var envReduceDynamicBlur

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var reduceMotion: Bool {
        player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private var reduceBlur: Bool {
        envReduceDynamicBlur || player.settings.reduceDynamicBlur || player.settings.highPerformanceMode
    }

    public var body: some View {
        GeometryReader { geo in
            let compactHeight = geo.size.height < 480
            let popupWidth = min(360, max(280, geo.size.width - 24))
            let bodyMaxHeight = min(560, max(220, geo.size.height - (compactHeight ? 136 : 168)))

            ZStack {
                Color.black.opacity(0.92).ignoresSafeArea()

                AudioPipelineCardContent(
                    player: player,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceBlur,
                    compactHeight: compactHeight,
                    bodyMaxHeight: bodyMaxHeight,
                    showHardwareToggles: true,
                    onDone: { dismiss() }
                )
                .frame(width: popupWidth)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Core Frosted Audio Pipeline Card (Exact Android AudioPipelineDialog.kt Parity)

private struct AudioPipelineCardContent: View {
    let player: ReChordPlayerEngine
    let reduceMotion: Bool
    let reduceDynamicBlur: Bool
    let compactHeight: Bool
    let bodyMaxHeight: CGFloat
    let showHardwareToggles: Bool
    let onDone: () -> Void

    @State private var stageCenters: [Int: CGPoint] = [:]
    @State private var animatedScore: Double = 0
    @State private var pulseStartDate: Date = .now

    private let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    private let coordinateSpaceName = "AudioPipelineFlowSpace"

    private var assessment: AudioFidelity.Assessment { player.fidelityAssessment }
    private var format: PlaybackAudioFormat { player.activeFormat }
    private var route: AudioRouteSnapshot { player.currentRouteSnapshot }
    private var isSignalActive: Bool { player.isPlaying && !reduceMotion }

    private var scoreAccent: Color {
        switch assessment.score {
        case 95...100: return ReChordPalette.verifiedGreen
        case 75..<95: return ReChordPalette.hiResGold
        default: return ReChordPalette.warningAmber
        }
    }

    private var badgeColor: Color {
        if assessment.isBitPerfectCandidate {
            return Color(red: 116 / 255, green: 199 / 255, blue: 255 / 255)
        }
        return scoreAccent
    }

    private var activeSourceName: String {
        if let name = player.activeStreamSourceName, !name.isEmpty {
            if player.activeStreamSourceKind == .addon && player.currentSong?.sourceKind == .youtube {
                return "\(name) (Direct Source)"
            }
            return name
        }
        guard let kind = player.activeStreamSourceKind ?? player.currentSong?.sourceKind else { return "—" }
        switch kind {
        case .local: return "Local Music"
        case .download: return "Downloads"
        case .youtube: return "YouTube Music"
        case .jiosaavn: return "JioSaavn"
        case .addon: return "Open Add-on"
        case .webdav: return "WebDAV"
        case .smb: return "SMB"
        }
    }

    private var deviceDisplayName: String {
        ReChordAudioOutputLabels.displayName(
            routeKind: format.routeKind,
            rawPortName: format.outputPortName
        )
    }

    private var routeTypeLabel: String {
        switch format.routeKind {
        case .usbDAC: return "USB"
        case .wiredHeadphones: return "Wired"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .speaker: return ReChordAudioOutputLabels.currentFormFactor == .pad ? "iPad Speaker" : "iPhone Speaker"
        case .unknown: return "Audio Output"
        }
    }

    private var channelsText: String {
        switch format.channelCount {
        case 1: return ReChordL10n.string("mono", fallback: "Mono")
        case 2: return ReChordL10n.string("stereo", fallback: "Stereo")
        case let n where n > 2: return "\(n) (Surround)"
        default: return "—"
        }
    }

    private var pcmDataRateText: String {
        guard format.isLossless,
              let rate = format.sourceSampleRateHz, rate > 0 else { return "—" }
        let bits = format.sourceBitDepth ?? 16
        let channels = max(1, format.channelCount)
        let kbps = (rate * bits * channels) / 1000
        return kbps > 0 ? "\(kbps) kbps" : "—"
    }

    private var buffersText: String {
        let dur = route.ioBufferDurationSeconds
        let rate = Double(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        guard dur > 0, rate > 0 else { return "—" }
        let frames = Int((dur * rate).rounded())
        let ms = Int((dur * 1000.0).rounded())
        return "\(ms) ms (\(frames) frames)"
    }

    private var loudnessGainText: String {
        let rgOn = player.settings.replayGainEnabled && player.settings.replayGainMode != .off
        guard rgOn else { return ReChordL10n.string("off", fallback: "Off") }
        guard let db = player.activeLoudnessGainDb else { return "—" }
        let formatted = String(format: "%+.1f dB", db)
        if let src = player.activeLoudnessSource, !src.isEmpty {
            return "\(formatted) · \(src)"
        }
        return formatted
    }

    private var bitExactVerdict: String {
        if assessment.isBitPerfectCandidate {
            return format.isDoPActive ? "Yes (CoreAudio USB DoP)" : "Yes (CoreAudio USB native rate)"
        }
        if let firstDeduction = assessment.deductions.first {
            return "No — \(firstDeduction.label)"
        }
        return assessment.verificationDetail
    }

    var body: some View {
        VStack(spacing: 0) {
            // Centered header (Android AudioPopupCard.kt L91-116)
            VStack(spacing: 4) {
                Text(ReChordL10n.string("audio_pipeline", fallback: "Audio Pipeline"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(ReChordL10n.string("audio_pipeline_subtitle", fallback: "Live signal path, decoder to output"))
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.70))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .padding(.vertical, compactHeight ? 12 : 18)

            // Scrollable body with animated 5-stage signal bus
            ScrollView(.vertical, showsIndicators: false) {
                TimelineView(.animation(paused: !isSignalActive)) { timeline in
                    let elapsed = isSignalActive
                        ? timeline.date.timeIntervalSince(pulseStartDate)
                        : 0
                    let progress = isSignalActive
                        ? (elapsed.truncatingRemainder(dividingBy: 2.4)) / 2.4
                        : 0

                    ZStack(alignment: .topLeading) {
                        signalFlowCanvas(progress: progress, active: isSignalActive)
                            .allowsHitTesting(false)

                        VStack(spacing: 0) {
                            fidelitySummaryCard

                            pipelineRule
                            trackInfoStage(pulseProgress: progress)

                            pipelineRule
                            decoderStage(pulseProgress: progress)

                            pipelineRule
                            resamplerStage(pulseProgress: progress)

                            pipelineRule
                            dspStage(pulseProgress: progress)

                            pipelineRule
                            outputDeviceStage(pulseProgress: progress)

                            if showHardwareToggles {
                                pipelineRule
                                hardwareTogglesSection
                            }
                        }
                    }
                    .coordinateSpace(name: coordinateSpaceName)
                    .onPreferenceChange(PipelineStageCentersKey.self) { centers in
                        if centers != stageCenters {
                            stageCenters = centers
                        }
                    }
                }
            }
            .frame(maxHeight: bodyMaxHeight)

            // Full-width hairline + full-bleed Done button (Android AudioPopupCard.kt L127-128)
            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(height: 0.5)

            Button(action: onDone) {
                Text(ReChordL10n.string("done", fallback: "Done"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(cardSurface)
        .clipShape(cardShape)
        .overlay(
            cardShape
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        .onAppear {
            pulseStartDate = .now
            if reduceMotion {
                animatedScore = Double(assessment.score)
            } else {
                withAnimation(.easeOut(duration: 0.65)) {
                    animatedScore = Double(assessment.score)
                }
            }
        }
        .onChange(of: assessment.score) { _, newValue in
            if reduceMotion {
                animatedScore = Double(newValue)
            } else {
                withAnimation(.easeOut(duration: 0.50)) {
                    animatedScore = Double(newValue)
                }
            }
        }
    }

    @ViewBuilder
    private var cardSurface: some View {
        if reduceDynamicBlur {
            Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255)
        } else {
            ZStack {
                Color(red: 20 / 255, green: 20 / 255, blue: 22 / 255).opacity(0.86)
                Rectangle().fill(.ultraThinMaterial)
            }
        }
    }

    // MARK: - Fidelity Summary Card (270° Open Arc Gauge)

    private var fidelitySummaryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                ZStack {
                    // Track arc (270° starting at 135°)
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(135))

                    let fraction = max(0, min(1, animatedScore / 100.0)) * 0.75
                    if fraction > 0 {
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(scoreAccent.opacity(0.16), style: StrokeStyle(lineWidth: 11, lineCap: .round))
                            .rotationEffect(.degrees(135))
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(scoreAccent.opacity(0.94), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(135))
                    }

                    VStack(spacing: 0) {
                        Text("\(Int(animatedScore.rounded()))")
                            .font(.system(size: 25, weight: .bold).monospacedDigit())
                            .foregroundStyle(scoreAccent)
                        Text("/ 100")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(width: 78, height: 78)

                VStack(alignment: .leading, spacing: 2) {
                    Text("FIDELITY")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.50))

                    Text(assessment.grade)
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    Text(assessment.outputLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(badgeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(badgeColor.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(badgeColor.opacity(0.35), lineWidth: 0.5))
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !assessment.activeEffects.isEmpty {
                Text(assessment.activeEffects.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .padding(.top, 10)
            }

            let topDeductions = Array(assessment.deductions.sorted { $0.points > $1.points }.prefix(3))
            if topDeductions.isEmpty {
                Text(assessment.verificationDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .padding(.top, 8)
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 1)
                    .padding(.top, 12)
                    .padding(.bottom, 6)

                ForEach(topDeductions) { deduction in
                    HStack(alignment: .top, spacing: 10) {
                        Text(deduction.label)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text("−\(deduction.points)")
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color(red: 1.0, green: 184 / 255, blue: 107 / 255))
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.top, 2)
        .padding(.bottom, 8)
    }

    // MARK: - 5 Pipeline Stages

    private func trackInfoStage(pulseProgress: Double) -> some View {
        let formatLabel = format.codecName?.uppercased() ?? "—"
        let bitDepthLabel: String = {
            guard format.isLossless, let bits = format.sourceBitDepth, bits > 0 else { return "—" }
            return "\(bits)-bit"
        }()
        let sampleRateLabel = format.sourceSampleRateHz.map(AudioFidelity.formatRate) ?? "—"
        let bitrateLabel = format.bitrateKbps.flatMap { $0 > 0 ? "\($0) kbps" : nil } ?? "—"

        return pipelineStage(
            index: 0,
            systemImage: "doc.fill",
            title: ReChordL10n.string("pipeline_track_info", fallback: "Track Info"),
            pulseProgress: pulseProgress
        ) {
            pipelineRow(ReChordL10n.string("pipeline_source", fallback: "Source"), activeSourceName)
            pipelineRow(ReChordL10n.string("pipeline_format", fallback: "Format"), formatLabel)
            pipelineRow(ReChordL10n.string("pipeline_bit_depth", fallback: "Bit Depth"), bitDepthLabel)
            pipelineRow(ReChordL10n.string("pipeline_sample_rate", fallback: "Sample Rate"), sampleRateLabel)
            pipelineRow(ReChordL10n.string("pipeline_bitrate", fallback: "Bitrate"), bitrateLabel)
            pipelineRow(ReChordL10n.string("pipeline_pcm_data_rate", fallback: "PCM Data Rate"), pcmDataRateText)
            pipelineRow(ReChordL10n.string("pipeline_channels", fallback: "Channels"), channelsText)
        }
    }

    private func decoderStage(pulseProgress: Double) -> some View {
        let decodedRate = format.sourceSampleRateHz.map(AudioFidelity.formatRate)
        let decodedFormat: String = {
            if format.isDSD {
                return format.isDoPActive ? "DoP 24-bit PCM" : "Float32 PCM / 176.4 kHz"
            }
            if player.isUsingRemoteTransport {
                return decodedRate.map { "CoreMedia PCM / \($0)" } ?? "CoreMedia PCM"
            }
            return decodedRate.map { "Float32 PCM / \($0)" } ?? "Float32 PCM"
        }()

        return pipelineStage(
            index: 1,
            systemImage: "cpu",
            title: ReChordL10n.string("pipeline_decoder", fallback: "Decoder"),
            pulseProgress: pulseProgress
        ) {
            pipelineRow(ReChordL10n.string("pipeline_decoder_name", fallback: "Decoder Name"), player.activeDecoderName)
            pipelineRow(ReChordL10n.string("pipeline_format", fallback: "Format"), decodedFormat)
        }
    }

    private func resamplerStage(pulseProgress: Double) -> some View {
        let inRate = format.sourceSampleRateHz
        let outRate = format.outputSampleRateHz ?? route.hardwareSampleRateHz
        let isPassthrough = inRate != nil && inRate == outRate
        let ioRateText: String = {
            if let inRate {
                return "\(AudioFidelity.formatRate(inRate)) → \(AudioFidelity.formatRate(outRate))"
            }
            return "— → \(AudioFidelity.formatRate(outRate))"
        }()
        let typeText: String = {
            if format.isDSD && !format.isDoPActive {
                return "FIR decimation (native)"
            }
            guard inRate != nil else { return "—" }
            return isPassthrough ? "None" : "CoreAudio Converter"
        }()
        let qualityText: String = {
            if format.isDSD && !format.isDoPActive {
                return "DSD to PCM"
            }
            guard inRate != nil else { return "—" }
            return isPassthrough ? "Passthrough" : "Resampled"
        }()

        return pipelineStage(
            index: 2,
            systemImage: "slider.horizontal.3",
            title: (format.isDSD && !format.isDoPActive)
                ? "DSD to PCM"
                : ReChordL10n.string("pipeline_resampler", fallback: "Resampler"),
            pulseProgress: pulseProgress
        ) {
            pipelineRow(ReChordL10n.string("pipeline_io_rate", fallback: "I/O Rate"), ioRateText)
            pipelineRow(ReChordL10n.string("pipeline_type", fallback: "Type"), typeText)
            pipelineRow(ReChordL10n.string("pipeline_cutoff", fallback: "Cutoff"), format.isDSD ? "28.0 kHz" : "—")
            pipelineRow(ReChordL10n.string("pipeline_quality", fallback: "Quality"), qualityText)
        }
    }

    private func dspStage(pulseProgress: Double) -> some View {
        let bypassed = player.settings.purePathBitPerfect || player.isUsingRemoteTransport
        let dspRateText = AudioFidelity.formatRate(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        let eqText = (!bypassed && player.settings.eqEnabled)
            ? player.settings.activeEqualizerLabel
            : "Flat"
        let outputApiText = player.isUsingRemoteTransport ? "AVPlayer (CoreMedia)" : "AVAudioEngine (CoreAudio)"

        return pipelineStage(
            index: 3,
            systemImage: "waveform",
            title: ReChordL10n.string("pipeline_dsp", fallback: "DSP"),
            pulseProgress: pulseProgress
        ) {
            pipelineRow(
                ReChordL10n.string("pipeline_pcm_format", fallback: "PCM Format"),
                bypassed ? "Bypassed" : "Float32"
            )
            pipelineRow(ReChordL10n.string("pipeline_sample_rate", fallback: "Sample Rate"), dspRateText)
            if bypassed {
                pipelineRow("Processing", "Bypassed")
            } else {
                pipelineRow(ReChordL10n.string("pipeline_loudness_gain", fallback: "Gain"), loudnessGainText)
                pipelineRow(ReChordL10n.string("pipeline_eq_preset", fallback: "EQ Preset"), eqText)
                pipelineRow(ReChordL10n.string("pipeline_buffers", fallback: "Buffers"), buffersText)
            }
            pipelineRow(ReChordL10n.string("pipeline_output_api", fallback: "Output API"), outputApiText)
            pipelineRow(ReChordL10n.string("pipeline_bit_exact", fallback: "Bit-exact"), bitExactVerdict)
        }
    }

    private func outputDeviceStage(pulseProgress: Double) -> some View {
        let outRate = AudioFidelity.formatRate(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        let volPct = Int((format.systemOutputVolume * 100).rounded())

        return pipelineStage(
            index: 4,
            systemImage: "speaker.wave.2.fill",
            title: ReChordL10n.string("pipeline_output_device", fallback: "Output Device"),
            pulseProgress: pulseProgress
        ) {
            pipelineRow(ReChordL10n.string("pipeline_device_name", fallback: "Device Name"), deviceDisplayName)
            pipelineRow("Route", routeTypeLabel)
            pipelineRow("CoreAudio", "Float32 / \(outRate) / \(channelsText)")
            pipelineRow("Volume", "\(volPct)%")
            if format.routeKind == .usbDAC {
                pipelineRow(
                    ReChordL10n.string("pipeline_usb_mode", fallback: "USB mode"),
                    player.settings.nativeSampleRateMatching ? "CoreAudio UAC2 Native Rate" : "Standard CoreAudio"
                )
            }
            Text("iOS CoreAudio natively matches USB DAC sample rates when Pure Path is enabled at 100% volume; hardware bus attestation is not exposed by iOS.")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.54))
                .padding(.top, 3)
        }
    }

    private var hardwareTogglesSection: some View {
        VStack(spacing: 10) {
            Toggle(isOn: Binding(
                get: { player.settings.purePathBitPerfect },
                set: { newValue in
                    player.settings.purePathBitPerfect = newValue
                    player.syncDspSettings()
                }
            )) {
                Text("Pure Path (Bypass DSP)")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(.white)

            Toggle(isOn: Binding(
                get: { player.settings.nativeSampleRateMatching },
                set: { player.settings.nativeSampleRateMatching = $0 }
            )) {
                Text("Native USB DAC Rate Matching")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
            }
            .tint(.white)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Stage Primitives & Animated Signal Flow Canvas

    private func stageActivation(index: Int, progress: Double) -> Double {
        guard isSignalActive,
              let p0 = stageCenters[0],
              let p4 = stageCenters[4],
              let pi = stageCenters[index] else { return 0 }
        let totalHeight = p4.y - p0.y
        guard totalHeight > 0, progress <= 0.95 else { return 0 }
        let s = min(1, max(0, progress / 0.85))
        let yPulse = p0.y + s * totalHeight
        let dist = abs(yPulse - pi.y)
        let radius: CGFloat = 24
        guard dist < radius else { return 0 }
        return Double(1 - dist / radius)
    }

    private func pipelineStage<Content: View>(
        index: Int,
        systemImage: String,
        title: String,
        pulseProgress: Double,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let act = stageActivation(index: index, progress: pulseProgress)
        return HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.18 + 0.35 * act), lineWidth: 1.2)
                    .frame(width: 23, height: 23)
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.80 + 0.20 * act))
            }
            .frame(width: 24, height: 24)
            .background(
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named(coordinateSpaceName))
                    Color.clear.preference(
                        key: PipelineStageCentersKey.self,
                        value: [index: CGPoint(x: frame.midX, y: frame.midY)]
                    )
                }
            )

            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(.white.opacity(0.66 + 0.34 * act))
                    .padding(.top, 4)

                VStack(alignment: .leading, spacing: 2.5) {
                    content()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .padding(.vertical, 12)
    }

    private func pipelineRow(_ label: String, _ value: String) -> some View {
        (
            Text("\(label): ")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white)
            + Text(value)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundColor(.white.opacity(0.82))
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    private var pipelineRule: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(height: 0.5)
            .padding(.leading, 52)
            .padding(.trailing, 16)
    }

    private func signalFlowCanvas(progress: Double, active: Bool) -> some View {
        Canvas { context, _ in
            guard let p0 = stageCenters[0],
                  let p1 = stageCenters[1],
                  let p2 = stageCenters[2],
                  let p3 = stageCenters[3],
                  let p4 = stageCenters[4] else { return }

            let points = [p0, p1, p2, p3, p4]
            let xCenter = p0.x
            let totalHeight = p4.y - p0.y
            guard totalHeight > 0 else { return }

            let nodeRadius: CGFloat = 11.5
            let busAlpha = active ? 0.28 : 0.18

            // 1. Static vertical bus segments connecting stage nodes
            for i in 0..<(points.count - 1) {
                let yStart = points[i].y + nodeRadius
                let yEnd = points[i + 1].y - nodeRadius
                guard yEnd > yStart else { continue }
                var path = Path()
                path.move(to: CGPoint(x: xCenter, y: yStart))
                path.addLine(to: CGPoint(x: xCenter, y: yEnd))
                context.stroke(path, with: .color(.white.opacity(busAlpha)), lineWidth: 2)
                if active {
                    context.stroke(path, with: .color(.white.opacity(0.06)), lineWidth: 4.5)
                }
            }

            // 2. Travelling signal energy pulse while playing
            guard active, progress <= 0.95 else { return }
            let visibility = progress <= 0.85 ? 1.0 : max(0, 1.0 - (progress - 0.85) / 0.10)
            guard visibility > 0.01 else { return }
            let s = min(1, max(0, progress / 0.85))
            let yPulse = p0.y + s * totalHeight
            let tailLength: CGFloat = 38
            let leadLength: CGFloat = 8

            for i in 0..<(points.count - 1) {
                let yStart = points[i].y + nodeRadius
                let yEnd = points[i + 1].y - nodeRadius
                guard yEnd > yStart else { continue }

                let pStart = max(yStart, yPulse - tailLength)
                let pEnd = min(yEnd, yPulse + leadLength)
                guard pEnd > pStart else { continue }

                var seg = Path()
                seg.move(to: CGPoint(x: xCenter, y: pStart))
                seg.addLine(to: CGPoint(x: xCenter, y: pEnd))

                let gradient = Gradient(stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white.opacity(0.45 * visibility), location: 0.50),
                    .init(color: .white.opacity(0.96 * visibility), location: 0.86),
                    .init(color: .clear, location: 1.0),
                ])
                context.stroke(
                    seg,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: xCenter, y: yPulse - tailLength),
                        endPoint: CGPoint(x: xCenter, y: yPulse + leadLength)
                    ),
                    lineWidth: 2.25
                )

                if yPulse >= yStart && yPulse <= yEnd {
                    let pipRect = CGRect(x: xCenter - 4, y: yPulse - 4, width: 8, height: 8)
                    context.fill(Path(ellipseIn: pipRect), with: .color(.white.opacity(0.42 * visibility)))
                }
            }
        }
    }
}
